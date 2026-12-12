#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
module="$here/module.json"
host=
while (( $# )); do
    case "$1" in
        --module) module=$(realpath "$2"); shift 2 ;;
        --host) host=$(realpath "$2"); shift 2 ;;
        *) break ;;
    esac
done
if [[ -z $host ]]; then
    [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || { echo 'Provide the native host built for this platform with --host' >&2; exit 2; }
    scratch=$(mktemp -d "$(cd -- "${RUNNER_TEMP:-${TMPDIR:-/tmp}}" && pwd -P)/source-host.XXXXXXXX")
    trap 'rm -rf -- "$scratch"' EXIT
    host="$scratch/source-policy-host"
    gzip -dc -- "$here/host-linux-x86_64.gz" > "$host"
    expected=$(jq -b -er 'select(.format==1) | .host_sha256 | select(test("^[0-9a-f]{64}$"))' "$here/host.json")
    [[ $(sha256sum --binary < "$host" | cut -d ' ' -f1) == "$expected" ]] || { echo 'Source policy host digest mismatch' >&2; exit 2; }
    chmod 0755 "$host"
fi
# Resolve the invoking shell rather than searching PATH in the native host:
# Windows also ships a bash.exe that launches WSL, not Git Bash.
shell=$BASH
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) shell=$(cygpath -aw "$shell");; esac
"$host" "$shell" "$here/run.sh" "$module" "$@"
