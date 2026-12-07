#!/usr/bin/env bash
# Exercise real queue files and the same selector used by drain_queue.
set -euo pipefail
SKILLS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
state=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-priority.XXXXXX")
root=$state
trap 'rm -rf -- "$root"' EXIT
mkdir "$state/queue"
source "$SKILLS/scripts/lint_campaign_queue.sh"
job() {
    jq -n --arg job "$1" --arg issue "$2" --arg status "$3" \
        '{job:$job,issue:$issue,status:$status}' >"$state/queue/$1.json"
}
expect() {
    local actual
    actual=$(next_validation_job)
    [[ "$actual" == "$1" ]] || { printf 'expected %s, got %s\n' "$1" "$actual" >&2; exit 1; }
}
job 000000001 1 pending
job 000000002 2 pending
job 000000003 3 pending
expect 000000001
cat >"$state/issues.json" <<'JSON'
[
 {"id":"1","depends":[]},
 {"id":"2","depends":[]},
 {"id":"3","depends":[]},
 {"id":"4","depends":["2"]},
 {"id":"5","depends":["2"]},
 {"id":"6","depends":["4","5"]},
 {"id":"7","depends":["3"]},
 {"id":"8","depends":["7"]},
 {"id":"9","depends":["8"]}
]
JSON
# 2 and 3 each have three distinct descendants, despite 2's diamond.
expect 000000002
job 000000002 2 failed
expect 000000003
# A recovered high-impact submission gets its priority back.
job 000000004 2 pending
expect 000000003
job 000000003 3 failed
expect 000000004
job 000000005 4 published
job 000000006 5 published
job 000000007 6 published
# Published descendants no longer contribute.
expect 000000001
job 000000004 2 running
expect 000000004
job 000000004 2 published
job 000000001 1 published
expect ''
printf 'Dependency-priority queue tests passed.\n'

# Three campaigns, repeated gate declarations, a cross-repository diamond,
# and an unrelated unresolved cycle. A running but blocked job cannot win.
root=$state
producer="$root/producer"; consumer="$root/consumer"; release="$root/release"
mkdir -p "$producer/queue" "$consumer/queue" "$release/queue"
cat > "$producer/issues.json" <<'JSON'
[
 {"id":"1","depends":[]},
 {"id":"2","depends":[]},
 {"id":"3","depends":["1"]},
 {"id":"4","depends":["1"]},
 {"id":"5","depends":["3","4"]},
 {"id":"6","depends":[]}
]
JSON
cat > "$consumer/issues.json" <<'JSON'
[
 {"id":"1","depends":[]},
 {"id":"2","depends":["1"]},
 {"id":"3","depends":["1"]},
 {"id":"4","depends":["2","3"]},
 {"id":"5","depends":[]},
 {"id":"6","depends":[]},
 {"id":"7","depends":["6"]}
]
JSON
cat > "$release/issues.json" <<'JSON'
[{"id":"1","depends":[]},{"id":"2","depends":[]}]
JSON
registry="$root/registry.json"
jq -n --arg p "$producer" --arg c "$consumer" --arg r "$release" '
 {repositories:{producer:{state:$p},consumer:{state:$c},release:{state:$r}},
  external_gates:[
    {issue:"consumer#1",requires:["producer#1"]},
    {issue:"consumer#1",requires:["producer#1"]},
    {issue:"release#1",requires:["consumer#4","producer#5"]},
    {issue:"producer#6",requires:["consumer#6"]},
    {issue:"consumer#6",requires:["producer#6"]}
  ]}' > "$registry"
for directory in "$producer" "$consumer" "$release"; do
    jq -n --arg coordinator "$registry" '{coordinator:$coordinator}' > "$directory/config.json"
