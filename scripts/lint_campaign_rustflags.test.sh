#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lint_campaign_rustflags.sh
source "$here/lint_campaign_rustflags.sh"
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
export RUSTFLAGS='-C target-cpu=native'
export CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUSTFLAGS='-C target-feature=+simd128'
printf '%s\n' '{"rustflags_env":{"CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS":"-C target-cpu=x86-64-v2"}}' >"$tmp"
apply_native_rustflags_receipt "$tmp"
[[ ! -v RUSTFLAGS && ! -v CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUSTFLAGS ]]
[[ $CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS == '-C target-cpu=x86-64-v2' ]]
printf '%s\n' '{"rustflags_env":{"RUSTFLAGS":""}}' >"$tmp"
apply_native_rustflags_receipt "$tmp"
[[ -v RUSTFLAGS && -z $RUSTFLAGS && ! -v CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS ]]
printf '%s\n' '{"rustflags_env":{"CARGO_ENCODED_RUSTFLAGS":"-C\u001ftarget-cpu=x86-64-v2"}}' >"$tmp"
apply_native_rustflags_receipt "$tmp"
[[ ! -v RUSTFLAGS && $CARGO_ENCODED_RUSTFLAGS == $'-C\x1ftarget-cpu=x86-64-v2' ]]
for bad in '{"rustflags_env":{"PATH":"x"}}' '{"rustflags_env":{"RUSTFLAGS":3}}' '{"rustflags_env":{"RUSTFLAGS":"a\u0000b"}}' '{"rustflags":"legacy"}'; do
    printf '%s\n' "$bad" >"$tmp"
    if apply_native_rustflags_receipt "$tmp"; then echo 'invalid receipt accepted' >&2; exit 1; fi
    [[ $CARGO_ENCODED_RUSTFLAGS == $'-C\x1ftarget-cpu=x86-64-v2' ]]
done
printf 'Exact native Rust flag receipt replay: PASS\n'
