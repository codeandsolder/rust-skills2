#!/usr/bin/env bash
# Run the reusable workflow implementations on the actual merged candidate.
# Intended for conventional native Rust CI callers. Unknown job contracts fail
# closed rather than silently accepting a smaller local validation surface.
set -euo pipefail
[[ $# == 3 ]] || { echo "usage: $0 BASE_SHA RUST_SKILLS2_REPO CI_WORKFLOWS_REPO" >&2; exit 2; }
base=$1
skills_repo=$2
shared_repo=$3
root=$(git rev-parse --show-toplevel)
cd "$root"
: "${RUSTC_WRAPPER:?managed sccache required}"
: "${CARGO_TARGET_DIR:?isolated campaign build directory required}"
: "${RUSTUP_TOOLCHAIN:?campaign compiler required}"
[[ "$base" =~ ^[0-9a-f]{40}$ ]]
git merge-base --is-ancestor "$base" HEAD
scratch=$(mktemp -d "$(dirname "$CARGO_TARGET_DIR")/ci-parity.XXXXXXXX")
cleanup() {
    local rc=$?
    if [[ -f "$scratch/summary.md" ]]; then cat "$scratch/summary.md"; fi
    if (( rc != 0 )) && [[ -f "$scratch/clones/doppelscan-report.json" ]]; then
        jq '.new' "$scratch/clones/doppelscan-report.json"
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
export GITHUB_WORKSPACE="$root" RUNNER_TEMP="$scratch" GITHUB_STEP_SUMMARY="$scratch/summary.md"
# Parse YAML, including multiline command scalars, without reimplementing its
# syntax. The only Python use is CI configuration parsing, via pinned uv.
uv run --no-project --with pyyaml==6.0.3 python -E - "$root" >"$scratch/plan.json" <<'PY'
import json
from pathlib import Path
import re
import sys
import yaml

root = Path(sys.argv[1])
jobs = []
for name in ("ci.yml", "source-quality.yml", "clone-regression.yml"):
    path = root / ".github/workflows" / name
    if not path.exists():
        continue
    for key, job in yaml.safe_load(path.read_text())["jobs"].items():
        uses = job.get("uses", "")
        options = job.get("with", {})
        condition = job.get("if", "")
        if key == "package-qualification" and "workflow_dispatch" in condition and "tag" in condition:
            continue
        if key in ("quarantine", "cargo-release-age") and not uses:
            steps = [step for step in job["steps"] if "/cargo-release-quarantine@" in step.get("uses", "")]
            assert len(steps) == 1 and str(steps[0]["with"]["hours"]) == "72"
            uses = steps[0]["uses"]
            options = {}
            kind = "quarantine"
        else:
            assert not condition, (name, key, condition)
            kind = uses.split("/")[-1].split(".yml@")[0]
        if kind == "quarantine":
            match = re.fullmatch(r"codeandsolder/ci-workflows/\.github/actions/cargo-release-quarantine@([0-9a-f]{40})", uses)
        else:
            match = re.fullmatch(r"codeandsolder/(rust-skills2|ci-workflows)/\.github/workflows/(?:strict-rust|rust-sccache|source-quality|clone-regression)\.yml@([0-9a-f]{40})", uses)
        assert match, (name, key, uses)
        allowed = {"strict-rust": {"working-directory", "cargo-args", "allow-test-panics"},
                   "rust-sccache": {"command", "rustflags"},
                   "source-quality": set(), "clone-regression": set(), "quarantine": set()}
        assert kind in allowed and not (options.keys() - allowed[kind]), (key, options)
        jobs.append({"kind": kind, "ref": match.group(match.lastindex), "options": options})
for kind in ("strict-rust", "rust-sccache", "source-quality", "clone-regression", "quarantine"):
    assert any(job["kind"] == kind for job in jobs), f"missing required job: {kind}"
print(json.dumps(jobs))
PY

materialize() {
    local mirror=$1 sha=$2 dest=$3
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]]
    if [[ ! -d "$dest" ]]; then
        git -C "$mirror" cat-file -e "$sha^{commit}" 2>/dev/null ||
            git -C "$mirror" fetch --no-tags origin "$sha"
        mkdir "$dest"
        git -C "$mirror" archive "$sha" | tar -xf - -C "$dest"
    fi
}
# All three SPICE callers use the same common immutable policy implementation
# for each gate, but each job resolves its own actual pin.
run_shared() {
    local sha=$1
    shared="$scratch/shared-$sha"
    materialize "$shared_repo" "$sha" "$shared"
}
for kind in source-quality clone-regression quarantine strict-rust rust-sccache; do
    while IFS= read -r entry; do
        ref=$(jq -er .ref <<<"$entry")
        echo "campaign CI: $kind @ $ref"
        case "$kind" in
            strict-rust)
                gate="$scratch/skills-$ref"
                materialize "$skills_repo" "$ref" "$gate"
                # The strict workflow has its own immutable shared-action pin.
                shared_ref=$(sed -nE 's|^[[:space:]]*uses: codeandsolder/ci-workflows/\.github/actions/resolve-rust-toolchain@([0-9a-f]{40}).*$|\1|p' "$gate/.github/workflows/strict-rust.yml")
                for action in workflow-concurrency-policy rust-ci-sccache-policy; do
                    action_ref=$(sed -nE "s|^[[:space:]]*uses: codeandsolder/ci-workflows/\\.github/actions/$action@([0-9a-f]{40}).*$|\\1|p" "$gate/.github/workflows/strict-rust.yml")
                    [[ "$action_ref" == "$shared_ref" ]] || { echo "unsupported mixed strict policy pins: $action" >&2; exit 2; }
                done
                run_shared "$shared_ref"
                actual=$(node "$shared/.github/actions/resolve-rust-toolchain/select.mjs" resolve routine "$RUSTUP_TOOLCHAIN" "$root")
                [[ "$actual" == "$RUSTUP_TOOLCHAIN" ]]
                bash "$gate/scripts/strict_python.sh"
                node "$shared/policy-wasm/run.mjs" "$shared/policy-wasm/module.json" concurrency "$root"
                remote=$(git remote get-url origin)
                repository=${remote%.git}; repository=${repository##*github.com/}; repository=${repository##*github.com:}
                node "$shared/policy-wasm/run.mjs" "$shared/policy-wasm/module.json" sccache "$root" "$ref" "$repository"
                directory=$(jq -r '.options["working-directory"] // "."' <<<"$entry")
                args=$(jq -r '.options["cargo-args"] // "--locked --workspace --all-targets"' <<<"$entry")
                panics=$(jq -r '.options["allow-test-panics"] // false' <<<"$entry")
                # Resolve the dependency gate from the pinned workflow itself.
                # A reusable metadata job has its own compiler pin, while an
                # inline composite uses the strict job's caller compiler.
                dependency_ref=$(sed -nE 's|^[[:space:]]*uses: codeandsolder/ci-workflows/\.github/workflows/rust-dependency-gate\.yml@([0-9a-f]{40}).*$|\1|p' "$gate/.github/workflows/strict-rust.yml")
                inline_ref=$(sed -nE 's|^[[:space:]]*uses: codeandsolder/ci-workflows/\.github/actions/rust-dependency-quality@([0-9a-f]{40}).*$|\1|p' "$gate/.github/workflows/strict-rust.yml")
                (
                    if [[ -n "$dependency_ref" && -z "$inline_ref" ]]; then
                        run_shared "$dependency_ref"
                        metadata_channel=$(node "$shared/.github/actions/resolve-rust-toolchain/select.mjs" resolve routine "" "$shared")
                        rustc "+$metadata_channel" --version
                        export RUSTUP_TOOLCHAIN="$metadata_channel"
                    elif [[ -n "$inline_ref" && -z "$dependency_ref" ]]; then
                        run_shared "$inline_ref"
                    else
                        echo "unsupported or ambiguous pinned dependency gate" >&2
                        exit 2
                    fi
                    dep="$shared/.github/actions/rust-dependency-quality"
                    output="$scratch/anoint-output"
                    : >"$output"
                    GITHUB_OUTPUT="$output" node "$dep/install-anoint.mjs"
                    binary=$(sed -n 's/^binary=//p' "$output")
                    [[ -x "$binary" ]]
                    DEPENDENCY_DIRECTORIES="$(jq -cn --arg d "$directory" '[$d]')" \
                        DEPENDENCY_ANOINT_BINARY="$binary" node "$dep/run.mjs"
                ) || exit
                RUST_SKILLS2_WORKING_DIRECTORY="$directory" RUST_SKILLS2_CARGO_ARGS="$args" \
                    RUST_SKILLS2_ALLOW_TEST_PANICS="$panics" bash "$gate/scripts/strict_clippy.sh" --toolchain "$actual"
                ;;
            source-quality)
                run_shared "$ref"
                manifest="$scratch/languages.json"
                node "$shared/languages/detect.mjs" "$root" "$manifest"
                # These Rust callers currently have no Java or WGSL. A new
                # language must add the corresponding shared module, not skip it.
                jq -e '(.has_java|not) and (.has_wgsl|not)' "$manifest" >/dev/null
                if jq -e .has_shell "$manifest" >/dev/null; then
                    for tool in shellcheck shfmt; do
                        binary=$(bash "$shared/languages/tools/install.sh" "$tool" "$scratch/$tool")
                        node "$shared/languages/run.mjs" "$tool" "$manifest" "$binary"
                    done
                fi
                if jq -e .has_javascript "$manifest" >/dev/null; then
                    binary=$(bash "$shared/languages/tools/install.sh" oxlint "$scratch/oxlint")
                    node "$shared/languages/run.mjs" javascript "$manifest" "$binary"
                fi
                ;;
            clone-regression)
                run_shared "$ref"
                bash "$shared/.github/scripts/run-clone-regression.sh" "$root" "$scratch/clones" "$base" ""
                ;;
            quarantine)
                run_shared "$ref"
                node "$shared/policy-wasm/quarantine.mjs" "$shared/policy-wasm/module.json" "$base" 72 auto
                ;;
            rust-sccache)
                run_shared "$ref"
                actual=$(node "$shared/.github/actions/resolve-rust-toolchain/select.mjs" resolve routine "$RUSTUP_TOOLCHAIN" "$root")
                [[ "$actual" == "$RUSTUP_TOOLCHAIN" ]]
                flags=$(jq -r '.options.rustflags // "auto"' <<<"$entry")
                if [[ "$flags" == auto ]]; then flags="-C target-cpu=x86-64-v2"; fi
                command=$(jq -er .options.command <<<"$entry")
                RUSTFLAGS="$flags" bash -euo pipefail -c "$command"
                ;;
        esac
    done < <(jq -c --arg kind "$kind" '.[]|select(.kind==$kind)' "$scratch/plan.json")
done
