#!/usr/bin/env bash
# Real Git policy commits; deterministic provider tree responses for the one
# authenticated read. No remote writes, credentials or provider code are used.
set -euo pipefail
helper=$(cd -- "$(dirname -- "$0")" && pwd -P)/policy-promotion.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
git init -q policy
cd policy
git config user.name Fixture
git config user.email fixture@example.invalid
mkdir -p .github/workflows ../bin
export FIXTURE=$tmp
export PATH="$tmp/bin:$PATH"
printf -v OLD_PIN '%040x' 1
printf -v NEW_PIN '%040x' 2
export OLD_PIN NEW_PIN
workflow=.github/workflows/strict-rust.yml
write_workflow() {
    printf 'name: Strict\njobs:\n  strict:\n    steps:\n      - name: Runtime\n        uses: codeandsolder/ci-workflows/.github/actions/native-packages@%s # ci-release\n' "$1" > "$workflow"
}
record() { git add .; git commit -qm "$1"; git rev-parse HEAD; }
write_workflow "$OLD_PIN"; base=$(record base)
write_workflow "$NEW_PIN"; candidate=$(record provider-pin)
# Use the actual query interface, rejecting unpinned test calls.
cat > ../bin/gh <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == api && $2 == graphql && $3 == -f && $4 == "old=$OLD_PIN:.github/actions/native-packages" &&
   $5 == -f && $6 == "new=$NEW_PIN:.github/actions/native-packages" &&
   $7 == -f && $8 == "oldTransport=$OLD_PIN:scripts" &&
   $9 == -f && ${10} == "newTransport=$NEW_PIN:scripts" && ${11} == -f &&
   ${12} == *'repository(owner:"codeandsolder",name:"ci-workflows")'* ]]
echo call >> "$FIXTURE/calls"
[[ -s $FIXTURE/tree ]] || exit 1
cat "$FIXTURE/tree"
MOCK
chmod +x ../bin/gh
printf -v a '%040x' 10; printf -v b '%040x' 11; printf -v c '%040x' 12
jq -n --arg a "$a" --arg b "$b" '
    {entries:[
        {name:"action.yml",type:"blob",mode:33188,oid:$a},
        {name:"prepare.sh",type:"blob",mode:33261,oid:$b},
        {name:"test.sh",type:"blob",mode:33261,oid:$b}]} as $tree |
    {entries:[
        {name:"local-ci.sh",type:"blob",mode:33261,oid:$a},
        {name:"local-ci-schedule.sh",type:"blob",mode:33261,oid:$b},
        {name:"test-local-ci.sh",type:"blob",mode:33261,oid:$b}]} as $transport |
    {data:{repository:{old:$tree,new:$tree,oldTransport:$transport,newTransport:$transport}}}' > "$tmp/reference"
response() { jq "$1" "$tmp/reference" > "$tmp/tree"; }
change_oid() { jq --arg alias "$1" --argjson index "$2" --arg oid "$c" '.data.repository[$alias].entries[$index].oid=$oid' "$tmp/reference" > "$tmp/tree"; }
expect() { local actual; actual=$(bash "$helper" "$base" "$candidate") || return; [[ $actual == "$1" ]]; }
reject() { if bash "$helper" "$base" "$candidate" > "$tmp/decision" 2>/dev/null; then echo 'Accepted unverified provider evidence' >&2; exit 1; fi; [[ ! -s $tmp/decision ]]; }
[[ $(bash "$helper" "$base" "$base") == unchanged && ! -e $tmp/calls ]]
response '.'; expect unchanged
change_oid new 2; expect unchanged
change_oid newTransport 2; expect unchanged
change_oid new 0; expect promote
change_oid new 1; expect promote
change_oid newTransport 0; expect promote
change_oid newTransport 1; expect promote
response '.data.repository.new.entries[1].mode=33188'; expect promote
response '.data.repository.newTransport.entries[1].mode=33188'; expect promote
response 'del(.data.repository.old.entries[0])'; reject
response '.data.repository.new=null'; reject
response '.data.repository.new.entries[1].mode=40960'; reject
response '.data.repository.new.entries[1].oid="unknown"'; reject
response '.data.repository.new.entries+=[.data.repository.new.entries[1]]'; reject
response 'del(.data.repository.oldTransport.entries[0])'; reject
response '.data.repository.newTransport=null'; reject
response '.data.repository.newTransport.entries[1].mode=40960'; reject
response '.data.repository.newTransport.entries[1].type="tree"'; reject
response '.data.repository.newTransport.entries[1].oid="unknown"'; reject
response '.data.repository.newTransport.entries+=[.data.repository.newTransport.entries[1]]'; reject
response '.errors=[{message:"incomplete response"}]'; reject
: > "$tmp/tree"; reject
# Ordinary substantive changes still promote without a network dependency.
mkdir rules; echo 'policy fixture' > rules/fixture.md
source=$(record source); calls=$(wc -l < "$tmp/calls")
[[ $(bash "$helper" "$base" "$source") == promote && $(wc -l < "$tmp/calls") == "$calls" ]]
# Missing/ambiguous references cannot authorize the pin-only exception.
printf 'name: No runtime action\n' > "$workflow"; missing=$(record missing)
if bash "$helper" "$missing" "$missing" > "$tmp/decision" 2>/dev/null; then exit 1; fi
write_workflow "$OLD_PIN"; grep 'uses:' "$workflow" > "$tmp/duplicate"; cat "$tmp/duplicate" >> "$workflow"
ambiguous=$(record ambiguous)
if bash "$helper" "$ambiguous" "$ambiguous" > "$tmp/decision" 2>/dev/null; then exit 1; fi
# An independently pinned nested provider cannot stand in for the adapter pin.
write_workflow "$OLD_PIN"
printf '        uses: codeandsolder/ci-workflows/.github/actions/setup-sccache@%s # ci-release\n' "$NEW_PIN" >> "$workflow"
mixed=$(record mixed)
if bash "$helper" "$mixed" "$mixed" > "$tmp/decision" 2>/dev/null; then exit 1; fi
printf 'Policy source, strict runtime and campaign transport promotion tests passed.\n'
