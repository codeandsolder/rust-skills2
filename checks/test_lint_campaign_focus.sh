#!/usr/bin/env bash
# Real Cargo metadata and Git publication, without a mocked target catalogue.
set -euo pipefail
SKILLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tool="$SKILLS/scripts/lint_campaign.sh"
tmp=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-campaign-focus.XXXXXX")
cleanup() {
    local rc=$?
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
for name in first second third; do printf 'initial\n' >"$repo/$name.md"; done
(cd "$repo"; cargo +nightly generate-lockfile --offline; git add .; git commit -qm initial; git push -q origin main)
printf '[{"id":"1","title":"First","paths":["first.md"],"depends":[]},{"id":"2","title":"Second","paths":["second.md"],"depends":[]},{"id":"3","title":"Third","paths":["third.md"],"depends":[]}]\n' >"$tmp/issues.json"
cat >"$tmp/shared.sh" <<'GATE'
#!/usr/bin/env bash
set -euo pipefail
here=$(dirname -- "$0")
printf '%s\n' "$(git rev-parse HEAD)" >>"$here/smoke.log"
jq -cn --arg base "$1" --arg head "$(git rev-parse HEAD)" --arg branch "$2" \
    --arg compiler "$RUSTUP_TOOLCHAIN" --arg target "$CARGO_TARGET_DIR" --arg build "$CARGO_BUILD_BUILD_DIR" \
    '{base:$base,head:$head,branch:$branch,compiler:$compiler,rustflags:"-C target-cpu=x86-64-v2",target_dir:$target,build_dir:$build}' >"$3"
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
grep -q 'focused target missing' "$state/logs/queue-000000002.log"
# A genuinely custom check still receives the exact successful native receipt.
claim_edit three 3 third
# shellcheck disable=SC2016 # evaluates inside the merged candidate
run publish three --custom '[[ "$RUSTFLAGS" == "-C target-cpu=x86-64-v2" ]] && [[ $(<third.md) == updated ]]'
run drain
[[ $(jq -er .status "$state/queue/000000003.json") == published ]]
[[ $(wc -l <"$tmp/smoke.log") == 2 ]]
printf 'Focused Cargo selection integration passed.\n'
