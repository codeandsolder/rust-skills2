#!/usr/bin/env bash
# Real Git publication and one actual Cargo gate per successful candidate.
set -euo pipefail
SKILLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tool="$SKILLS/scripts/lint_campaign.sh"
tmp=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-campaign-batches.XXXXXX")
cleanup() {
    local rc=$?
    if ((rc!=0)) && [[ -d "$tmp/state" ]]; then
        find "$tmp/state" -type f \( -name 'validation.log' -o -name '*.gate.log' -o -name 'queue-*.log' \) -print |
            while IFS= read -r log; do printf '\n== %s ==\n' "$log"; tail -40 "$log"; done
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
repo="$tmp/repo"; state="$tmp/state"
git init --quiet --bare -b main "$tmp/origin.git"
git init --quiet -b main "$repo"
git -C "$repo" config user.name 'Campaign test'
git -C "$repo" config user.email 'campaign@example.invalid'
git -C "$repo" remote add origin "$tmp/origin.git"
mkdir "$repo/src"
cat >"$repo/Cargo.toml" <<'TOML'
[package]
name = "batch-fixture"
version = "0.1.0"
edition = "2024"
TOML
printf 'pub fn value() -> u32 { 42 }\n#[test] fn value_matches() { assert_eq!(value(), 42); }\n' >"$repo/src/lib.rs"
for name in first second good bad focus last oracle-one oracle-two recovery-one recovery-two; do
    printf 'initial\n' >"$repo/$name.md"
done
printf 'top\nmiddle one\nmiddle two\nmiddle three\nmiddle four\nbottom\n' >"$repo/overlap.md"
printf 'initial\n' >"$repo/conflict.md"
(cd "$repo"; cargo +nightly generate-lockfile --offline; git add .; git commit -qm initial; git push -q origin main)
# Overlapping declarations are deliberately allowed. The actual Git merge
# and per-member scope audit decide compatibility.
jq -n '[
    {id:"1",paths:["first.md"]}, {id:"2",paths:["second.md"]},
    {id:"3",paths:["overlap.md"]}, {id:"4",paths:["overlap.md"]},
    {id:"5",paths:["good.md"]}, {id:"6",paths:["bad.md"]},
    {id:"7",paths:["focus.md"]}, {id:"8",paths:["last.md"]},
    {id:"9",paths:["oracle-one.md"]}, {id:"10",paths:["oracle-two.md"]},
    {id:"11",paths:["conflict.md"]}, {id:"12",paths:["conflict.md"]},
    {id:"13",paths:["recovery-one.md"]}, {id:"14",paths:["recovery-two.md"]}
] | map(.+{title:("Issue "+.id),depends:[]})' >"$tmp/issues.json"
cat >"$tmp/shared.sh" <<'GATE'
#!/usr/bin/env bash
set -euo pipefail
here=$(dirname -- "$0")
head=$(git rev-parse HEAD)
git merge-base --is-ancestor "$1" "$head"
[[ "$2" == main ]]
printf '%s\t%s\t%s\n' "$1" "$head" "${NGSPICE_BIN:-}" >>"$here/shared.log"
[[ ! -e "$here/block-shared" && $(<bad.md) != bad ]]
cargo +nightly test --locked --lib
jq -cn --arg base "$1" --arg head "$head" --arg branch "$2" \
    --arg compiler "$RUSTUP_TOOLCHAIN" --arg target "$CARGO_TARGET_DIR" --arg build "$CARGO_BUILD_BUILD_DIR" '
    {base:$base,head:$head,branch:$branch,compiler:$compiler,
     rustflags:"-C target-cpu=x86-64-v2",target_dir:$target,build_dir:$build}
' >"$3"
GATE
(cd "$repo"; bash "$tool" init-issues "$state" main "$tmp/worktrees" "$tmp/issues.json" \
    "bash '$tmp/shared.sh' \"\$1\" \"\$2\" \"\$3\"")
run() { bash "$tool" "$1" "$state" "${@:2}"; }
claim_edit() {
    local issue=$1 file=$2 text=$3
    run claim-issue "w$issue" "$issue" >/dev/null
    printf '%s\n' "$text" >"$tmp/worktrees/w$issue/$file"
    git -C "$tmp/worktrees/w$issue" commit -qam worker
}
submit() {
    local issue=$1 command=$2
    run publish "w$issue" "$command"
}
status() { jq -er .status "$state/queue/$(printf '%09d' "$1").json"; }
accepted() { cat "$state/queue/$(printf '%09d' "$1").merged"; }
gate_count() { wc -l <"$tmp/shared.log"; }
claim_edit 1 first.md first
claim_edit 2 second.md second
claim_edit 3 overlap.md $'changed top\nmiddle one\nmiddle two\nmiddle three\nmiddle four\nbottom'
claim_edit 4 overlap.md $'top\nmiddle one\nmiddle two\nmiddle three\nmiddle four\nchanged bottom'
for issue in 1 2 3 4; do
    submit "$issue" "test \"\$RUSTFLAGS\" = '-C target-cpu=x86-64-v2' && test \"\$(<first.md)\" = first && test \"\$(<second.md)\" = second && printf '%s\n' '$issue' >>'$tmp/focused.log'"
