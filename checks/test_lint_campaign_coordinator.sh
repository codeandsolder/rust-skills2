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
  external_gates:[{issue:"consumer#1",requires:["producer#1"]}],
  validation_priority:["consumer#1"]}' > "$registry"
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
run consumer publish w1 --custom "bash '$tmp/add-gate.sh' '$registry'"
run consumer drain
[[ $(jq -er .status "$tmp/consumer-state/queue/000000001.json") == pending ]]
[[ $(git --git-dir="$tmp/consumer.git" show main:README.md) == initial ]]
run consumer queue-plan | jq -e '.next == null and (.jobs[] | select(.reference=="consumer#1") | .waiting_for == ["producer#1"])' >/dev/null
prepare producer 1 README.md
run producer publish w1 --custom 'test -f README.md'
run producer drain
[[ $(jq -er .status "$tmp/producer-state/queue/000000001.json") == published ]]
run consumer drain
[[ $(jq -er .status "$tmp/consumer-state/queue/000000001.json") == pending ]]
[[ $(git --git-dir="$tmp/consumer.git" show main:README.md) == initial ]]
[[ -f "$tmp/consumer-state/logs/queue-000000001.blocked" ]]
run consumer queue-plan | jq -e '.next == null and (.jobs[] | select(.reference=="consumer#1") | .waiting_for == ["producer#2"])' >/dev/null
prepare producer 2 second.md
run producer publish w2 --custom 'test -f second.md'
run producer drain
run consumer drain
[[ $(jq -er .status "$tmp/consumer-state/queue/000000001.json") == published ]]
[[ $(git --git-dir="$tmp/consumer.git" show main:README.md) == $'initial\nworker 1' ]]
[[ ! -e "$tmp/consumer-state/logs/queue-000000001.blocked" ]]
# The actual validator must honor an explicit zero-impact nomination,
# not just expose a sorted preview. The two focused receipts prove real
# publication order.
repo="$tmp/producer"
git -C "$repo" fetch -q origin main
git -C "$repo" reset -q --hard origin/main
printf 'initial\n' >"$repo/third.md"
printf 'initial\n' >"$repo/fourth.md"
git -C "$repo" add third.md fourth.md
git -C "$repo" commit -qm 'priority fixture paths'
git -C "$repo" push -q origin main
jq '. + [
    {id:"3",title:"Ordinary",depends:[],paths:["third.md"]},
    {id:"4",title:"Accelerator",depends:[],paths:["fourth.md"]}
]' "$tmp/producer-issues.json" >"$tmp/producer-extended.json"
run producer amend-issues "$tmp/producer-extended.json"
(
    flock -x 9
    jq '.validation_priority=["producer#4"]' "$registry" >"$registry.tmp"
    mv "$registry.tmp" "$registry"
) 9>"$tmp/registry.lock"
# The automatic claim uses the same explicit nomination as publication.
run producer claim-issue w4 >/dev/null
[[ $(jq -er .issue "$tmp/producer-state/claims/w4.json") == 4 ]]
printf 'worker 4\n' >> "$tmp/producer-worktrees/w4/fourth.md"
git -C "$tmp/producer-worktrees/w4" commit -qam worker
prepare producer 3 third.md
# Priority is mutable scheduling metadata, even on an existing live claim.
jq 'map(if .id=="4" then .priority=5 else . end)' "$tmp/producer-extended.json" > "$tmp/producer-reprioritized.json"
run producer amend-issues "$tmp/producer-reprioritized.json"
run producer issues | jq -e 'any(.[]; .id=="4" and .status=="claimed" and .effective_priority==5)' >/dev/null
jq 'map(if .id=="4" then .paths=["README.md"] else . end)' "$tmp/producer-reprioritized.json" > "$tmp/producer-invalid.json"
if run producer amend-issues "$tmp/producer-invalid.json"; then echo "started task scope mutation accepted" >&2; exit 1; fi
NGSPICE_BIN="$tmp/oracle-ordinary" run producer publish w3 --custom "printf '3\n' >> '$tmp/priority-order'"
NGSPICE_BIN="$tmp/oracle-accelerator" run producer publish w4 --custom "printf '4\n' >> '$tmp/priority-order'"
run producer queue-plan | jq -e '.next=="000000004"' >/dev/null
run producer drain
[[ $(<"$tmp/priority-order") == $'4\n3' ]]
[[ $(jq -er .status "$tmp/producer-state/queue/000000003.json") == published ]]
[[ $(jq -er .status "$tmp/producer-state/queue/000000004.json") == published ]]
early=$(<"$tmp/producer-state/queue/000000004.merged")
late=$(<"$tmp/producer-state/queue/000000003.merged")
[[ "$early" != "$late" ]]
git -C "$repo" fetch -q origin main
git -C "$repo" merge-base --is-ancestor "$early" "$late"
printf 'Cross-campaign real publication, explicit priority and final gate recheck passed.\n'
# Obsolete submissions must become terminal without integrating source or
# satisfying prerequisites. Exercise the real durable queue, not a mock.
jq '. + [
    {id:"5",title:"Obsolete",depends:[],paths:["third.md"],priority:0},
    {id:"6",title:"Needed",depends:[],paths:["fourth.md"]},
    {id:"7",title:"Consumer",depends:["6"],paths:["fourth.md"]}
]' "$tmp/producer-reprioritized.json" > "$tmp/producer-retirement.json"
run producer amend-issues "$tmp/producer-retirement.json"
if run producer retire-issue 6 "obsolete"; then echo "retired required issue" >&2; exit 1; fi
if run producer retire-issue 4 "obsolete"; then echo "retired published issue" >&2; exit 1; fi
prepare producer 5 third.md
if run producer retire-issue 5 "obsolete"; then echo "retired active claim" >&2; exit 1; fi
run producer publish w5 --custom "touch '$tmp/should-not-run'"
old_tip=$(git --git-dir="$tmp/producer.git" rev-parse main)
run producer retire-issue 5 "superseded by independent tests"
run producer issues | jq -e 'any(.[]; .id=="5" and .status=="retired")' >/dev/null
run producer queue-plan | jq -e '.next==null and (.retired|index("producer#5")!=null)' >/dev/null
[[ $(jq -er .status "$tmp/producer-state/queue/000000005.json") == retired ]]
if run producer claim-issue w5 5; then echo "retired issue reclaimed" >&2; exit 1; fi
run producer drain
[[ ! -e "$tmp/should-not-run" ]]
[[ $(git --git-dir="$tmp/producer.git" rev-parse main) == "$old_tip" ]]
printf 'Obsolete queued task retirement passed.\n'
