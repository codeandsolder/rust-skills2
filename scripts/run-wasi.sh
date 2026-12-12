#!/usr/bin/env bash
# Explicit native mount -> guest capability pairs, then guest arguments.
set -euo pipefail
[[ $# -ge 2 ]] || exit 2
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
module=$(realpath "$1"); shift
wasmer=$(bash "$here/wasmer-runtime.sh")
volumes=()
windows=false
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) windows=true; module=$(cygpath -aw "$module") ;;
esac
while [[ ${1:-} != -- ]]; do
    [[ $# -ge 3 && $2 == /* ]] || { echo 'Expected host/guest mount pair and --' >&2; exit 2; }
    native=$(cd -- "$1" && pwd -P)
    if $windows; then native=$(cygpath -aw "$native"); fi
    volumes+=(--volume "$native:$2")
    shift 2
done
shift
if $windows; then
    MSYS2_ARG_CONV_EXCL='*' "$wasmer" run --offline "${volumes[@]}" "$module" -- "$@"
else
    "$wasmer" run --offline --singlepass "${volumes[@]}" "$module" -- "$@"
fi
