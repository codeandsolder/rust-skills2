# Bounded issue-mode transaction batching. Sourced by lint_campaign_queue.sh.
# shellcheck shell=bash
# shellcheck disable=SC2154
clear_validation_markers() {
    local job=$1
    rm -f -- "$state/logs/queue-$job.conflict.json" "$state/logs/queue-$job.retry" "$state/logs/queue-$job.blocked"
}

# Do not wait for a batch. Take the highest priority ready submission first,
# then up to three compatible pending submissions from the same plan.
# Interrupted jobs are replayed individually after journal recovery. The
# shared smoke may depend on NGSPICE_BIN, so only identical recorded shared
# oracle contexts may use one shared gate.
next_validation_jobs() {
    local plan first status oracle candidate candidate_oracle count=1
    if [[ ! -f "$state/issues.json" ]]; then next_validation_job; return; fi
    plan=$(queue_plan) || return
    first=$(jq -r '.next // empty' <<<"$plan") || return
    [[ -n "$first" ]] || return 0
    printf '%s\n' "$first"
    status=$(jq -er .status "$state/queue/$first.json") || return
    [[ "$status" == pending ]] || return 0
    oracle=$(jq -r '.oracle // ""' "$state/queue/$first.json") || return
    while IFS= read -r candidate; do
        [[ "$candidate" != "$first" ]] || continue
        candidate_oracle=$(jq -r '.oracle // ""' "$state/queue/$candidate.json") || return
        [[ "$candidate_oracle" == "$oracle" ]] || continue
        printf '%s\n' "$candidate"
        count=$((count+1))
        if ((count>=4)); then break; fi
    done < <(jq -r '.campaign as $current | .jobs[] |
        select(.campaign==$current and .status=="pending" and .waiting_for==[]) | .job' <<<"$plan")
    return 0
}

batch_records() {
    local job
    for job in "$@"; do printf '%s\n' "$state/queue/$job.json"; done
}

# Write immutable intent and qualified records before the only target push.
# The receipt records the exact ordered members, not intermediate merge tips.
validate_batch() {
    local journal=$1 tip revision prior record source oracle job
    shift
    local -a records
    mapfile -t records < <(batch_records "$@")
    tip=$(remote_tip)
    jq -s --arg baseline "$tip" --arg target "$target" --arg policy "$skills_revision" '
        {baseline:$baseline,target:$target,policy:$policy,
         members:map({job,issue,source,queue_branch,focused,oracle,files})}
    ' "${records[@]}" >"$journal/intent.tmp"
    mv "$journal/intent.tmp" "$journal/intent.json"
    oracle=$(jq -r '.oracle // ""' "${records[0]}")
    if [[ -n "$oracle" ]]; then export NGSPICE_BIN="$oracle"; fi
    validator_checkout "$tip"
    if [[ "$direct_default" != true ]]; then
        inventory "$work" "$tip" "$state/build/validator"
    fi
    for record in "${records[@]}"; do
        source=$(jq -er .source "$record")
        prior=$(git_work rev-parse HEAD)
        # Reconcile a previously integrated source individually. Do not
        # bypass per-member scope checks for a redundant merge.
        if git_repo merge-base --is-ancestor "$source" "$prior"; then
            die "batch contains a previously integrated source"
        fi
        merge_submission "$record" "$prior"
    done
    revision=$(git_work rev-parse HEAD)
    [[ "$revision" != "$tip" ]] || die "batch sources already present; reconcile individually"
    if [[ "$direct_default" != true ]]; then
        inventory "$work" "$revision" "$state/build/validator"
        compare_inventory "$tip" "$revision"
    fi
    git_work diff --no-color -U0 "$tip" "$revision" >"$state/logs/$revision.patch"
    jq --arg candidate "$revision" '. + {candidate:$candidate}' "$journal/intent.json" >"$journal/candidate.tmp"
    mv "$journal/candidate.tmp" "$journal/candidate.json"
    validate "$revision" "$tip" "${records[@]}"
    lock_publication_gates "$@"
    # This file is the durable proof of completed checks and final gate
    # revalidation. A crash or uncertain push result can be reconciled by
    # testing ancestry of this exact candidate, not an individual source.
    cp "$journal/candidate.json" "$journal/qualified.tmp"
    mv "$journal/qualified.tmp" "$journal/qualified.json"
    if ! git_work push origin "$revision:refs/heads/$target"; then
        if [[ "$(remote_tip)" != "$tip" ]]; then
            for job in "$@"; do touch "$state/logs/queue-$job.retry"; done
        fi
        die "batch target publication failed"
    fi
    unlock_publication_gates
}

# Called only with the validator lock. The target must contain the exact
# qualified candidate; an intent or intermediate merge cannot release work.
# Commit the acceptance journal before changing any per-job receipt.
finalize_batch() {
    local journal=$1 observed=$2 candidate member job record source existing
    local -a jobs
    candidate=$(jq -er .candidate "$journal/qualified.json")
    [[ $(jq -er .target "$journal/qualified.json") == "$target" ]] || die "batch target changed"
    git_repo merge-base --is-ancestor "$candidate" "$observed" || die "batch candidate is not published"
    mapfile -t jobs < <(jq -er '.members[].job' "$journal/qualified.json")
    ((${#jobs[@]} > 1)) || die "invalid batch journal"
    lock_claims
    # Check every durable member before changing any receipt.
    for job in "${jobs[@]}"; do
        [[ "$job" =~ ^[0-9]{9}$ ]] || die "invalid batch job"
        record="$state/queue/$job.json"
        member=$(jq -ce --arg job "$job" '.members[]|select(.job==$job)' "$journal/qualified.json")
        jq -e --argjson member "$member" '
            ({job,issue,source,queue_branch,focused,oracle,files}==$member)
            and (.status=="running" or .status=="pending" or .status=="published")
        ' "$record" >/dev/null || die "batch member changed: $job"
        source=$(jq -er .source "$record")
        git_repo merge-base --is-ancestor "$source" "$candidate" || die "batch member not contained: $job"
        if [[ $(jq -er .status "$record") == published ]]; then
            existing=$(jq -er .detail "$record")
            [[ "$existing" == "$candidate" ]] || die "conflicting batch receipt: $job"
        fi
    done
    if [[ ! -f "$journal/accepted.json" ]]; then
        jq --arg observed "$observed" '. + {observed_tip:$observed}' \
            "$journal/qualified.json" >"$journal/accepted.tmp"
        mv "$journal/accepted.tmp" "$journal/accepted.json"
    fi
    # Each member may become visible independently only after the combined
    # target and the recoverable acceptance journal are already durable.
    for job in "${jobs[@]}"; do
        printf '%s\n' "$candidate" >"$state/queue/$job.merged.tmp"
        mv "$state/queue/$job.merged.tmp" "$state/queue/$job.merged"
        queue_update "$state/queue/$job.json" published "$candidate"
    done
    touch "$journal/finalized"
    unlock_claims
    for job in "${jobs[@]}"; do
        claim="$state/queue/$job.json"
        cleanup_submission_refs "$candidate"
        close_published_issue "$claim" "$candidate" || true
        say "queue job $job published in batch ${journal##*/}"
    done
}

# An interrupted batch is accepted only if its qualified candidate is an
# ancestor of the actual remote tip. Otherwise keep its submitted work for
# ordinary validation. Ancestry errors other than "not an ancestor" are fatal.
recover_batch() {
    local journal=$1 tip candidate rc
    if [[ ! -f "$journal/qualified.json" ]]; then
        touch "$journal/not-published"
        return
    fi
    tip=$(remote_tip)
    candidate=$(jq -er .candidate "$journal/qualified.json")
    if git_repo merge-base --is-ancestor "$candidate" "$tip"; then
        finalize_batch "$journal" "$tip"
    else
        rc=$?
        [[ "$rc" == 1 && ! -f "$journal/accepted.json" ]] || die "cannot reconcile batch publication"
        touch "$journal/not-published"
    fi
}

recover_batch_publications() {
    local journal
    [[ -d "$state/batches" ]] || return 0
    for journal in "$state/batches/"batch.*; do
        [[ -d "$journal" && ! -e "$journal/finalized" && ! -e "$journal/not-published" ]] || continue
        recover_batch "$journal"
    done
}

requeue_validation_group() {
    local detail=$1 job
    shift
    lock_claims
    for job in "$@"; do
        queue_update "$state/queue/$job.json" pending "$detail"
    done
    unlock_claims
}

run_validation_group() {
    local journal job rc started build mid
    if [[ -e "$state/migrating" ]]; then
        requeue_validation_group "campaign migration; retained submission" "$@"
        return
    fi
    if (($#==1)); then run_validation_single "$1"; return; fi
    mkdir -p "$state/batches"
    journal=$(mktemp -d "$state/batches/batch.XXXXXXXX")
    for job in "$@"; do
        clear_validation_markers "$job"
        printf 'Batch transaction: %s/validation.log\n' "$journal" >>"$state/logs/queue-$job.log"
    done
    say "validating queue batch ${journal##*/}: $*"
    # Do not place this subshell in a conditional; errexit must stay active
    # inside all of the validation helpers.
    set +e
    (
        set -e
        # Used by the EXIT trap below.
        # shellcheck disable=SC2034
        started=$SECONDS
        build="$state/build/validator"
        rm -rf -- "$build"
        mkdir -p "$build"
        trap 'rc=$?; rm -rf -- "$build"; printf "Timing: validation batch %ss (exit %s)\n" "$((SECONDS-started))" "$rc"' EXIT
        validate_batch "$journal" "$@"
    ) >"$journal/validation.log" 2>&1
    rc=$?
    set -e
    # Even on a nonzero push result, the remote may have accepted the exact
    # candidate. Recover before considering subdivision or any requeue.
    recover_batch "$journal"
    if [[ -e "$journal/finalized" ]]; then return; fi
    ((rc!=0)) || die "successful batch is missing its remote publication"
    for job in "$@"; do
        if [[ -f "$state/logs/queue-$job.blocked" || -f "$state/logs/queue-$job.retry" ]]; then
            requeue_validation_group "batch publication prerequisites or target changed; retry" "$@"
            return
        fi
    done
    # A combined failure is not proof of any individual failure. Subdivide
    # only the failed group, in priority order, then validate each exact new
    # candidate against the current target. Stop promptly at migration.
    mid=$(($#/2))
    local -a members=("$@")
    say "batch ${journal##*/} failed; isolating $mid and $(($#-mid)) submissions"
    run_validation_group "${members[@]:0:mid}"
    run_validation_group "${members[@]:mid}"
}

