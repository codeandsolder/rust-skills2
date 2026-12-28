#!/usr/bin/env bash
# Read-only decision for the ci-policy publisher. Never execute provider code.
set -euo pipefail
[[ $# == 2 ]] || { echo 'Usage: policy-promotion.sh OLD_POLICY NEW_MAIN' >&2; exit 2; }
old=$(git rev-parse --verify "$1^{commit}")
new=$(git rev-parse --verify "$2^{commit}")
# The original source boundary and SHA-only churn filter remain authoritative.
pattern='^[[:space:]]*uses:[[:space:]]*codeandsolder/ci-workflows/[^@]+@[a-f0-9]{40}[[:space:]]+# (main|ci-release)[[:space:]]*$'
if git diff --quiet -I "$pattern" "$old" "$new" -- .github/actions .github/workflows/strict-rust.yml scripts policy-wasm rules references SKILL.md rust-toolchain.toml; then
    :
else
    status=$?
    [[ $status == 1 ]] || { echo "Cannot classify policy source changes: $status" >&2; exit 2; }
    echo promote
    exit 0
fi
runtime_pin() {
    local pin
    pin=$(git show "$1:.github/workflows/strict-rust.yml" |
        sed -nE 's~^[[:space:]]*uses:[[:space:]]+codeandsolder/ci-workflows/\.github/actions/native-packages@([a-f0-9]{40})[[:space:]]+# ci-release[[:space:]]*$~\1~p') || return 2
    [[ $pin =~ ^[a-f0-9]{40}$ ]] || { echo 'Missing or ambiguous pinned strict native-packages action' >&2; return 2; }
    printf '%s\n' "$pin"
}
before=$(runtime_pin "$old")
after=$(runtime_pin "$new")
if [[ $before == "$after" ]]; then echo unchanged; exit 0; fi
# This direct strict action consists of its composite definition and Bash
# entrypoint. Test files and other provider paths are not release signals.
# Fetch only that tree at each exact pin in one read-only GraphQL request.
dir=.github/actions/native-packages
query=$(cat <<'GRAPHQL'
query($old:String!, $new:String!){repository(owner:"codeandsolder",name:"ci-workflows"){old:object(expression:$old){...Files} new:object(expression:$new){...Files}}} fragment Files on Tree{entries{name mode type oid}}
GRAPHQL
)
gh api graphql -f "old=$before:$dir" -f "new=$after:$dir" -f "query=$query" |
    jq -er '
        def files:
            [.entries[] | select(.name=="action.yml" or .name=="prepare.sh")] | sort_by(.name) |
            if map(.name)!=["action.yml","prepare.sh"] or
                (all(.[]; .type=="blob" and (.mode==33188 or .mode==33261) and
                    (.oid | test("^[0-9a-f]{40}$"))) | not)
            then error("Missing or invalid strict runtime provider blobs")
            else map([.name,.mode,.oid]) end;
        if (.errors // [] | length)!=0 then error("Provider identity lookup failed") else
            (.data.repository.old | files) as $before | (.data.repository.new | files) as $after |
            if $before==$after then "unchanged" else "promote" end
        end'
