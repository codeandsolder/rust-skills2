#!/usr/bin/env bash
set -euo pipefail
script=$(realpath "$(dirname -- "$0")/strict_python.sh")
scratch=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/python-manifest.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
root="$scratch/checkout"
git init -q "$root"
mkdir -p "$root/ci"
printf 'value = 1\n' > "$root/ci/check.py"
printf 'value = 2\n' > "$root/ci/check space.PY"
printf 'invalid syntax !\n' > "$root/inherited.py"
ln -s inherited.py "$root/link.py"
git -C "$root" add -- .
printf 'untracked\n' > "$root/untracked.py"
manifest="$scratch/manifest.json"
probe() { RUST_SKILLS2_REPOSITORY_ROOT="$root" bash "$script" --probe "$@"; }
reject() { if probe "$@"; then echo 'Unexpectedly accepted Python inventory' >&2; exit 1; fi; }
# The ordinary strict gate continues to reject all non-CI Python.
reject
# Selected inventory excludes inherited source but retains the location policy.
printf '%s\n' '{"format":1,"python":["ci/check.py","ci/check space.PY"]}' > "$manifest"
[[ $(probe --source-manifest "$manifest") == true ]]
# Exercise the real lint/typecheck command line on the selected source set.
RUST_SKILLS2_REPOSITORY_ROOT="$root" bash "$script" --source-manifest "$manifest"
printf '%s\n' '{"format":1,"python":[]}' > "$manifest"
[[ $(probe --source-manifest "$manifest") == false ]]
for invalid in \
    '{"format":2,"python":[]}' \
    '{"format":1}' \
    '{"format":1,"python":["ci/check.py","ci/check.py"]}' \
    '{"format":1,"python":["untracked.py"]}' \
    '{"format":1,"python":["../checkout/inherited.py"]}' \
    '{"format":1,"python":["link.py"]}' \
    '{"format":1,"python":["inherited.py"]}' \
    '{"format":1,"python":["ci/check.py\u0000inherited.py"]}'; do
    printf '%s\n' "$invalid" > "$manifest"
    reject --source-manifest "$manifest"
done
reject --source-manifest "$scratch/missing.json"
