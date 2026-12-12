#!/usr/bin/env bash
# Campaign transport only. The shared provider owns local CI planning,
# contract resolution, execution adapters and evidence verification.
set -euo pipefail
[[ $# == 5 || ( $# == 6 && $6 == --preflight ) ]] || { echo "usage: $0 BASE_SHA TARGET_BRANCH RUST_SKILLS2_REPO CI_WORKFLOWS_REPO NATIVE_CONTEXT" >&2; exit 2; }
base=$1
branch=$2
skills_repo=$(realpath "$3")
shared_repo=$(realpath "$4")
: "${CARGO_TARGET_DIR:?isolated campaign build directory required}"
# The campaign runs the same exact provider as the protected strict workflow.
# Do not create a second independently managed version pin.
workflow="$skills_repo/.github/workflows/strict-rust.yml"
mapfile -t provider_revisions < <(sed -nE 's#^[[:space:]]*uses:[[:space:]]*codeandsolder/ci-workflows/[^@]+@([a-f0-9]{40})[[:space:]]+\# ci-release[[:space:]]*$#\1#p' "$workflow" | sort -u)
[[ ${#provider_revisions[@]} == 1 ]] || { echo 'Strict workflow provider pins disagree or are absent' >&2; exit 1; }
provider_revision=${provider_revisions[0]}
[[ "$provider_revision" =~ ^[0-9a-f]{40}$ ]]
scratch=$(mktemp -d "$(dirname "$CARGO_TARGET_DIR")/campaign-provider.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
if ! git -C "$shared_repo" cat-file -e "$provider_revision^{commit}" 2>/dev/null; then
    git -C "$shared_repo" fetch --no-tags origin "$provider_revision"
fi
git -C "$shared_repo" archive "$provider_revision" | tar -xf - -C "$scratch"
if [[ "${6:-}" == --preflight ]]; then
    # Resolve the canonical provider plan against the exact committed target.
    # This is metadata-only: no compiler build or shared gate is repeated.
    head=$(git rev-parse HEAD)
    plan=$(bash "$scratch/policy-wasm/host.sh" --module "$scratch/policy-wasm/module.json" ci-plan plan "$base" "$head" "$branch")
    jq -e --arg base "$base" --arg head "$head" --arg branch "$branch" --arg nightly "$RUSTUP_TOOLCHAIN" '
        .base==$base and .head==$head and .branch==$branch and .toolchain==$nightly and
        ([.jobs[].kind] as $k | all(["source-quality","clone-regression","quarantine","strict-rust","rust-sccache"][]; . as $kind | $k|index($kind)!=null))
    ' <<<"$plan" >/dev/null || { echo "Shared provider plan or toolchain does not match campaign contract" >&2; exit 1; }
    [[ -f "$scratch/scripts/local-ci.sh" && "$5" == /* && ! -e "$5" && ! -L "$5" && -d $(dirname "$5") ]]
    bash -n "$scratch/scripts/local-ci.sh"
    exit
fi
bash "$scratch/scripts/local-ci.sh" "$base" "$branch" "$skills_repo" "$shared_repo" \
    --native-context "$5" source-quality clone-regression quarantine strict-rust rust-sccache
