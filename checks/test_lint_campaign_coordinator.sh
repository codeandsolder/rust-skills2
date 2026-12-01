#!/usr/bin/env bash
# Real Git publication across independent issue campaigns. No compilation or
# fake merge; the gate intentionally changes while a candidate validates.
set -euo pipefail
SKILLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tool="$SKILLS/scripts/lint_campaign.sh"
tmp=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-coordinator.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
registry="$tmp/registry.json"
for name in producer consumer; do
    repo="$tmp/$name"
    git init --quiet --bare -b main "$tmp/$name.git"
    git init --quiet -b main "$repo"
    git -C "$repo" config user.name 'Campaign test'
    git -C "$repo" config user.email 'campaign@example.invalid'
    git -C "$repo" remote add origin "$tmp/$name.git"
    printf 'initial\n' > "$repo/README.md"
    printf 'second\n' > "$repo/second.md"
    git -C "$repo" add .
    git -C "$repo" commit -qm initial
    git -C "$repo" push -q origin main
    printf '[{"id":"1","title":"First","depends":[],"paths":["README.md"]},{"id":"2","title":"Second","depends":[],"paths":["second.md"]}]\n' > "$tmp/$name-issues.json"
    (cd "$repo"; bash "$tool" init-issues "$tmp/$name-state" main "$tmp/$name-worktrees" "$tmp/$name-issues.json" 'test -f README.md')
done
jq -n --arg producer "$tmp/producer-state" --arg consumer "$tmp/consumer-state" '
 {repositories:{producer:{state:$producer},consumer:{state:$consumer}},
  external_gates:[{issue:"consumer#1",requires:["producer#1"]}]}' > "$registry"
run() { local name=$1 action=$2; shift 2; bash "$tool" "$action" "$tmp/$name-state" "$@"; }
for name in producer consumer; do
    run "$name" coordinate "$registry"
done
prepare() {
    local name=$1 issue=$2 file=$3
    run "$name" claim-issue "w$issue" "$issue" >/dev/null
    printf 'worker %s\n' "$issue" >> "$tmp/$name-worktrees/w$issue/$file"
    git -C "$tmp/$name-worktrees/w$issue" commit -qam worker
}
prepare consumer 1 README.md
# This is a legitimate registry writer using the shared lock. The new
# dependency is added after the initial selection but before target push.
cat > "$tmp/add-gate.sh" <<'GATE'
#!/usr/bin/env bash
set -euo pipefail
registry=$1
exec 9>"$(dirname "$registry")/registry.lock"
flock -x 9
jq '.external_gates += [{issue:"consumer#1",requires:["producer#2"]}] | .external_gates |= unique' "$registry" > "$registry.tmp"
mv "$registry.tmp" "$registry"
GATE
run consumer publish w1 "bash '$tmp/add-gate.sh' '$registry'"
run consumer drain
[[ $(jq -er .status "$tmp/consumer-state/queue/000000001.json") == pending ]]
[[ $(git --git-dir="$tmp/consumer.git" show main:README.md) == initial ]]
run consumer queue-plan | jq -e '.next == null and (.jobs[] | select(.reference=="consumer#1") | .waiting_for == ["producer#1"])' >/dev/null
prepare producer 1 README.md
run producer publish w1 'test -f README.md'
run producer drain
[[ $(jq -er .status "$tmp/producer-state/queue/000000001.json") == published ]]
run consumer drain
[[ $(jq -er .status "$tmp/consumer-state/queue/000000001.json") == pending ]]
[[ $(git --git-dir="$tmp/consumer.git" show main:README.md) == initial ]]
[[ -f "$tmp/consumer-state/logs/queue-000000001.blocked" ]]
run consumer queue-plan | jq -e '.next == null and (.jobs[] | select(.reference=="consumer#1") | .waiting_for == ["producer#2"])' >/dev/null
prepare producer 2 second.md
run producer publish w2 'test -f second.md'
run producer drain
run consumer drain
[[ $(jq -er .status "$tmp/consumer-state/queue/000000001.json") == published ]]
[[ $(git --git-dir="$tmp/consumer.git" show main:README.md) == $'initial\nworker 1' ]]
[[ ! -e "$tmp/consumer-state/logs/queue-000000001.blocked" ]]
printf 'Cross-campaign real publication and final gate recheck passed.\n'
