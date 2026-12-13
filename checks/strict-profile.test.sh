#!/usr/bin/env bash
# The selected profile must reach the compiler, not change policy selectors,
# and remain bound to the exact plan between preflight and compilation.
set -euo pipefail
gate=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
toolchain=$(bash "$gate/scripts/toolchain-pin.sh" "${1:-}")
tmp=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/strict-profile.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/src" "$tmp/target"
cat > "$tmp/Cargo.toml" <<'TOML'
[package]
name = "strict-profile-fixture"
version = "0.1.0"
edition = "2024"
publish = false

[workspace]

[profile.ci]
inherits = "dev"
debug-assertions = false
TOML
cat > "$tmp/src/lib.rs" <<'RS'
#[cfg(debug_assertions)]
compile_error!("custom CI profile required");
RS
cd "$tmp"
cargo "+$toolchain" generate-lockfile --offline
export GITHUB_WORKSPACE="$tmp" CARGO_TARGET_DIR="$tmp/target"
export RUST_SKILLS2_ACTION_DIR="$gate/.github/actions/rust-strict"
export RUST_SKILLS2_WORKING_DIRECTORY=.
run() {
    local selectors=$1
    shift
    RUST_SKILLS2_CARGO_ARGS="$selectors" bash "$gate/scripts/strict_clippy.sh" --toolchain "$toolchain" "$@"
}
reject() {
    if run "$@"; then
        printf 'Unexpected profile selection success: %s\n' "$*" >&2
        exit 1
    fi
}
for selectors in '--locked --profile' '--locked --profile=../escape' '--locked --profile --help' '--locked --profile ci --profile=dev'; do
    reject "$selectors" --phase preflight --plan "$tmp/invalid"
    [[ ! -e "$tmp/invalid" ]]
done
run '--locked --lib --profile ci' --phase preflight --plan "$tmp/plan"
reject '--locked --lib --profile dev' --phase compile --plan "$tmp/plan"
# Alternate valid syntax selects the same semantic plan.
run '--locked --lib --profile=ci' --phase compile --plan "$tmp/plan"
# Ensure the fixture actually distinguishes the ordinary development profile.
run '--locked --lib' --phase preflight --plan "$tmp/dev-plan"
reject '--locked --lib' --phase compile --plan "$tmp/dev-plan"
echo 'Strict profile: validated selection, matching split-phase plan, and actual compiler behavior passed.'
