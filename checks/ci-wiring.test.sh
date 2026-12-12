#!/usr/bin/env bash
# Verify actual independent gate dependencies and canonical strict entrypoint.
set -euo pipefail
cd "$(dirname -- "$0")/.."
strict=.github/workflows/strict-rust.yml
own=.github/workflows/ci.yml
provider='codeandsolder/ci-workflows/\.github/workflows/rust-dependency-gate\.yml@[a-f0-9]{40}'
for spec in "$strict strict-rust" "$own checks"; do
    read -r workflow job <<< "$spec"
    dependency=$(awk -v job="$job" '/^  dependency-scan:$/ { active=1; next } $0=="  "job":" {exit} active {print}' "$workflow")
    [[ -n $dependency && $dependency =~ $provider && $dependency != *continue-on-error* ]]
    dependent=$(awk -v job="$job" '$0=="  "job":" { active=1; next } active && /^  [^ ]/ {exit} active {print}' "$workflow")
    [[ -n $dependent && $dependent == *dependency-scan* && $dependent == *"always()"* && $dependent == *"!cancelled()"* ]]
    [[ $dependent == *"needs.dependency-scan.result != 'success'"* && $dependent == *"run: exit 1"* ]]
done
grep -Fq 'if: inputs.dependency-quality' "$strict"
grep -Eq 'working-directories: .*inputs\.working-directory' "$strict"
grep -Eq 'checkout-submodules: .*inputs\.checkout-submodules' "$strict"
[[ $(awk '/^      dependency-quality:$/ {active=1;next} active && /^      [^ ]/ {exit} active && /default: true/ {print}' "$strict") ]]
grep -Fq 'working-directories: '\''["checks","checks/ci-tool","checks/nightly","policy-wasm","skill-pack"]'\''' "$own"
grep -Fq 'needs: [dependency-scan, compiler]' "$own"
grep -Fq 'name: Validate & compile-check' "$own"
grep -Fq 'uses: ./.rust-skills2-gate/.github/actions/rust-strict' "$strict"
grep -Fq 'scripts/strict_clippy.sh' .github/actions/rust-strict/action.yml
# shellcheck disable=SC2016 # Literal entrypoint invocation.
invocation='bash "$SOURCE_POLICY_HOST" licenses "$TOOLCHAIN" "${CARGO_ARGS[@]}"'
[[ $(grep -Fc "$invocation" scripts/strict_clippy.sh) == 1 ]]
before=$(sed '/^run_clippy()/,$d' scripts/strict_clippy.sh)
[[ $before == *"$invocation"* ]]
if grep -Eq 'cargo install cargo-(deny|machete|anoint)|/\.github/actions/rust-dependency-quality@' "$strict" "$own"; then
    echo 'Dependency quality must use the independent pinned provider gate' >&2
    exit 1
fi
echo 'Independent dependency and release license gates verified.'
