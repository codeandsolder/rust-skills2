#!/usr/bin/env bash
# Publish immutable provider configuration without changing its compiler-visible
# identity between checkouts or racing concurrent validation jobs.
set -euo pipefail
[[ $# == 1 || $# == 2 ]] || { echo 'usage: materialize-policy.sh SOURCE [HOME_DIRECTORY]' >&2; exit 2; }
source=$1
home=${2:-$HOME}
base="$home/.config/rust-skills2/clippy-policies/v1"
mkdir -p -- "$base"
root=$(cd -- "$base" && pwd -P)
stage=$(mktemp -d "$root/.publish-XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
cp -- "$source" "$stage/clippy.toml"
chmod 444 "$stage/clippy.toml"
if command -v sha256sum >/dev/null; then
    digest=$(sha256sum -- "$stage/clippy.toml")
else
    digest=$(shasum -a 256 -- "$stage/clippy.toml")
fi
digest=${digest%% *}
[[ $digest =~ ^[0-9a-f]{64}$ ]] || exit 2
directory="$root/$digest"
invalid() {
    echo "Invalid materialized Clippy policy: $directory" >&2
    exit 2
}
# The directory may become visible before its file, but the file is installed
# by an atomic hard link to an already complete, read-only staging file.
# Concurrent publishers never overwrite a winner or expose partial bytes.
if ! mkdir -- "$directory" 2>/dev/null; then
    [[ -d $directory && ! -L $directory ]] || invalid
fi
[[ -d $directory && ! -L $directory ]] || invalid
if ! ln -- "$stage/clippy.toml" "$directory/" 2>/dev/null; then
    [[ -f $directory/clippy.toml && ! -L $directory/clippy.toml ]] || invalid
fi
shopt -s dotglob nullglob
entries=("$directory"/*)
[[ ${#entries[@]} == 1 && ${entries[0]} == "$directory/clippy.toml" &&
   -f $directory/clippy.toml && ! -L $directory/clippy.toml ]] || invalid
cmp -s -- "$stage/clippy.toml" "$directory/clippy.toml" || invalid
# Git Bash's POSIX pathname is not a native Windows compiler pathname.
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) cygpath -m "$directory" ;;
    *) printf '%s\n' "$directory" ;;
esac
