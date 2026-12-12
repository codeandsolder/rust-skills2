#!/usr/bin/env bash
set -euo pipefail
[[ $# == 2 ]] || { echo 'usage: boundary.test.sh NATIVE_HOST NIGHTLY' >&2; exit 2; }
host=$(realpath "$1") toolchain=$2
provider=$(cd -- "$(dirname -- "$0")" && pwd -P)
scratch=$(mktemp -d "$(dirname "$host")/source-policy-test.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
repo="$scratch/gitlink"
mkdir -p "$repo/src" "$repo/dependency"
git init -q "$repo"
printf '[package]\nname="gitlink-test"\nversion="0.1.0"\nedition="2024"\n' > "$repo/Cargo.toml"
printf 'pub fn valid() {}\n' > "$repo/src/lib.rs"
printf '#[allow(dead_code)]\nuse core::arch::x86_64::_mm_add_ps;\npub fn foreign() {}\n' > "$repo/dependency/foreign.rs"
git -C "$repo" update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,dependency
check() {
    (cd "$1"; bash "$provider/host.sh" --host "$host" check "$toolchain")
}
[[ $(check "$repo") == *'(1 Rust files, 0 generated lint boundaries, 0 suppression attributes)'* ]]
repo="$scratch/parent"
mkdir -p "$repo/nested/package/src"
git init -q "$repo"
printf '[package]\nname="nested-git-root"\nversion="0.1.0"\nedition="2024"\n' > "$repo/nested/package/Cargo.toml"
printf 'pub fn valid() {}\n' > "$repo/nested/package/src/lib.rs"
[[ $(check "$repo/nested/package") == *'(1 Rust files, 0 generated lint boundaries, 0 suppression attributes)'* ]]
corpus="$provider/tests/golden/source-tokens.json"
jq -b -e '.schema==1 and (.cases|length)==213' "$corpus" >/dev/null
mkdir "$scratch/tokens"
for ((i=0;i<213;i++)); do
    printf -v name '%03d.rs' "$i"
    jq -b -j --argjson i "$i" '.cases[$i].source' "$corpus" > "$scratch/tokens/$name"
done
jq -b -n '[range(213)|tostring|("000"+.)[-3:]|"/workspace/"+.+".rs"]' > "$scratch/paths.json"
jq -b -c --slurpfile paths "$scratch/paths.json" '[.cases|to_entries[]|[$paths[0][.key],.value.attributes]]' "$corpus" > "$scratch/expected.json"
bash "$provider/run.sh" "$provider/module.json" "$scratch/tokens" scan < "$scratch/paths.json" | jq -b -c . > "$scratch/actual.json"
diff -u "$scratch/expected.json" "$scratch/actual.json"
printf 'Gitlink isolation, nested Git root and 213 exact WASI token fixtures passed.\n'