done
state=$producer
job 000000001 2 pending
job 000000002 1 pending
job 000000003 3 running
job 000000004 6 pending
state=$consumer
job 000000001 1 running
job 000000002 5 pending
job 000000003 6 pending
state=$release
job 000000001 1 pending
job 000000002 2 pending
state=$producer
expect 000000002
# Explicitly prefer an infrastructure improvement (zero graph impact) while
# keeping the true transitive prerequisites of the second nomination ranked.
set_priorities() {
    jq --argjson priorities "$1" '.validation_priority=$priorities' "$registry" > "$registry.tmp"
    mv "$registry.tmp" "$registry"
}
set_priorities '["producer#2","consumer#4"]'
expect 000000001
queue_plan | jq -e '
    (.jobs[] | select(.reference=="producer#2") |
        .impact==0 and .validation_priority=={rank:1,target:"producer#2"}) and
    (.jobs[] | select(.reference=="producer#1") |
        .impact==8 and .validation_priority=={rank:2,target:"consumer#4"}) and
    (.jobs[] | select(.reference=="producer#3") |
        .validation_priority==null and .waiting_for==["producer#1"]) and
    (.jobs[] | select(.reference=="consumer#1") |
        .validation_priority=={rank:2,target:"consumer#4"} and .waiting_for==["producer#1"])
' >/dev/null
# Interrupted eligible validation takes precedence even over a nomination.
job 000000002 1 running
expect 000000002
job 000000002 1 pending
# Order is explicit, not derived from count or age. Priorities inherited
# across a diamond use the earliest target once, not the number of paths.
set_priorities '["release#1","producer#2","consumer#4"]'
expect 000000002
queue_plan | jq -e '
    (.jobs[] | select(.reference=="producer#1") |
        .validation_priority=={rank:1,target:"release#1"}) and
    (.jobs[] | select(.reference=="producer#2") |
        .validation_priority=={rank:2,target:"producer#2"})
' >/dev/null
# A blocked nominated job remains blocked, even if marked running. Its
# genuinely eligible prerequisites are preferred in their own campaign.
state=$consumer
expect 000000002
state=$release
expect 000000002
# Once the nominated target is accepted, priority ceases even on a prior
# failed receipt or a newly added historical edge; normal impact wins.
state=$producer
set_priorities '["producer#2"]'
job 000000001 2 published
job 000000005 2 failed
expect 000000002
queue_plan | jq -e 'all(.jobs[]; .validation_priority == null)' >/dev/null
rm "$state/queue/000000005.json"
job 000000001 2 pending
# Nominating an unresolved cycle cannot make either member runnable.
set_priorities '["producer#6"]'
expect 000000002
set_priorities '[]'
expect 000000002
queue_plan | jq -e '
  .cycle_blocked == ["consumer#6","consumer#7","producer#6"] and
  (.jobs[] | select(.reference=="producer#1") | .impact == 8) and
  (.jobs[] | select(.reference=="producer#3") | .waiting_for == ["producer#1"])
' >/dev/null
state=$consumer
expect 000000002
state=$release
expect 000000002
state=$producer
job 000000002 1 published
expect 000000003
state=$consumer
expect 000000001
# Historical coordination links cannot revoke published receipts, including
# old cycles. A fresh link blocks an unaccepted job at the final gate.
jq '.external_gates += [{issue:"producer#1",requires:["consumer#6"]}]' "$registry" > "$registry.tmp"
mv "$registry.tmp" "$registry"
queue_plan | jq -e '
  .historical_unmet == [{reference:"producer#1",waiting_for:["consumer#6"]}]
  and (.jobs[] | select(.reference=="consumer#1") | .waiting_for == [])
