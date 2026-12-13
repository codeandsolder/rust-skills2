#!/usr/bin/env bash
# Real Cargo metadata and Git publication, without a mocked target catalogue.
set -euo pipefail
SKILLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tool="$SKILLS/scripts/lint_campaign.sh"
tmp=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-campaign-focus.XXXXXX")
cleanup() {
    local rc=$?
    if [[ -n ${worker_pid:-} ]]; then touch "$tmp/release"; wait "$worker_pid" || true; fi
    if ((rc!=0)) && [[ -d "$tmp/state/logs" ]]; then
        find "$tmp/state/logs" -type f -name '*.log' -exec tail -n 30 {} +
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
repo="$tmp/repo"; state="$tmp/state"
git init -q --bare -b main "$tmp/origin.git"
git init -q -b main "$repo"
git -C "$repo" config user.name 'Campaign test'
git -C "$repo" config user.email 'campaign@example.invalid'
git -C "$repo" remote add origin "$tmp/origin.git"
printf '[workspace]\nresolver = "3"\nmembers = ["a", "b"]\n' >"$repo/Cargo.toml"
printf '[toolchain]\nchannel = "%s"\n' "$LINT_CAMPAIGN_NIGHTLY" >"$repo/rust-toolchain.toml"
for package in a b; do
    mkdir -p "$repo/$package/"{src,tests}
    printf '[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2024"\n' "$package" >"$repo/$package/Cargo.toml"
    printf 'pub fn value() -> u32 { 42 }\n' >"$repo/$package/src/lib.rs"
done
printf '#[test] fn selected() { assert_eq!(a::value(), 42); }\n' >"$repo/a/tests/shared.rs"
printf '#[test] fn must_not_run() { panic!("wrong package"); }\n' >"$repo/b/tests/shared.rs"
for name in first second third fourth fifth; do printf 'initial\n' >"$repo/$name.md"; done
(cd "$repo"; cargo +nightly generate-lockfile --offline; git add .; git commit -qm initial; git push -q origin main)
printf '[{"id":"1","title":"First","paths":["first.md"],"depends":[]},{"id":"2","title":"Second","paths":["second.md"],"depends":[]},{"id":"3","title":"Third","paths":["third.md"],"depends":[]},{"id":"4","title":"Fourth","paths":["fourth.md"],"depends":[]},{"id":"5","title":"Fifth","paths":["fifth.md"],"depends":[]}]\n' >"$tmp/issues.json"
cat >"$tmp/shared.sh" <<'GATE'
#!/usr/bin/env bash
set -euo pipefail
here=$(dirname -- "$0")
printf '%s\n' "$(git rev-parse HEAD)" >>"$here/smoke.log"
jq -cn --arg base "$1" --arg head "$(git rev-parse HEAD)" --arg branch "$2" \
    --arg compiler "$RUSTUP_TOOLCHAIN" --arg target "$CARGO_TARGET_DIR" --arg build "$CARGO_BUILD_BUILD_DIR" \
    '{base:$base,head:$head,branch:$branch,compiler:$compiler,rustflags_env:{"CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS":"-C target-cpu=x86-64-v2"},target_dir:$target,build_dir:$build}' >"$3"
GATE
(cd "$repo"; bash "$tool" init-issues "$state" main "$tmp/worktrees" "$tmp/issues.json" \
    "bash '$tmp/shared.sh' \"\$1\" \"\$2\" \"\$3\"")
run() { bash "$tool" "$1" "$state" "${@:2}"; }
claim_edit() {
    run claim-issue "$1" "$2" >/dev/null
    printf 'updated\n' >"$tmp/worktrees/$1/$3.md"
    git -C "$tmp/worktrees/$1" commit -qam worker
}
claim_edit one 1 first
selection='[{"manifest":"Cargo.toml","package":"a","subcommand":"test","targets":[{"kind":"test","name":"shared"}],"args":["--exact","selected"]}]'
missing=$(jq '.[0].targets[0].name="nonexistent"' <<<"$selection")
ambiguous=$(jq 'del(.[0].package)' <<<"$selection")
if run publish one --cargo "$missing"; then echo "missing target accepted" >&2; exit 1; fi
if run publish one --cargo "$ambiguous"; then echo "ambiguous package accepted" >&2; exit 1; fi
for bad in "$(jq '.[0].flags=false' <<<"$selection")" "$(jq '.[0].targets=null' <<<"$selection")" "$(jq '.[0].subcommand="run"' <<<"$selection")"; do
    if run publish one --cargo "$bad"; then echo "invalid typed invocation accepted" >&2; exit 1; fi
done
if run publish one --custom 'if true'; then echo "invalid custom syntax accepted" >&2; exit 1; fi
[[ ! -e "$state/sequence" && -d "$tmp/worktrees/one" ]]
run publish one --cargo "$selection"
run drain
[[ $(jq -er .status "$state/queue/000000001.json") == published ]]
[[ $(wc -l <"$tmp/smoke.log") == 1 ]]
# The test selected from package a must not execute b's failing same-name test.
claim_edit two 2 second
run publish two --cargo "$selection"
(cd "$repo"; git pull -q --ff-only origin main; git rm -q a/tests/shared.rs; git commit -qm 'Remove integration target'; git push -q origin main)
run drain
[[ $(jq -er .status "$state/queue/000000002.json") == failed ]]
[[ $(wc -l <"$tmp/smoke.log") == 1 ]]
[[ $(<"$state/logs/queue-000000002.log") == *'focused target missing'* ]]
# A genuinely custom check still receives the exact successful native receipt.
claim_edit three 3 third
# shellcheck disable=SC2016 # evaluates inside the merged candidate
run publish three --custom '[[ ! -v RUSTFLAGS && "$CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS" == "-C target-cpu=x86-64-v2" ]] && [[ $(<third.md) == updated ]]'
run drain
[[ $(jq -er .status "$state/queue/000000003.json") == published ]]
[[ $(wc -l <"$tmp/smoke.log") == 2 ]]
printf 'Focused Cargo selection integration passed.\n'
# Exercise migration against the real unresolved queue, independent of Cargo's
# incremental artifact-reuse behavior.
claim_edit four 4 fourth
lib='[{"manifest":"Cargo.toml","package":"a","subcommand":"check","targets":[{"kind":"lib"}]}]'
run publish four --cargo "$lib"
pending="$state/queue/000000004.json"
failed="$state/queue/000000002.json"
cp "$failed" "$tmp/failed-before.json"
source=$(jq -er .source "$pending")
jq '.focused="cargo +nightly check -p a --lib"' "$pending" >"$pending.tmp"
mv "$pending.tmp" "$pending"
jq -n --arg state "$state" '{repositories:{fixture:{state:$state}},external_gates:[]}' >"$tmp/registry.json"
run coordinate "$tmp/registry.json"
jq -n --arg nightly "$LINT_CAMPAIGN_NIGHTLY" --arg home "$RUSTUP_HOME" --arg smoke "$(jq -er .smoke "$state/config.json")" \
    '{nightly:$nightly,rustup_home:$home,smoke:{kind:"custom",command:$smoke},focused:{}}' >"$tmp/spec.json"
claim_edit five 5 fifth
# shellcheck disable=SC2016 # arguments supplied to worker subprocess
run worker-run five bash -c 'touch "$1"; while [[ ! -e "$2" ]]; do sleep 0.05; done' worker "$tmp/active" "$tmp/release" &
worker_pid=$!
for ((i=0;i<200;i++)); do [[ -e "$tmp/active" ]] && break; sleep 0.05; done
[[ -e "$tmp/active" ]]
touch "$state/migrating"
if run migrate "$tmp/spec.json"; then echo "migration acquired active worker lease" >&2; exit 1; fi
touch "$tmp/release"; wait "$worker_pid"; worker_pid=
jq '.nightly_version="old fixture compiler"' "$state/config.json" >"$state/config.tmp"
mv "$state/config.tmp" "$state/config.json"
printf '[]\n' >"$state/inventory/old.json"
cp "$state/config.json" "$tmp/old-config.json"
cp "$pending" "$tmp/old-pending.json"
if run migrate "$tmp/spec.json"; then echo "legacy focus accepted without replacement" >&2; exit 1; fi
jq --argjson commands "$missing" '.focused["000000004"]={kind:"cargo",commands:$commands}' "$tmp/spec.json" >"$tmp/bad.json"
if run migrate "$tmp/bad.json"; then echo "missing replacement target accepted" >&2; exit 1; fi
cmp "$state/config.json" "$tmp/old-config.json"
cmp "$pending" "$tmp/old-pending.json"
[[ -f "$state/inventory/old.json" && ! -e "$state/migration-active" ]]
jq --argjson commands "$lib" '.focused["000000004"]={kind:"cargo",commands:$commands}' "$tmp/spec.json" >"$tmp/good.json"
(cd "$repo"; git pull -q --ff-only origin main; printf '[toolchain]\nchannel = "nightly"\n' >rust-toolchain.toml; git commit -qam 'Use a moving compiler alias'; git push -q origin main)
if run migrate "$tmp/good.json" >"$tmp/pin.log" 2>&1; then echo "wrong repository pin accepted" >&2; exit 1; fi
[[ $(<"$tmp/pin.log") == *'target toolchain pin disagrees'* ]]
cmp "$pending" "$tmp/old-pending.json"
(cd "$repo"; git revert --no-edit HEAD >/dev/null; git push -q origin main)
run migrate "$tmp/good.json"
journal=$(find "$state/migrations" -name committed -printf '%h\n')
[[ -f "$journal/inventory/old.json" && ! -e "$state/inventory/old.json" ]]
jq -e --arg source "$source" '.source==$source and .status=="pending" and .focused.kind=="cargo"' "$pending"
diff <(jq -S . "$failed") <(jq -S . "$tmp/failed-before.json")
jq -e --arg nightly "$LINT_CAMPAIGN_NIGHTLY" '.repositories.fixture.nightly==$nightly' "$tmp/registry.json"
# Recover from a partial apply, retaining the already-applied queue records.
cp "$journal/old-config.json" "$state/config.json"
rm "$journal/committed"
printf '%s\n' "${journal##*/}" >"$state/migration-active"
touch "$state/migrating"
run migrate "$tmp/good.json"
[[ -f "$journal/committed" && ! -e "$state/migrating" ]]
cmp "$pending" "$journal/new-queue/000000004.json"
# A different, interrupted migration can be rolled back explicitly.
jq '.smoke.command += "; true" | .focused["000000004"]={kind:"custom",command:"test -f fourth.md"}' "$tmp/good.json" >"$tmp/rollback.json"
touch "$state/migrating"
run migrate "$tmp/rollback.json"
rollback=$(find "$state/migrations" -name committed ! -path "$journal/committed" -printf '%h\n')
rm "$rollback/committed"
printf '%s\n' "${rollback##*/}" >"$state/migration-active"
touch "$state/migrating"
run migrate --rollback
[[ -f "$rollback/rolled-back" && -e "$state/migrating" && ! -e "$state/migration-active" ]]
cmp "$state/config.json" "$rollback/old-config.json"
cmp "$pending" "$rollback/old-queue/000000004.json"
diff <(jq -S . "$failed") <(jq -S . "$tmp/failed-before.json")
printf 'Campaign migration, recovery and rollback integration passed.\n'
# Reapplying an identical specification after rollback creates a new
# transaction, rather than treating a historical journal as authorization.
run migrate "$tmp/rollback.json"
[[ ! -e "$state/migrating" ]]
[[ -f "$rollback/rolled-back" ]]
[[ $(find "$state/migrations" -name committed | wc -l) == 2 ]]
# Newly queued work must be checked when the same spec is used again.
b_selection=$(jq '.[0].package="b"' <<<"$selection")
run publish five --cargo "$b_selection"
(cd "$repo"; git pull -q --ff-only origin main; git rm -q b/tests/shared.rs; git commit -qm 'Remove later queued target'; git push -q origin main)
touch "$state/migrating"
cp "$state/queue/000000005.json" "$tmp/fifth-before.json"
if run migrate "$tmp/rollback.json" >"$tmp/replay.log" 2>&1; then echo "replayed spec skipped new queue preflight" >&2; exit 1; fi
[[ $(<"$tmp/replay.log") == *'focused target missing'* ]]
cmp "$state/queue/000000005.json" "$tmp/fifth-before.json"
[[ -e "$state/migrating" && ! -e "$state/migration-active" ]]
printf 'Repeated migration and exact compiler pin integration passed.\n'