done
run drain
[[ $(gate_count) == 1 ]]
[[ $(<"$tmp/focused.log") == $'1\n2\n3\n4' ]]
tip=$(git --git-dir="$tmp/origin.git" rev-parse main)
for issue in 1 2 3 4; do
    [[ $(status "$issue") == published && $(accepted "$issue") == "$tip" ]]
done
[[ $(git --git-dir="$tmp/origin.git" show main:overlap.md) == $'changed top\nmiddle one\nmiddle two\nmiddle three\nmiddle four\nchanged bottom' ]]
[[ ! -d "$state/build/validator" ]]
# Simulate a crash after the push and some receipts, before journal
# finalization. Replay must not execute another gate or change the receipt.
journal=$(find "$state/batches" -mindepth 1 -maxdepth 1 -type d)
test -f "$journal/qualified.json"
test -f "$journal/accepted.json"
rm "$journal/finalized" "$state/queue/000000003.merged"
for job in 000000003 000000004; do
    jq '.status="running"|.detail="interrupted"' "$state/queue/$job.json" >"$state/queue/$job.tmp"
    mv "$state/queue/$job.tmp" "$state/queue/$job.json"
done
run drain
[[ -f "$journal/finalized" && $(gate_count) == 1 ]]
for issue in 3 4; do [[ $(status "$issue") == published && $(accepted "$issue") == "$tip" ]]; done

# Combined gate and focused failures isolate only the failed group. The
# good members must publish despite failures of their batch neighbours.
claim_edit 5 good.md good
claim_edit 6 bad.md bad
claim_edit 7 focus.md focused
claim_edit 8 last.md last
submit 5 'test "$(<good.md)" = good'
submit 6 'true'
submit 7 'false'
submit 8 'test "$(<last.md)" = last'
run drain
[[ $(status 5) == published && $(status 6) == failed && $(status 7) == failed && $(status 8) == published ]]
[[ $(git --git-dir="$tmp/origin.git" show main:bad.md) == initial ]]
[[ $(git --git-dir="$tmp/origin.git" show main:focus.md) == initial ]]
[[ $(git --git-dir="$tmp/origin.git" show main:good.md) == good ]]
[[ $(git --git-dir="$tmp/origin.git" show main:last.md) == last ]]
[[ $(gate_count) == 8 ]]
for job in 000000006 000000007; do
    branch=$(jq -er .queue_branch "$state/queue/$job.json")
    [[ -n $(git -C "$repo" ls-remote --heads origin "refs/heads/$branch") ]]
done
# Different reference configurations cannot share a smoke transaction.
claim_edit 9 oracle-one.md first-oracle
claim_edit 10 oracle-two.md second-oracle
NGSPICE_BIN="$tmp/one" submit 9 "test \"\$NGSPICE_BIN\" = '$tmp/one'"
NGSPICE_BIN="$tmp/two" submit 10 "test \"\$NGSPICE_BIN\" = '$tmp/two'"
run drain
[[ $(status 9) == published && $(status 10) == published && $(gate_count) == 10 ]]
[[ $(accepted 9) != "$(accepted 10)" ]]
[[ $(tail -2 "$tmp/shared.log" | cut -f3) == "$tmp/one"$'\n'"$tmp/two" ]]
# A conflicting merge fails before shared CI. Bisection publishes the
# first member, then retains the second member's real conflict evidence.
claim_edit 11 conflict.md one
claim_edit 12 conflict.md two
submit 11 'true'
submit 12 'true'
run drain
[[ $(status 11) == published && $(status 12) == failed && $(gate_count) == 11 ]]
jq -e '.paths==["conflict.md"]' "$state/logs/queue-000000012.conflict.json"
[[ $(git --git-dir="$tmp/origin.git" show main:conflict.md) == one ]]

# An exact qualified but unpushed combined candidate cannot release any
# member after an interruption. Build a real local merge tree and simulate
# the journal immediately before push, then fail both actual retry gates.
claim_edit 13 recovery-one.md one
claim_edit 14 recovery-two.md two
submit 13 'true'
submit 14 'true'
tip=$(git --git-dir="$tmp/origin.git" rev-parse main)
journal=$(mktemp -d "$state/batches/batch.XXXXXXXX")
git -C "$repo" fetch -q origin main
git -C "$repo" worktree add -q --detach "$tmp/unpushed" "$tip"
for job in 000000013 000000014; do
    record="$state/queue/$job.json"
    git -C "$tmp/unpushed" merge --no-edit "$(jq -er .source "$record")"
    jq '.status="running"|.detail="interrupted before push"' "$record" >"$record.tmp"
    mv "$record.tmp" "$record"
