#!/usr/bin/env bash
# Enumerate the exact input corpus and publish only verified guest outputs.
set -euo pipefail
[[ $# == 3 ]] || { echo 'usage: run.sh MODULE ROOT OUTPUT_DIRECTORY' >&2; exit 2; }
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
module=$(realpath "$1")
root=$(cd -- "$2" && pwd -P)
# Resolve existing ancestors before creating anything; reject output aliases
# under the input corpus as well as direct descendants.
output=$3
windows=false
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) windows=true; output=$(cygpath -u "$output") ;;
esac
[[ $output == /* ]] || output=$PWD/$output
ancestor=$output
suffix=
while [[ ! -e $ancestor && ! -L $ancestor ]]; do
    suffix="/${ancestor##*/}$suffix"
    ancestor=$(dirname -- "$ancestor")
done
output=$(cd -- "$ancestor" && pwd -P)$suffix
# Require unambiguous output suffix after canonicalizing existing ancestors.
case "$suffix/" in */../*|*/./*) echo 'ambiguous output path' >&2; exit 2;; esac
for directory in rules references; do
    comparison_output=$output comparison_input=$root/$directory
    if $windows; then
        comparison_output=${comparison_output,,}
        comparison_input=${comparison_input,,}
    fi
    case "$comparison_output/" in "$comparison_input/"*) echo "output directory must not sit within package inputs" >&2; exit 2;; esac
    [[ -d "$root/$directory" && ! -L "$root/$directory" ]] || { echo "expected regular $directory directory" >&2; exit 2; }
done
for file in SKILL.md LICENSE; do
    [[ -f "$root/$file" && ! -L "$root/$file" ]] || { echo "unexpected package path type: $file" >&2; exit 2; }
done
invalid=$(find "$root/rules" "$root/references" ! -type d ! -type f -print)
[[ -z $invalid ]] || { echo "package paths must be regular files or directories: $invalid" >&2; exit 2; }
[[ -n $(find "$root/rules" -type f -print -quit) ]] || { echo 'package contains no rule files' >&2; exit 2; }
mkdir -p -- "$output"
output=$(cd -- "$output" && pwd -P)
stage=$(mktemp -d "$output/.skill-pack.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
(cd "$root"; { printf '%s\0' SKILL.md LICENSE; find rules references -type f -print0; }) |
    jq -b -Rs 'split("\u0000")[:-1]' |
    bash "$here/../scripts/run-wasi.sh" "$module" "$root" /workspace "$stage" /out --
shopt -s nullglob dotglob
files=("$stage"/*)
zips=("$stage"/*.zip)
[[ ${#files[@]} == 3 && ${#zips[@]} == 1 ]] || { echo 'unexpected packer outputs' >&2; exit 2; }
zip=${zips[0]##*/}
[[ $zip =~ ^[A-Za-z0-9][A-Za-z0-9_-]*\.zip$ ]] || exit 2
skill=${zip%.zip}.skill
for name in "$zip" "$skill" SHA256SUMS; do
    [[ -f "$stage/$name" && ! -L "$stage/$name" ]] || exit 2
    if [[ -e "$output/$name" || -L "$output/$name" ]]; then
        [[ -f "$output/$name" && ! -L "$output/$name" ]] || { echo "refusing to overwrite non-file: $output/$name" >&2; exit 2; }
    fi
done
cmp "$stage/$zip" "$stage/$skill"
if command -v sha256sum >/dev/null; then digest=$(sha256sum --binary < "$stage/$zip" | cut -d ' ' -f1)
else digest=$(shasum -a 256 --binary < "$stage/$zip" | cut -d ' ' -f1); fi
printf '%s  %s\n' "$digest" "$zip" "$digest" "$skill" | cmp - "$stage/SHA256SUMS"
for name in "$zip" "$skill" SHA256SUMS; do
    mv -f -- "$stage/$name" "$output/$name"
    printf '%s\n' "$output/$name"
done
