#!/usr/bin/env bash
# Campaign transport only. The shared provider owns local CI planning,
# contract resolution, execution adapters and evidence verification.
set -euo pipefail
[[ $# == 5 || ( $# == 6 && $6 == --preflight ) ]] || { echo "usage: $0 BASE_SHA TARGET_BRANCH RUST_SKILLS2_REPO CI_WORKFLOWS_REPO NATIVE_CONTEXT [--preflight]" >&2; exit 2; }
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
options=(--native-context "$5")
if [[ "${6:-}" == --preflight ]]; then options+=(--preflight); fi
bash "$scratch/scripts/local-ci.sh" "$base" "$branch" "$skills_repo" "$shared_repo" \
    "${options[@]}" source-quality clone-regression quarantine strict-rust rust-sccache
