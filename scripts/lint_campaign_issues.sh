# shellcheck shell=bash
# These functions are sourced by lint_campaign.sh; its shared state is initialized there.
# shellcheck disable=SC2154
# shellcheck disable=SC2034 # Shared state belongs to the calling campaign.
# Issue-driven selection uses the existing durable queue/claims/validator.
# Ordered DAG; started tasks retain their definitions.
validate_issue_manifest() {
    local manifest=$1 path
    jq -e '
      type == "array" and length > 0 and
      all(.[]; (.id | type == "string" and test("^[1-9][0-9]*$")) and
          (.title | type == "string" and length > 0) and
          (.depends | type == "array" and all(.[]; type == "string")) and
          (if has("priority") then
             (.priority | type == "number" and . >= 0 and . <= 1000 and floor == .)
           else true end) and
          (if has("retired") then (.retired | type=="string" and length>0) else true end) and
          (.paths | type == "array" and length > 0 and all(.[]; type == "string" and length > 0))) and
      ([.[].id] | length == (unique | length)) and
      (reduce .[] as $task ({seen:[],valid:true};
          .valid = (.valid and (($task.depends - .seen) | length == 0)) |
          .seen += [$task.id]) | .valid)
    ' "$manifest" >/dev/null || die "issue manifest must be an ordered, unique, acyclic task list"
    while IFS= read -r path; do
        valid_repo_path "${path%/}"
    done < <(jq -r '.[].paths[]' "$manifest")
}

issue_claims() {
    local -a records
    shopt -s nullglob
    records=("$state/claims/"*.json)
    if (("${#records[@]}")); then jq -s '.' "${records[@]}"; else printf '[]\n'; fi
}

expired_issue_claims() {
    local -a records
    shopt -s nullglob
    records=("$state/expired/"*.json)
    if (("${#records[@]}")); then jq -s '.' "${records[@]}"; else printf '[]\n'; fi
}

