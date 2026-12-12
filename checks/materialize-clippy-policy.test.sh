#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
runner="$root/.github/actions/rust-strict/materialize-policy.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/home"
printf 'allow-panic-in-tests = false\n' > "$scratch/first.toml"
cp "$scratch/first.toml" "$scratch/second.toml"
a=$(bash "$runner" "$scratch/first.toml" "$scratch/home")
b=$(bash "$runner" "$scratch/second.toml" "$scratch/home")
[[ $a == "$b" ]]
printf 'allow-panic-in-tests = true\n' > "$scratch/second.toml"
b=$(bash "$runner" "$scratch/second.toml" "$scratch/home")
[[ $a != "$b" ]]
cmp "$a/clippy.toml" "$scratch/first.toml"
cmp "$b/clippy.toml" "$scratch/second.toml"
printf 'unexpected\n' > "$a/.clippy.toml"
if bash "$runner" "$scratch/first.toml" "$scratch/home"; then
    echo 'Unexpected materialization success with an extra policy file' >&2
    exit 1
fi
mkdir "$scratch/concurrent"
pids=()
for i in {1..8}; do
    bash "$runner" "$scratch/first.toml" "$scratch/concurrent" > "$scratch/result-$i" &
    pids+=("$!")
done
for pid in "${pids[@]}"; do wait "$pid"; done
for i in {2..8}; do cmp "$scratch/result-1" "$scratch/result-$i"; done
published=$(cat "$scratch/result-1")
cmp "$published/clippy.toml" "$scratch/first.toml"
shopt -s dotglob nullglob
entries=("$(dirname -- "$published")"/*)
[[ ${#entries[@]} == 1 && ${entries[0]} == "$published" ]]
echo 'Exact content identity and concurrent policy publication passed.'
