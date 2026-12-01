#!/usr/bin/env bash
# The two visibility lints demand opposite fixes. Verify the actual managed
# compiler, not just manifest selection or the emitted command line.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
toolchain=${1:-$(bash "$root/scripts/toolchain-pin.sh")}
tmp=$(mktemp -d "${RUNNER_TEMP:-/tmp}/visibility-policy.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/workspace/"{explicit,standard}/src
cat >"$tmp/workspace/Cargo.toml" <<'TOML'
[workspace]
members = ["explicit", "standard"]
resolver = "3"

[workspace.lints.rust]
unreachable_pub = "warn"
TOML
for package in explicit standard; do
    printf '[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2024"\n' "$package" >"$tmp/workspace/$package/Cargo.toml"
    cat >"$tmp/workspace/$package/src/lib.rs" <<'RS'
mod implementation {
    pub(crate) const fn value() -> u32 {
        42
    }
}

#[must_use = "the returned value is the result"]
pub const fn value() -> u32 {
    implementation::value()
}
RS
done
printf '\n[lints]\nworkspace = true\n' >>"$tmp/workspace/explicit/Cargo.toml"
printf '\n[lints.rust]\nunused_must_use = "deny"\n' >>"$tmp/workspace/standard/Cargo.toml"
cd "$tmp/workspace"
cargo "+$toolchain" generate-lockfile --offline
export GITHUB_WORKSPACE="$PWD" RUST_SKILLS2_WORKING_DIRECTORY=.
export RUST_SKILLS2_ACTION_DIR="$root/.github/actions/rust-strict"
export RUST_SKILLS2_ALLOW_TEST_PANICS=false
export CARGO_TARGET_DIR="$tmp/target" CARGO_BUILD_BUILD_DIR="$tmp/target"
gate="$root/scripts/strict_clippy.sh"
invocations() {
    local count=0 line
    while IFS= read -r line; do
        if [[ "$line" == "rust-skills2: cargo "*' clippy '* ]]; then count=$((count+1)); fi
    done < "$1"
    printf '%s\n' "$count"
}
run_gate() {
    local selectors=$1
    shift
    RUST_SKILLS2_CARGO_ARGS="--locked --all-targets $selectors" bash "$gate" --toolchain "$toolchain" "$@"
}
run_gate '-p explicit' >"$tmp/explicit.log" 2>&1 || { cat "$tmp/explicit.log"; exit 1; }
[[ $(<"$tmp/explicit.log") == *'-Dunreachable_pub -Aclippy::redundant_pub_crate'* ]]
[[ $(invocations "$tmp/explicit.log") == 1 ]]
# The scope with no explicit Rust constraint retains ordinary Clippy rules.
if run_gate '-p standard' >"$tmp/standard.log" 2>&1; then
    echo 'standard scope unexpectedly accepted redundant visibility' >&2
    exit 1
fi
[[ $(<"$tmp/standard.log") == *'redundant-pub-crate'* ]]
[[ $(<"$tmp/standard.log") != *'-Aclippy::redundant_pub_crate'* ]]
# One mixed workspace invocation selects the stricter explicit constraint
# for all selected packages; split preflight must preserve that decision.
run_gate '--workspace' --phase preflight --plan "$tmp/plan"
run_gate '--workspace' --phase compile --plan "$tmp/plan" >"$tmp/mixed.log" 2>&1 || { cat "$tmp/mixed.log"; exit 1; }
[[ $(<"$tmp/mixed.log") == *'-Dunreachable_pub -Aclippy::redundant_pub_crate'* ]]
[[ $(invocations "$tmp/mixed.log") == 1 ]]
# Reject the opposite actual defect, not merely a different spelling.
sed -i 's/pub(crate) const fn/pub const fn/' explicit/src/lib.rs
if run_gate '-p explicit' >"$tmp/unreachable.log" 2>&1; then
    echo 'unreachable public declaration unexpectedly accepted' >&2
    exit 1
fi
[[ $(<"$tmp/unreachable.log") == *'unreachable-pub'* || $(<"$tmp/unreachable.log") == *'unreachable_pub'* ]]
echo 'Single-pass visibility policy: explicit, standard, mixed, split plan, and unreachable rejection passed.'

