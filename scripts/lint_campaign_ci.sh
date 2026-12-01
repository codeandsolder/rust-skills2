#!/usr/bin/env bash
# Campaign transport only. The shared provider owns local CI planning,
# contract resolution, execution adapters and evidence verification.
set -euo pipefail
[[ $# == 5 ]] || { echo "usage: $0 BASE_SHA TARGET_BRANCH RUST_SKILLS2_REPO CI_WORKFLOWS_REPO NATIVE_CONTEXT" >&2; exit 2; }
base=$1
branch=$2
skills_repo=$(realpath "$3")
shared_repo=$(realpath "$4")
: "${CARGO_TARGET_DIR:?isolated campaign build directory required}"
provider_revision=$(cat "$(dirname -- "$0")/lint_campaign_ci_provider.txt")
[[ "$provider_revision" =~ ^[0-9a-f]{40}$ ]]
scratch=$(mktemp -d "$(dirname "$CARGO_TARGET_DIR")/campaign-provider.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
if ! git -C "$shared_repo" cat-file -e "$provider_revision^{commit}" 2>/dev/null; then
    git -C "$shared_repo" fetch --no-tags origin "$provider_revision"
fi
git -C "$shared_repo" archive "$provider_revision" | tar -xf - -C "$scratch"
bash "$scratch/scripts/local-ci.sh" "$base" "$branch" "$skills_repo" "$shared_repo" \
    --native-context "$5" source-quality clone-regression quarantine strict-rust rust-sccache
