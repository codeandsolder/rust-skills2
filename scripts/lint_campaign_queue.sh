# Sourced by lint_campaign.sh. All paths/configuration belong to its campaign.
# shellcheck shell=bash
# These functions are sourced by lint_campaign.sh; its shared state is initialized there.
# shellcheck disable=SC2154
queue_records() {
    local -a records
    shopt -s nullglob
    records=("$state/queue/"*.json)
    if (("${#records[@]}")); then
        if [[ -f "$state/issues.json" ]]; then
            jq -s --slurpfile tasks "$state/issues.json" '
              ($tasks[0]|map(select(has("retired"))|.id)) as $retired |
              map(if (.issue as $id | ($retired|index($id))!=null) and
                  (.status=="pending" or .status=="failed") then .status="retired" else . end)' "${records[@]}"
        else jq -s '.' "${records[@]}"; fi
    else printf '[]\n'; fi
}

configured_coordinator() {
    local configuration="$state/config.json"
    if [[ -f "$configuration" ]]; then
        jq -er '.coordinator // ""' "$configuration"
    fi
}

queue_snapshot() {
    local name=$1 directory=$2
    local -a records
    [[ -d "$directory/queue" ]] || { printf 'Missing queue: %s\n' "$directory" >&2; return 1; }
    shopt -s nullglob
    records=("$directory/queue/"*.json)
    # Discard full claim/file scopes before serializing cross-campaign
    # receipts. An empty queue is an empty slurp, never interactive stdin.
    jq -cs --arg name "$name" --slurpfile tasks "$directory/issues.json" '
        {name: $name, tasks: $tasks[0],
         queue: [ .[] | select(.status == "pending" or .status == "running"
             or .status == "staging" or .status == "failed" or .status == "published")
             | {job, issue, status} ]}' "${records[@]}" </dev/null
}

