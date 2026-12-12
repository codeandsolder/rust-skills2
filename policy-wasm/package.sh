#!/usr/bin/env bash
# Linux build/publish step. Raw bytes and exact sorted source inventory are
# independently bound to each package; consumers need only the manifests.
set -euo pipefail
[[ $# == 4 && ( $1 == pack || $1 == verify ) && ( $2 == guest || $2 == host ) && $4 =~ ^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || {
    echo 'usage: package.sh pack|verify guest|host COMPILED NIGHTLY' >&2; exit 2;
}
operation=$1 kind=$2 raw=$(realpath "$3") compiler=$4
cd -- "$(dirname -- "$0")"
hash() { sha256sum --binary < "$1" | cut -d ' ' -f1; }
if [[ $kind == guest ]]; then
    manifest=module.json archive=module.wasm.gz key=wasm_sha256 format=2
    [[ -z $(find src ! -type d ! -type f -print -quit) ]]
    source=$({ printf '%s\0' Cargo.toml Cargo.lock build.sh; find src -type f -print0; } | LC_ALL=C sort -z | xargs -0 sha256sum -- | sha256sum | cut -d ' ' -f1)
    wasmer=$(bash ../scripts/wasmer-runtime.sh)
    "$wasmer" validate "$raw" >&2
else
    manifest=host.json archive=host-linux-x86_64.gz key=host_sha256 format=1
    [[ -z $(find host ! -type d ! -type f -print -quit) ]]
    source=$({ printf '%s\0' Cargo.toml Cargo.lock build-host.sh; find host -type f -print0; } | LC_ALL=C sort -z | xargs -0 sha256sum -- | sha256sum | cut -d ' ' -f1)
fi
digest=$(hash "$raw")
if [[ $operation == pack ]]; then
    gzip -n -9 -c "$raw" > "$archive"
    jq -b -n --arg compiler "$compiler" --arg source "$source" --arg key "$key" --arg digest "$digest" --argjson format "$format" \
        '{format:$format,compiler:$compiler,source_sha256:$source,($key):$digest}' > "$manifest"
else
    expected=$(jq -b -er --arg key "$key" --argjson format "$format" 'select(.format==$format)|.[$key]|select(test("^[0-9a-f]{64}$"))' "$manifest")
    [[ $(jq -b -er .source_sha256 "$manifest") == "$source" ]]
    [[ $(gzip -dc "$archive" | sha256sum --binary | cut -d ' ' -f1) == "$expected" ]]
    if [[ $(jq -b -er .compiler "$manifest") == "$compiler" ]]; then
        [[ $digest == "$expected" ]] || { echo 'Bundled binary differs from same compiler and sources' >&2; exit 1; }
    fi
    printf '%s source and artifact identity verified.\n' "$kind"
fi
