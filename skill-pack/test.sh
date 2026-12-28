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
mkdir -p "$root/references"
printf "summary\n" > "$root/references/own.md"
printf '%s\n' '---' 'name: test-skill' '---' 'Body' > "$root/SKILL.md"
printf 'test license\n' > "$root/LICENSE"
for ((i=0;i<1000;i++)); do printf 'compress me\n'; done > "$root/rules/ordinary.md"
printf 'UTF-8 fixture\n' > "$root/rules/nested/🦀.md"
printf 'must not be included\n' > "$root/ignored.txt"
pack() { bash "$here/run.sh" "$module" "$root" "$1"; }
reject() { if pack "$1"; then echo 'invalid input was accepted' >&2; exit 1; fi; }
reject "$root/rules/new-output"
reject "$root/references/new-output"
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
# Independently extract the actual ZIP and compare the complete input tree.
# Native ZIP readers can encode their textual listings differently; compare
# filesystem names and bytes instead of locale-dependent display strings.
mkdir -p "$scratch/extracted" "$scratch/expected-contents/test-skill"
cp -- "$root/SKILL.md" "$root/LICENSE" "$scratch/expected-contents/test-skill/"
cp -R -- "$root/rules" "$scratch/expected-contents/test-skill/rules"
cp -R -- "$root/references" "$scratch/expected-contents/test-skill/references"
case "$(uname -s)" in
    Darwin)
        LC_ALL=en_US.UTF-8 tar -xf "$output/test-skill.zip" -C "$scratch/extracted"
        ;;
    MINGW*|MSYS*|CYGWIN*)
        # Windows libarchive's filename conversion can reject UTF-8 ZIP entries
        # outside its active code page. Use the independent .NET ZIP reader,
        # passing native Unicode paths without MSYS rewriting.
        # shellcheck disable=SC2016 # PowerShell, not Bash, owns $args.
        MSYS2_ARG_CONV_EXCL='*' pwsh -NoProfile -NonInteractive -CommandWithArgs \
            '[System.IO.Compression.ZipFile]::ExtractToDirectory($args[0], $args[1])' \
            "$(cygpath -aw "$output/test-skill.zip")" "$(cygpath -aw "$scratch/extracted")"
        ;;
    *) unzip -q "$output/test-skill.zip" -d "$scratch/extracted" ;;
esac
diff -r "$scratch/expected-contents" "$scratch/extracted"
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