done
candidate=$(git -C "$tmp/unpushed" rev-parse HEAD)
jq -s --arg baseline "$tip" --arg candidate "$candidate" --arg policy "$(git -C "$SKILLS" rev-parse HEAD)" '
    {baseline:$baseline,candidate:$candidate,target:"main",policy:$policy,
     members:map({job,issue,source,queue_branch,focused,oracle,files})}
' "$state/queue/000000013.json" "$state/queue/000000014.json" >"$journal/qualified.json"
git -C "$repo" worktree remove "$tmp/unpushed"
touch "$tmp/block-shared"
run drain
[[ -e "$journal/not-published" && ! -e "$journal/finalized" && ! -e "$journal/accepted.json" ]]
[[ $(status 13) == failed && $(status 14) == failed && $(gate_count) == 13 ]]
[[ $(git --git-dir="$tmp/origin.git" rev-parse main) == "$tip" ]]
[[ ! -d "$state/build/validator" ]]
# An invalid member scope cannot be rescued by successful neighbours.
rm "$tmp/block-shared"
git -C "$repo" fetch -q origin main
git -C "$repo" reset -q --hard origin/main
for name in scoped neighbour gated independent prerequisite moved-one moved-two; do
    printf 'initial\n' >"$repo/$name.md"
done
git -C "$repo" add .
git -C "$repo" commit -qm 'additional fixture paths'
git -C "$repo" push -q origin main
jq '. + ([
  {id:"15",paths:["scoped.md"]},{id:"16",paths:["neighbour.md"]},
  {id:"17",paths:["gated.md"]},{id:"18",paths:["independent.md"]},
  {id:"19",paths:["prerequisite.md"]},{id:"20",paths:["moved-one.md"]},
  {id:"21",paths:["moved-two.md"]}
] | map(.+{title:("Issue "+.id),depends:[]}))' "$tmp/issues.json" >"$tmp/extended.json"
run amend-issues "$tmp/extended.json"
claim_edit 15 scoped.md outside
claim_edit 16 neighbour.md good
submit 15 'true'
submit 16 'true'
record="$state/queue/000000015.json"
jq '.files=["first.md"]' "$record" >"$record.tmp"
mv "$record.tmp" "$record"
run drain
[[ $(status 15) == failed && $(status 16) == published && $(gate_count) == 14 ]]
[[ $(git --git-dir="$tmp/origin.git" show main:scoped.md) == initial ]]

# A registry change during a combined focused gate prevents the whole
# candidate publishing. The still-eligible neighbour may then run alone.
registry="$tmp/coordinator.json"
jq -n --arg state "$state" '{repositories:{batch:{state:$state}},external_gates:[]}' >"$registry"
run coordinate "$registry"
cat >"$tmp/add-gate.sh" <<'GATE'
#!/usr/bin/env bash
set -euo pipefail
registry=$1
exec 9>"$(dirname "$registry")/registry.lock"
flock -x 9
jq '.external_gates=[{issue:"batch#17",requires:["batch#19"]}]' "$registry" >"$registry.tmp"
mv "$registry.tmp" "$registry"
GATE
claim_edit 17 gated.md gated
claim_edit 18 independent.md independent
submit 17 "bash '$tmp/add-gate.sh' '$registry'"
submit 18 'true'
run drain
[[ $(status 17) == pending && $(status 18) == published && $(gate_count) == 16 ]]
[[ $(git --git-dir="$tmp/origin.git" show main:gated.md) == initial ]]
run queue-plan | jq -e 'any(.jobs[]; .reference=="batch#17" and .waiting_for==["batch#19"])' >/dev/null
claim_edit 19 prerequisite.md prerequisite
submit 19 'true'
run drain
[[ $(status 17) == published && $(status 19) == published && $(gate_count) == 18 ]]

# A moved target during successful shared/focused checks is not a source
# failure. Revalidate the combined tree on the new baseline.
git clone -q "$tmp/origin.git" "$tmp/external"
git -C "$tmp/external" config user.name 'External writer'
git -C "$tmp/external" config user.email 'external@example.invalid'
cat >"$tmp/advance.sh" <<'ADVANCE'
#!/usr/bin/env bash
set -euo pipefail
root=$1
if [[ ! -e "$root/advanced" ]]; then
    printf 'external advance\n' >"$root/external/external.md"
    git -C "$root/external" add external.md
    git -C "$root/external" commit -qm external
    git -C "$root/external" push -q origin main
    touch "$root/advanced"
fi
ADVANCE
claim_edit 20 moved-one.md one
claim_edit 21 moved-two.md two
submit 20 "bash '$tmp/advance.sh' '$tmp'"
submit 21 'true'
run drain
[[ $(status 20) == published && $(status 21) == published && $(gate_count) == 20 ]]
[[ $(accepted 20) == "$(accepted 21)" ]]
[[ $(git --git-dir="$tmp/origin.git" show main:external.md) == 'external advance' ]]
[[ ! -d "$state/build/validator" ]]
printf 'Batched campaign validation, failure isolation and journal recovery passed.\n'
