#!/usr/bin/env bash
set -euo pipefail
[[ $# == 1 ]] || exit 2
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
module=$(realpath "$1")
scratch=$(mktemp -d "$(cd -- "${RUNNER_TEMP:-${TMPDIR:-/tmp}}" && pwd -P)/skill-pack-test.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
root="$scratch/checkout"
output="$scratch/output"
mkdir -p "$root/rules/nested"
printf '%s\n' '---' 'name: test-skill' '---' 'Body' > "$root/SKILL.md"
printf 'test license\n' > "$root/LICENSE"
for ((i=0;i<1000;i++)); do printf 'compress me\n'; done > "$root/rules/ordinary.md"
printf 'UTF-8 fixture\n' > "$root/rules/nested/🦀.md"
printf 'must not be included\n' > "$root/ignored.txt"
pack() { bash "$here/run.sh" "$module" "$root" "$1"; }
reject() { if pack "$1"; then echo 'invalid input was accepted' >&2; exit 1; fi; }
reject "$root/rules/new-output"
[[ ! -e "$root/rules/new-output" ]]
# Exercise the exact native path spelling handed to Git Bash by hosted runners.
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        reject "$(cygpath -aw "$root/rules/new-output")"
        [[ ! -e "$root/rules/new-output" ]]
        native_output="$scratch/native path"
        pack "$(cygpath -aw "$native_output")"
        [[ -f "$native_output/test-skill.zip" ]]
        ;;
esac
pack "$output"
[[ $(wc -c < "$output/test-skill.zip") -lt 1024 ]]
cmp "$output/test-skill.zip" "$output/test-skill.skill"
cp -R "$output" "$scratch/expected"
pack "$output"
diff -r "$scratch/expected" "$output"
# Inspect the actual archive using the host's independent archive reader.
# Apple's Info-ZIP build cannot faithfully display arbitrary UTF-8 names.
# The system libarchive tar supports ZIP and preserves those names.
if [[ $(uname -s) == Darwin ]]; then
    LC_ALL=en_US.UTF-8 tar -tf "$output/test-skill.zip" | LC_ALL=C sort > "$scratch/entries"
    LC_ALL=en_US.UTF-8 tar -xOf "$output/test-skill.zip" test-skill/rules/ordinary.md | cmp - "$root/rules/ordinary.md"
else
    unzip -Z1 "$output/test-skill.zip" | LC_ALL=C sort > "$scratch/entries"
    unzip -p "$output/test-skill.zip" test-skill/rules/ordinary.md | cmp - "$root/rules/ordinary.md"
fi
printf '%s\n' test-skill/LICENSE test-skill/SKILL.md test-skill/rules/nested/🦀.md test-skill/rules/ordinary.md | LC_ALL=C sort | diff - "$scratch/entries"
printf 'invalid header\n' > "$root/SKILL.md"
reject "$output"
diff -r "$scratch/expected" "$output"
printf '%s\n' '---' 'name: test-skill' '---' 'Body' > "$root/SKILL.md"
if ln -s "$root/LICENSE" "$root/rules/link.md" 2>/dev/null && [[ -L "$root/rules/link.md" ]]; then
    reject "$output"
    rm "$root/rules/link.md"
    printf 'existing\n' > "$scratch/target"
    mkdir "$scratch/alias"
    ln -s "$scratch/target" "$scratch/alias/test-skill.zip"
    reject "$scratch/alias"
    [[ $(cat "$scratch/target") == existing ]]
else
    rm -f "$root/rules/link.md"
fi
rm -r "$root/rules"
mkdir "$root/rules"
reject "$scratch/empty"
[[ ! -e "$scratch/empty" ]]
echo 'Skill pack: exact contents, compression, determinism and failed publication passed.'
