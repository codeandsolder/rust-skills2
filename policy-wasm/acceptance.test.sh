#!/usr/bin/env bash
# Host integration tests deliberately run on the runner itself: they exercise
# real Cargo/Clippy, the filesystem, and the separately pinned Wasmer runtime.
# Compilation of the native executable still uses mandatory managed sccache.
set -euo pipefail
[[ $# == 2 ]] || { echo 'usage: acceptance.test.sh NIGHTLY TARGET_DIRECTORY' >&2; exit 2; }
toolchain=$1
mkdir -p "$2"
target=$(cd -- "$2" && pwd -P)
provider=$(cd -- "$(dirname -- "$0")" && pwd -P)
root=$(cd "$provider/.." && pwd -P)
cargo "+$toolchain" build --locked --manifest-path "$provider/Cargo.toml" --features host --bin source-policy-host --target-dir "$target"
host="$target/debug/source-policy-host"
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) host+=.exe;; esac
golden="$provider/tests/golden/source-policy.json"
pinned=$(sed -nE 's/^channel = "(nightly-[0-9-]+)"$/\1/p' "$root/rust-toolchain.toml")
jq -b -e --arg pin "$pinned" '.schema==1 and .toolchain==$pin' "$golden" >/dev/null
scratch=$(mktemp -d "$(cd -- "${RUNNER_TEMP:-${TMPDIR:-/tmp}}" && pwd -P)/source-acceptance.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
for fixture in "$root"/checks/fixtures/strict-ci-*; do
    [[ -f "$fixture/Cargo.toml" ]] && printf '%s\n' "${fixture##*/}"
done | LC_ALL=C sort > "$scratch/actual-names"
jq -b -r '.cases|keys[]' "$golden" | LC_ALL=C sort | diff -u - "$scratch/actual-names"
native=$root
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) native=$(cygpath -am "$root");; esac
while IFS= read -r item; do
    name=$(jq -b -er .key <<< "$item")
    status=0
    (cd "$root/checks/fixtures/$name"; bash "$provider/host.sh" --host "$host" check "$toolchain") > "$scratch/stdout" 2> "$scratch/stderr" || status=$?
    counts=$(jq -b -Rs '[capture("\\((?<files>[0-9]+) Rust files, (?<boundaries>[0-9]+) generated lint boundaries, (?<attributes>[0-9]+) suppression attributes\\)")|[.files,.boundaries,.attributes]|map(tonumber)]|first // null' "$scratch/stdout")
    violations=$(jq -b -Rs --arg root "$native" '[split("\n")[]|select(startswith("  - "))|.[4:]|gsub("\\\\";"/")|ltrimstr("//?/")|if startswith($root+"/") then "<repo>"+.[($root|length):] else . end]' "$scratch/stderr")
    if ! jq -b -e --argjson status "$status" --argjson counts "$counts" --argjson violations "$violations" '.value|.status==$status and .counts==$counts and .violations==$violations' <<< "$item" >/dev/null; then
        printf 'Frozen policy disagreement: %s\n%s\n' "$name" "$item" >&2
        cat "$scratch/stdout" "$scratch/stderr" >&2
        printf 'status=%s counts=%s violations=%s\n' "$status" "$counts" "$violations" >&2
        exit 1
    fi
done < <(jq -b -c '.cases|to_entries[]' "$golden")
echo '28 independent frozen source-policy acceptance cases passed.'
bash "$provider/boundary.test.sh" "$host" "$toolchain"
