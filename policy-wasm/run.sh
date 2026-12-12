#!/usr/bin/env bash
# The guest receives exactly /workspace, never host process/network access.
set -euo pipefail
[[ $# == 3 ]] || { echo 'usage: run.sh MODULE WORKSPACE_ROOT MODE' >&2; exit 2; }
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
module=$(realpath "$1")
case "$module" in
    *.wasm) raw=$module ;;
    */module.json)
        expected=$(jq -b -er 'select(.format==2) | .wasm_sha256 | select(test("^[0-9a-f]{64}$"))' "$module")
        scratch=$(mktemp -d "$(cd -- "${RUNNER_TEMP:-${TMPDIR:-/tmp}}" && pwd -P)/source-policy.XXXXXXXX")
        trap 'rm -rf -- "$scratch"' EXIT
        raw="$scratch/source-policy.wasm"
        gzip -dc -- "$(dirname "$module")/module.wasm.gz" > "$raw"
        if command -v sha256sum >/dev/null; then actual=$(sha256sum --binary < "$raw" | cut -d ' ' -f1)
        else actual=$(shasum -a 256 --binary < "$raw" | cut -d ' ' -f1); fi
        [[ $expected == "$actual" ]] || { echo 'Source policy WASM digest mismatch' >&2; exit 2; }
        ;;
    *) echo 'Expected a compiled .wasm or module.json' >&2; exit 2 ;;
esac
bash "$here/../scripts/run-wasi.sh" "$raw" "$2" /workspace -- "$3"
