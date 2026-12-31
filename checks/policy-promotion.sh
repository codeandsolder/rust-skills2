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
strict_provider_pin() {
    local workflow pin runtime
    workflow=$(git show "$1:.github/workflows/strict-rust.yml") || return 2
    # Match the campaign entrypoint: every ci-release provider reference must
    # agree, and the direct runtime action must be present exactly once.
    pin=$(sed -nE 's#^[[:space:]]*uses:[[:space:]]*codeandsolder/ci-workflows/[^@]+@([a-f0-9]{40})[[:space:]]+\# ci-release[[:space:]]*$#\1#p' <<<"$workflow" | sort -u) || return 2
    runtime=$(sed -nE 's~^[[:space:]]*uses:[[:space:]]+codeandsolder/ci-workflows/\.github/actions/native-packages@([a-f0-9]{40})[[:space:]]+# ci-release[[:space:]]*$~\1~p' <<<"$workflow") || return 2
    [[ $runtime =~ ^[a-f0-9]{40}$ && $pin == "$runtime" ]] || { echo 'Missing or ambiguous pinned strict provider references' >&2; return 2; }
    printf '%s\n' "$pin"
}
before=$(strict_provider_pin "$old")
after=$(strict_provider_pin "$new")
if [[ $before == "$after" ]]; then echo unchanged; exit 0; fi
# A changed provider pin is a release signal only when the direct native
# runtime action or the campaign's executed local transport actually changes.
# Tests and unrelated provider files remain excluded. Read immutable tree
# entries at the exact pins in one authenticated request without executing code.
runtime_dir=.github/actions/native-packages
transport_dir=scripts
query=$(cat <<'GRAPHQL'
query($old:String!, $new:String!, $oldTransport:String!, $newTransport:String!){
  repository(owner:"codeandsolder",name:"ci-workflows"){
    old:object(expression:$old){...Files}
    new:object(expression:$new){...Files}
    oldTransport:object(expression:$oldTransport){...Files}
    newTransport:object(expression:$newTransport){...Files}
  }
}
fragment Files on Tree{entries{name mode type oid}}
GRAPHQL
)
gh api graphql -f "old=$before:$runtime_dir" -f "new=$after:$runtime_dir" \
    -f "oldTransport=$before:$transport_dir" -f "newTransport=$after:$transport_dir" -f "query=$query" |
    jq -er '
        def files($expected):
            [.entries[] | select(.name as $name | $expected | index($name))] | sort_by(.name) |
            if map(.name)!=$expected or
                (all(.[]; .type=="blob" and (.mode==33188 or .mode==33261) and
                    (.oid | test("^[0-9a-f]{40}$"))) | not)
            then error("Missing or invalid strict provider blobs")
            else map([.name,.mode,.oid]) end;
        def identity($runtime; $transport):
            ($runtime | files(["action.yml","prepare.sh"])) +
            ($transport | files(["local-ci-schedule.sh","local-ci.sh"]));
        if (.errors // [] | length)!=0 then error("Provider identity lookup failed") else
            .data.repository as $repo |
            identity($repo.old; $repo.oldTransport) as $before |
            identity($repo.new; $repo.newTransport) as $after |
            if $before==$after then "unchanged" else "promote" end
        end'