# Read each atomic manifest and receipt once. The registry is read as one
# document; never acquire its lock while the caller holds claims.lock.
# Publication rechecks under the registry lock after the expensive gate.
queue_plan() {
    local coordinator specification current gates priorities entry name directory entries
    if (($#)); then coordinator=$1
    else coordinator=$(configured_coordinator) || return 1
    fi
    if [[ -z "$coordinator" ]]; then
        queue_snapshot local "$state" |
            jq -s --arg current local --argjson gates '[]' --argjson priorities '[]' -f "$SKILLS/scripts/lint_campaign_plan.jq"
        return
    fi
    specification=$(jq -ce '
        def identifier: type == "string" and length > 0 and (contains("#") | not);
        def reference: type == "string" and test("^[^#]+#[1-9][0-9]*$");
        if (.repositories | type == "object" and length > 0)
            and all(.repositories | to_entries[];
                (.key | identifier) and (.value.state | type == "string" and startswith("/")))
            and ([.repositories[].state] | length == (unique | length))
            and (.external_gates | type == "array" and all(.[];
                (.issue | reference) and (.requires | type == "array" and all(.[]; reference))))
            and ((if has("validation_priority") then .validation_priority else [] end)
                | type == "array" and all(.[]; reference)
                    and (length == (unique | length)))
        then . else error("invalid campaign coordinator registry") end' "$coordinator") || return 1
    current=$(jq -er --arg state "$state" '
        .repositories | to_entries[] | select(.value.state == $state) | .key' <<<"$specification") || {
        printf 'Campaign state is not registered: %s\n' "$state" >&2
        return 1
    }
    gates=$(jq -c '.external_gates' <<<"$specification") || return 1
    priorities=$(jq -c '.validation_priority // []' <<<"$specification") || return 1
    entries=$(jq -c '.repositories | to_entries[]' <<<"$specification") || return 1
    (
        while IFS= read -r entry; do
            name=$(jq -er .key <<<"$entry") || exit 1
            directory=$(jq -er .value.state <<<"$entry") || exit 1
            queue_snapshot "$name" "$directory" || exit 1
        done <<<"$entries"
    ) | jq -s --arg current "$current" --argjson gates "$gates" --argjson priorities "$priorities" -f "$SKILLS/scripts/lint_campaign_plan.jq"
}

# Caller holds claims.lock. Retry an eligible interrupted running job first.
# Pending issue jobs respect explicit coordinator priorities and then unique
# unfinished transitive dependants across campaigns; lint-only remains FIFO.
next_validation_job() {
    if [[ ! -f "$state/issues.json" ]]; then
        queue_records | jq -r '
          map(select(.status=="pending" or .status=="running"))
          | sort_by((.status!="running"),.job) | .[0].job // empty'
        return
    fi
    queue_plan | jq -r '.next // empty'
}

# Hold the coordinator's shared lock only around the final prerequisite
# check and push. Registry writers take its exclusive lock before amending
# manifests/gates. No claims lock is held here, avoiding lock inversion.
lock_publication_gates() {
    local coordinator job=$1
    [[ -f "$state/issues.json" ]] || return 0
    coordinator=$(configured_coordinator) || return 1
    if [[ -n "$coordinator" ]]; then
        exec {publication_fd}>"$(dirname "$coordinator")/registry.lock"
        flock -s "$publication_fd" || return 1
    fi
    if ! queue_plan "$coordinator" | jq -e --arg job "$job" '
        .campaign as $current | .jobs as $plan |
        any($plan[]; .campaign == $current and .job == $job
            and .waiting_for == [] and .status == "running")' >/dev/null; then
        touch "$state/logs/queue-$job.blocked"
        die "publication prerequisites are no longer satisfied"
    fi
}

unlock_publication_gates() {
    if [[ -n "${publication_fd:-}" ]]; then
        flock -u "$publication_fd"
        exec {publication_fd}>&-
    fi
}

# Association changes are explicit and use the existing campaign config.
# The coordinator remains the authoritative source of cross-repo gates.
associate_coordinator() {
    local coordinator
    [[ -f "$state/issues.json" ]] || die "coordinate requires an issue campaign"
    coordinator=$(realpath -e -- "$1")
    [[ -f "$coordinator" ]] || die "coordinator must be a regular registry file"
    validator_lock
    lock_claims
    queue_plan "$coordinator" >/dev/null || die "invalid coordinator association"
    if [[ "$coordinator" != "$(configured_coordinator)" ]]; then
        hardware_require_released
        hardware_require_no_holds
    fi
    jq --arg coordinator "$coordinator" '.coordinator=$coordinator' "$config" >"$config.tmp"
    mv -- "$config.tmp" "$config"
    unlock_claims
    validator_unlock
    say "associated campaign with coordinator $coordinator"
}
reserved_queue() {
    queue_records | jq -c '[.[] | select(.status=="staging" or .status=="pending" or .status=="running" or .status=="failed") | .files[]]'
}
queue_update() {
    local record=$1 status=$2 detail=${3:-}
    jq --arg status "$status" --arg detail "$detail" \
        '.status=$status | .detail=$detail' "$record" >"$record.tmp"
    mv -- "$record.tmp" "$record"
}
next_job() {
    local n=0
    if [[ -f "$state/sequence" ]]; then read -r n <"$state/sequence"; fi
    n=$((n+1))
    printf '%s\n' "$n" >"$state/sequence.tmp"
    mv "$state/sequence.tmp" "$state/sequence"
    printf '%09d' "$n"
}
enqueue() {
    local revision tip shared job record queue_branch staging oracle
    revision=$(git_work rev-parse HEAD)
    tip=$(remote_tip)
    if git_repo merge-base --is-ancestor "$revision" "$tip"; then
        remove_claim "$tip"
        say "already integrated: $revision"
        return
    fi
    shared=$(git_repo merge-base "$tip" "$revision")
    scope_diff "$shared" "$revision"
    (cd "$work"; focused_gate preflight "$focused") || die "focused selection preflight failed"
    clean_at "$work"
    lock_claims
    staging=$(queue_records | jq -r --arg w "$worker" --arg r "$revision" \
        'map(select(.status=="staging" and .worker==$w and .source==$r))|.[0].job // empty')
    if [[ -n "$staging" ]]; then
        job=$staging
        record="$state/queue/$job.json"
        queue_branch=$(jq -er .queue_branch "$record")
        jq -e --argjson focus "$focused" '.focused==$focus' "$record" >/dev/null || die "staged submission has a different focused contract"
    else
        job=$(next_job)
        record="$state/queue/$job.json"
        queue_branch="lint-campaign/${id:0:12}/queue-$job"
        git_repo update-ref "refs/heads/$queue_branch" "$revision" ""
        # A recovered claim retains its original oracle unless the worker
        # explicitly selects another (or explicitly clears the selection).
        oracle=${NGSPICE_BIN-$(jq -r '.oracle // ""' "$claim")}
        jq --arg job "$job" --arg source "$revision" --arg branch "$queue_branch" \
            --argjson focused "$focused" --arg oracle "$oracle" \
            '. + {job:$job,source:$source,queue_branch:$branch,focused:$focused,oracle:$oracle,status:"staging",
              cleanup_refs:((.cleanup_refs // []) + [.branch,$branch] | unique),detail:""}' \
            "$claim" >"$record.tmp"
        mv "$record.tmp" "$record"
    fi
    unlock_claims
    # Durable submission; no validation or target write in an editor process.
    git_repo push origin "$revision:refs/heads/$queue_branch"
    lock_claims
    clean_at "$work"
    [[ "$(git_work rev-parse HEAD)" == "$revision" ]] || die "claim changed during submission"
    git_repo worktree remove "$work"
    git_repo update-ref -d "refs/heads/$topic" "$revision"
    rm -- "$claim"
    queue_update "$record" pending "ready for serial validator"
    unlock_claims
    rm -rf -- "$state/build/$worker"
    printf 'Queued %s (%s); worker %s is free to claim again.\n' "$job" "$revision" "$worker"
}
validator_lock() {
    exec {validator_fd}>"$state/validator.lock"
    flock -n "$validator_fd" || die "validator already active"
}
validator_unlock() {
    flock -u "$validator_fd"
    exec {validator_fd}>&-
}
validator_checkout() {
    local revision=$1
    work="$workroot/.validator"
    if [[ -d "$work" ]]; then
        # Only the exclusively locked validator owns this disposable checkout.
        [[ -z "$(git_work symbolic-ref -q HEAD || true)" ]] || die "validator is not detached"
        git_work reset --hard --quiet "$revision"
        git_work clean -fd --quiet
    else
        git_repo worktree add --quiet --detach "$work" "$revision"
    fi
    clean_at "$work"
}
cleanup_submission_refs() {
    local accepted=$1 branch ref found sha
    while IFS= read -r branch; do
        ref="refs/heads/$branch"
        found=$(git_repo ls-remote --heads origin "$ref") || continue
        if [[ -n "$found" ]]; then
            sha=${found%%$'\t'*}
            if git_repo merge-base --is-ancestor "$sha" "$accepted"; then
                git_repo push --force-with-lease="$ref:$sha" origin ":$ref" ||
                    say "retained remote checkpoint $ref"
            fi
        fi
        if sha=$(git_repo rev-parse --verify "$ref" 2>/dev/null) &&
            git_repo merge-base --is-ancestor "$sha" "$accepted"; then
            git_repo update-ref -d "$ref" "$sha" || true
        fi
    done < <(jq -r '.cleanup_refs[]' "$claim")
}
merge_submission() {
    local record=$1 tip=$2 source shared job
    claim=$record
    source=$(jq -er .source "$record")
    job=$(jq -er .job "$record")
    shared=$(git_repo merge-base "$tip" "$source")
    scope_diff "$shared" "$source"
    if ! git_work merge --no-edit "$source"; then
        if [[ -f "$state/issues.json" ]]; then
            git_work diff --name-only --diff-filter=U -z |
                jq -Rs --arg tip "$tip" --arg source "$source" \
                    '{target:$tip,source:$source,paths:(split("\u0000")|map(select(length>0)))}' \
                    >"$state/logs/queue-$job.conflict.tmp"
            if jq -e '.paths|length>0' "$state/logs/queue-$job.conflict.tmp" >/dev/null; then
                mv "$state/logs/queue-$job.conflict.tmp" "$state/logs/queue-$job.conflict.json"
            else
                rm -f "$state/logs/queue-$job.conflict.tmp"
            fi
        fi
        die "merge failed; recover job $job to reconcile against current target"
    fi
    scope_diff "$tip" "$(git_work rev-parse HEAD)"
}

validate_job() {
    local record=$1 tip source revision oracle job
    claim=$record
    worker=$(jq -er .worker "$record")
    job=$(jq -er .job "$record")
    source=$(jq -er .source "$record")
    oracle=$(jq -r '.oracle // ""' "$record")
    if [[ -n "$oracle" ]]; then export NGSPICE_BIN="$oracle"; fi
    tip=$(remote_tip)
    if git_repo merge-base --is-ancestor "$source" "$tip"; then
        revision=$tip
    else
        validator_checkout "$tip"
        merge_submission "$record" "$tip"
        revision=$(git_work rev-parse HEAD)
        (cd "$work"; focused_gate preflight "$(jq -ec .focused "$record")") || die "merged candidate focused selection preflight failed"
        clean_at "$work"
        # Direct-main campaigns use their configured shared CI gate in
        # validate(), not a separate historical Clippy inventory.
        if [[ "$direct_default" != true || ! -f "$state/issues.json" ]]; then
            # A stale selector must fail before even compiling the baseline.
            # Reuse the same validator worktree/build directory for both
            # inventories, restoring the exact already-merged candidate.
            if [[ ! -f "$state/inventory/$tip.json" ]]; then
                validator_checkout "$tip"
                inventory "$work" "$tip" "$state/build/validator"
                validator_checkout "$revision"
            fi
            inventory "$work" "$revision" "$state/build/validator"
            compare_inventory "$tip" "$revision"
        fi
        git_work diff --no-color -U0 "$tip" "$revision" >"$state/logs/$revision.patch"
        validate "$revision" "$tip" "$record"
        # Admission can change during the regression gate. Recheck under
        # the coordinator lock before making the candidate visible.
        lock_publication_gates "$job"
        # The sole validator is the only campaign writer. Never force-push.
        if ! git_work push origin "$revision:refs/heads/$target"; then
            if [[ "$(remote_tip)" != "$tip" ]]; then
                touch "$state/logs/queue-$job.retry"
            fi
            die "target publication failed"
        fi
        unlock_publication_gates
    fi
    printf '%s\n' "$revision" >"$state/queue/$job.merged.tmp"
    mv "$state/queue/$job.merged.tmp" "$state/queue/$job.merged"
    cleanup_submission_refs "$revision"
}
clear_validation_markers() {
    local job=$1
    rm -f -- "$state/logs/queue-$job.conflict.json" "$state/logs/queue-$job.retry" "$state/logs/queue-$job.blocked"
}

# Reuse only Cargo's own fingerprint-checked target within one locked drain.
# Never retain job receipts, scratch or failed build output. This is a bounded
# working directory, not a second persistent compiler cache.
validator_finish_build() {
    local build=$1 rc=$2 bytes
    if ((rc!=0)) || [[ -L "$build/target" || ! -d "$build/target" ]]; then
        rm -rf -- "$build"
        return
    fi
    find "$build" -mindepth 1 -maxdepth 1 ! -name target -exec rm -rf -- {} +
    bytes=$(du -s -B1 -- "$build/target" | cut -f1)
    if [[ ! "$bytes" =~ ^[0-9]+$ ]] || ((bytes>12*1024*1024*1024)); then
        rm -rf -- "$build"
    fi
}

run_validation_single() {
    local job=$1 record rc
    record="$state/queue/$job.json"
    clear_validation_markers "$job"
    say "validating queue job $job"
    # An if-condition would disable errexit throughout the function.
    set +e
    (
        set -e
        # Used by the EXIT trap below.
        # shellcheck disable=SC2034
        started=$SECONDS
        # The outer locked drain started clean. Only a preceding successful
        # transaction may have left its bounded Cargo target here.
        build="$state/build/validator"
        mkdir -p "$build"
        trap 'rc=$?; validator_finish_build "$build" "$rc"; printf "Timing: validation transaction %ss (exit %s)\n" "$((SECONDS-started))" "$rc"' EXIT
        validate_job "$record"
    ) >>"$state/logs/queue-$job.log" 2>&1
    rc=$?
    set -e
    lock_claims
    if ((rc==0)); then
        queue_update "$record" published "$(cat "$state/queue/$job.merged")"
    elif [[ -f "$state/logs/queue-$job.blocked" ]]; then
        queue_update "$record" pending "publication prerequisites changed; waiting for dependencies"
    elif [[ -f "$state/logs/queue-$job.retry" ]]; then
        queue_update "$record" pending "target advanced during publication; retry on latest main"
    elif [[ -f "$state/logs/queue-$job.conflict.json" ]]; then
        queue_update "$record" failed "merge conflict; recover $job to reconcile against current target"
    else
        queue_update "$record" failed "exit $rc; see $state/logs/queue-$job.log"
    fi
    unlock_claims
    say "queue job $job $(jq -r .status "$record")"
    if ((rc==0)); then
        close_published_issue "$record" "$(cat "$state/queue/$job.merged")" || true
    fi
}

drain_queue() {
    local job record tip staged old_claim original workpath source queue_ref
    while [[ -f "$registry" && ! -e "$state/migrating" ]]; do
        lock_claims
        expire_claims
        # Recover a crash after removing the editor worktree but before
        # marking its durable submission pending.
        while IFS= read -r staged; do
            record="$state/queue/$staged.json"
            workpath=$(jq -er .worktree "$record")
            [[ ! -e "$workpath" ]] || continue
            source=$(jq -er .source "$record")
            queue_ref="refs/heads/$(jq -er .queue_branch "$record")"
            [[ "$(git_repo rev-parse "$queue_ref")" == "$source" ]] || continue
            old_claim="$state/claims/$(jq -er .worker "$record").json"
            original=$(jq -er .branch "$record")
            if [[ -f "$old_claim" && "$(jq -er .branch "$old_claim")" == "$original" ]]; then
                git_repo update-ref -d "refs/heads/$original" "$source" || true
                rm -- "$old_claim"
            fi
            queue_update "$record" pending "recovered interrupted submission"
        done < <(queue_records | jq -r '.[]|select(.status=="staging")|.job')
        # A crashed running job is retried, checking ancestry before rebuilding.
        if ! job=$(next_validation_job); then
            unlock_claims
            say "cannot schedule validation; inspect the issue manifest and durable queue in $state"
            # A serving validator must recover after the manifest is repaired.
            # A one-shot drain, however, must not claim successful completion.
            [[ "$action" == serve ]] && return 0
            return 1
        fi
        if [[ -z "$job" ]]; then
            unlock_claims
            tip=$(git_repo rev-parse "refs/remotes/origin/$target")
            if [[ ( "$direct_default" != true || ! -f "$state/issues.json" ) && ! -f "$state/inventory/$tip.json" ]]; then
                inventory_tip "$tip"
            fi
            reconcile_periodically
            return
        fi
        record="$state/queue/$job.json"
        clear_validation_markers "$job"
        queue_update "$record" running "validating against latest target"
        unlock_claims
        reconcile_periodically
        if [[ -e "$state/migrating" ]]; then
            lock_claims
            queue_update "$record" pending "campaign migration; retained submission"
            unlock_claims
            return
        fi
        run_validation_single "$job"
    done
}
require_empty_queue() {
    [[ "$(reserved_queue)" == '[]' ]] || die "queued, running or failed submissions remain"
}