' >/dev/null
mkdir "$state/logs"
die() { printf '%s\n' "$*" >&2; exit 1; }
(
    lock_publication_gates 000000001
    # Another open file description cannot acquire the exclusive lock.
    if flock -xn "$root/registry.lock" true; then
        die 'publication did not hold coordinator lock'
    fi
    unlock_publication_gates
)
flock -xn "$root/registry.lock" true
jq '.external_gates += [{issue:"consumer#1",requires:["producer#2"]}]' "$registry" > "$registry.tmp"
mv "$registry.tmp" "$registry"
expect 000000002
if (lock_publication_gates 000000001); then die 'new publication gate ignored'; fi
[[ -f "$state/logs/queue-000000001.blocked" ]]
cp "$registry" "$root/valid-registry"
for bad in \
    '.external_gates += [{issue:"unknown#1",requires:[]}]' \
    '.external_gates += [{issue:"consumer#1",requires:["producer#999"]}]' \
    '.external_gates += [{issue:"consumer#1",requires:"producer#1"}]' \
    '.validation_priority = ["producer#999"]' \
    '.validation_priority = ["producer#1","producer#1"]' \
    '.validation_priority = ["invalid"]' \
    '.validation_priority = [1]' \
    '.validation_priority = "producer#1"' \
    '.validation_priority = null' \
    '.validation_priority = false' \
    '.repositories.release.state = .repositories.producer.state' \
    '.repositories.release.state = "/nonexistent-campaign-state"'; do
    jq "$bad" "$root/valid-registry" > "$registry"
    if next_validation_job >/dev/null 2>&1; then die "invalid registry accepted: $bad"; fi
done
cp "$root/valid-registry" "$registry"
state=$producer
job 000000001 2 published
state=$consumer
expect 000000001
state=$root
printf 'Cross-campaign admission and priority tests passed.\n'

# Numeric priority must rank new claims as well as already submitted jobs.
# A low-priority prerequisite inherits the unfinished high-priority goal;
# overlap only breaks ties within priority, and blocked work stays blocked.
source "$SKILLS/scripts/lint_campaign_issues.sh"
state="$root/numeric"
mkdir -p "$state/queue"
cat > "$state/issues.json" <<'JSON'
[
 {"id":"1","depends":[],"priority":100},
 {"id":"2","depends":[],"priority":300},
 {"id":"3","depends":["2"],"priority":10},
 {"id":"4","depends":[],"priority":20},
 {"id":"5","depends":[]}
]
JSON
# Real planner over the durable task graph, with readiness/overlap obtained
# from the claim-status model. Explicit selection still permits ready work.
statuses='[{"id":"1","status":"ready","conflicts":[]},{"id":"2","status":"ready","conflicts":["shared.rs"]},{"id":"3","status":"blocked","conflicts":[]},{"id":"4","status":"ready","conflicts":[]},{"id":"5","status":"ready","conflicts":[]}]'
ranked=$(rank_issue_status <<<"$statuses")
[[ $(select_issue "" <<<"$ranked" | jq -r .id) == 2 ]]
[[ $(select_issue 4 <<<"$ranked" | jq -r .id) == 4 ]]
[[ -z $(select_issue 3 <<<"$ranked") ]]
job 000000001 1 pending
job 000000002 2 pending
job 000000003 4 pending
expect 000000002
job 000000001 1 running
expect 000000001
job 000000001 1 pending
# Live reprioritization of a queued task affects its next selection.
jq 'map(if .id=="4" then .priority=0 else . end)' "$state/issues.json" > "$state/next.json"
mv "$state/next.json" "$state/issues.json"
expect 000000003
ranked=$(rank_issue_status <<<"$statuses")
[[ $(select_issue "" <<<"$ranked" | jq -r .id) == 4 ]]
# Once a nominated goal is published it cannot boost old prerequisites.
job 000000004 3 published
queue_plan | jq -e '.ranking["local#2"].effective_priority == 300 and .ranking["local#5"].effective_priority == 100' >/dev/null
# Invalid numeric metadata is rejected rather than silently defaulted.
for bad in null false -1 1001 1.5 '"urgent"'; do
    jq --argjson value "$bad" '.[0].priority=$value' "$state/issues.json" >"$state/bad.json"
    cp "$state/issues.json" "$state/valid.json"
    mv "$state/bad.json" "$state/issues.json"
    if queue_plan >/dev/null 2>&1; then die "invalid numeric priority accepted: $bad"; fi
    mv "$state/valid.json" "$state/issues.json"
done
printf 'Shared worker/validator numeric priority and inheritance tests passed.\n'