# Caller holds claims.lock. Expand directory scopes at the actual target tip.
# Explicit extensions belong to the issue, not the expiring editor lease.
# Historical records carry scope, but do not reserve paths or block claims.
# Files define edit scope, not exclusion. Overlap is advisory in issue mode.
issue_status() {
    local tip=$1
    jq -n --slurpfile tasks "$state/issues.json" \
        --slurpfile raw_tracked <(git_repo ls-tree -r --name-only -z "$tip" |
            jq -Rs 'split("\u0000") | map(select(length>0))') \
        --slurpfile raw_claims <(issue_claims) --slurpfile raw_queue <(queue_records) \
        --slurpfile expired <(expired_issue_claims) '
      # Directory prefixes repeat across broad scopes. Expand each once,
      # then retain the sorted, deduplicated path union for every task.
      def prefix_scopes($tasks; $tracked):
        [$tasks[].paths[] | select(endswith("/"))] | unique |
        map(. as $prefix | {key:$prefix,
          value:[$tracked[] | select(startswith($prefix))]}) | from_entries;
      def scope($task; $prefixes):
        [$task.paths[] as $path |
          if ($path | endswith("/")) then $prefixes[$path][] else $path end] | unique;
      $raw_tracked[0] as $tracked | $raw_claims[0] as $claims | $raw_queue[0] as $queue |
      [$queue[] | select(.status=="published") | .issue] as $done |
      ($claims + [$queue[] | select(.status=="staging" or .status=="pending" or .status=="running" or .status=="failed")]) as $busy |
      # Duplicate reservations are common. Index exact filenames once
      # rather than scanning the entire occupied array for each task file.
      (reduce $busy[].files[] as $file ({}; .[$file] = true)) as $occupied |
      (reduce ($expired[0] + $queue + $claims)[] as $record ({};
        if ($record.issue | type) == "string" then
          .[$record.issue] += ($record.files // [])
        else . end)) as $history |
      prefix_scopes($tasks[0]; $tracked) as $prefixes |
      $tasks[0] | map(
        . as $task | ((scope($task; $prefixes) + ($history[$task.id] // [])) | unique) as $files |
        ($task.depends - $done) as $missing |
        [$files[] | select(. as $f | $occupied | has($f))] as $conflicts |
        [$busy[] | select(.issue==$task.id)] as $own |
        . + {files:$files,waiting_for:$missing,conflicts:$conflicts,
             status:(if ($done|index($task.id)) != null then "published"
               elif ($task|has("retired")) then "retired"
               elif ($own|length)>0 then ($own[0].status // "claimed")
               elif ($missing|length)>0 then "blocked"
               elif ($files|length)==0 then "empty-scope"
               else "ready" end)})
    '
}

# Local dependencies govern claim eligibility; external gates still govern
# publication only. Reuse the same graph ranking as the validator.
rank_issue_status() {
    local plan
    plan=$(queue_plan) || return 1
    jq --slurpfile plans <(printf '%s\n' "$plan") '
      $plans[0] as $plan | map(. as $task |
          ($plan.ranking[$plan.campaign + "#" + $task.id] // {}) as $rank |
          . + ($rank | del(.waiting_for, .cycle_blocked)))'
}

select_issue() {
    local request=$1
    jq -c --arg id "$request" '
      [.[] | select(.status=="ready" and ($id=="" or .id==$id))]
      | sort_by((.validation_priority == null), .validation_priority.rank,
                .effective_priority, (.conflicts|length != 0), -.impact)
      | .[0] // empty'
}

claim_issue() {
    local request=${1:-} tip i plan chosen issue title files topic path
    worker=$2
    lock_worker
    check_tools
    [[ -f "$state/issues.json" ]] || die "not an issue campaign"
    for i in 1 2 3 4; do
        tip=$(remote_tip)
        if [[ "$direct_default" != true ]]; then
            [[ -f "$state/inventory/$tip.json" ]] || die "target inventory not cached yet"
            [[ "$(jq length "$state/inventory/$tip.json")" == 0 ]] || die "issue campaign target has strict debt"
        fi
        lock_claims
        [[ -f "$registry" && "$(cat "$registry")" == "$state" ]] || die "campaign closed during claim"
        [[ "$(git_repo rev-parse "refs/remotes/origin/$target")" != "$tip" ]] || break
        unlock_claims
        [[ "$i" != 4 ]] || die "target advanced; retry claim"
    done
    claim="$state/claims/$worker.json"
    expire_claim "$claim" "$(date +%s)"
    expire_claims
    [[ ! -e "$claim" ]] || die "worker already owns a claim"
    plan=$(issue_status "$tip" | rank_issue_status)
    chosen=$(select_issue "$request" <<<"$plan")
    [[ -n "$chosen" ]] || die "no ready issue matching request; inspect issues"
    issue=$(jq -er .id <<<"$chosen")
    title=$(jq -er .title <<<"$chosen")
    files=$(jq -c .files <<<"$chosen")
    while IFS= read -r path; do valid_repo_path "$path"; done < <(jq -r '.[]' <<<"$files")
    topic="lint-campaign/${id:0:12}/$worker-$(date +%s%N)"
    work=$(new_worker_worktree "$worker" "$topic")
    git_repo worktree add --quiet -b "$topic" "$work" "$tip"
    jq -n --arg worker "$worker" --arg base "$tip" --arg work "$work" --arg topic "$topic" \
        --arg issue "$issue" --arg title "$title" --argjson files "$files" \
        '{worker:$worker,base:$base,worktree:$work,branch:$topic,files:$files,issue:$issue,issue_title:$title}' >"$claim.tmp"
    mv -- "$claim.tmp" "$claim"
    unlock_claims
    cat "$claim"
    jq 'del(.files,.waiting_for,.status)' <<<"$chosen"
}

require_finished_issues() {
    if [[ -f "$state/issues.json" ]]; then
        jq -e --slurpfile raw_queue <(queue_records) '
          [$raw_queue[0][] | select(.status=="published") | .issue] as $done |
          ([.[]|select(has("retired")|not)|.id] - $done | length == 0)
        ' "$state/issues.json" >/dev/null || die "unpublished issues remain"
    fi
}

# Atomic replacement; retain all IDs and execution definitions of started tasks.
amend_issues() (
    local input=$1 staged digest manifest slug
    check_tools
    [[ -f "$state/issues.json" ]] || die "not an issue campaign"
    staged=$(mktemp "$state/.issues.XXXXXX")
    trap 'rm -f -- "$staged"' EXIT
    cp -- "$input" "$staged"
    validate_issue_manifest "$staged"
    lock_claims
    [[ -f "$registry" && "$(cat "$registry")" == "$state" ]] || die "campaign closed during amendment"
    [[ ! -e "$state/migrating" ]] || die "campaign migration in progress"
    expire_claims
    slug=$(github_remote_slug || true)
    jq -e --arg slug "$slug" --slurpfile old "$state/issues.json" \
        --slurpfile claims <(issue_claims) --slurpfile queue <(queue_records) \
        --slurpfile expired <(expired_issue_claims) '
      . as $new |
      ($old[0] | map({key:.id,value:.}) | from_entries) as $before |
      ($new | map({key:.id,value:.}) | from_entries) as $after |
      ([$claims[0][].issue, $queue[0][].issue, $expired[0][].issue] | map(select(. != null)) | unique) as $started |
      if (($before|keys) - ($after|keys) | length) != 0 then error("cannot remove existing issues")
      elif any($new[]; . as $task | .retired != $before[$task.id].retired) then error("use retire-issue to change retirement metadata")
      elif any($started[]; . as $id |
          $before[$id] as $previous | $after[$id] as $next |
          ($previous | del(.priority)) as $execution |
          $execution != ($next | del(.priority)) and
          ( ($slug | length) > 0 and
            ($previous.url == null or $previous.url == "") and
            $next.url == ("https://github.com/" + $slug + "/issues/" + $id) and
            ($previous | del(.url,.priority)) == ($next | del(.url,.priority)) | not))
      then error("cannot redefine started issues")
      else true end
    ' "$staged" >/dev/null || die "invalid live issue amendment"
    mkdir -p "$state/manifests"
    for manifest in "$state/issues.json" "$staged"; do
        digest=$(git_repo hash-object "$manifest")
        if [[ ! -f "$state/manifests/$digest.json" ]]; then
            cp -- "$manifest" "$state/manifests/$digest.json"
        fi
    done
    mv -- "$staged" "$state/issues.json"
    unlock_claims
    say "amended issue manifest to $(jq length "$state/issues.json") tasks; history $state/manifests"
)

# Retire only obsolete, unneeded work. A retired issue is terminal for
# campaign completion, not a publication receipt or a satisfied prerequisite.
# The manifest is the atomic authority, including after a crash. Retain all
# source revisions for the ordinary checkpoint archival process.
retire_issue() (
    local issue=$1 reason=$2 coordinator plan reference staged digest record manifest
    [[ "$issue" =~ ^[1-9][0-9]*$ && -n "$reason" ]] || die "retire-issue requires issue and reason"
    check_tools
    [[ -f "$state/issues.json" ]] || die "not an issue campaign"
    coordinator=$(configured_coordinator)
    if [[ -n "$coordinator" ]]; then
        exec {retirement_fd}>"$(dirname "$coordinator")/registry.lock"
        flock -x "$retirement_fd"
    fi
    lock_claims
    [[ -f "$registry" && "$(cat "$registry")" == "$state" && ! -e "$state/migrating" ]] ||
        die "campaign is not available"
    jq -e --arg issue "$issue" 'any(.[]; .id==$issue and (has("retired")|not))' "$state/issues.json" >/dev/null ||
        die "unknown or already retired issue"
    if issue_claims | jq -e --arg issue "$issue" 'any(.[]; .issue==$issue)' >/dev/null; then
        die "issue has an active claim"
    fi
    if queue_records | jq -e --arg issue "$issue" 'any(.[]; .issue==$issue and
        (.status=="published" or .status=="running" or .status=="staging"))' >/dev/null; then
        die "issue is published or in flight"
    fi
    hardware_require_no_holds "$issue"
    plan=$(queue_plan)
    reference=$(jq -er --arg issue "$issue" '.campaign + "#" + $issue' <<<"$plan")
    jq -e --arg reference "$reference" '.ranking[$reference].impact == 0' <<<"$plan" >/dev/null ||
        die "unfinished dependants require this issue"
    staged=$(mktemp "$state/.issues.XXXXXX")
    trap 'rm -f -- "$staged"' EXIT
    jq --arg issue "$issue" --arg reason "$reason" 'map(if .id==$issue then .retired=$reason else . end)' "$state/issues.json" >"$staged"
    validate_issue_manifest "$staged"
    mkdir -p "$state/manifests"
    for manifest in "$state/issues.json" "$staged"; do
        digest=$(git_repo hash-object "$manifest")
        [[ -f "$state/manifests/$digest.json" ]] || cp -- "$manifest" "$state/manifests/$digest.json"
    done
    mv -- "$staged" "$state/issues.json"
    shopt -s nullglob
    for record in "$state/queue/"*.json; do
        if jq -e --arg issue "$issue" '.issue==$issue and (.status=="pending" or .status=="failed")' "$record" >/dev/null; then
            queue_update "$record" retired "$reason"
        fi
    done
    unlock_claims
    say "retired issue $issue without publication: $reason"
)
