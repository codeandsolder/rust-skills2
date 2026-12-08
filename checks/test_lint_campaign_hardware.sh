#!/usr/bin/env bash
# Real scheduler commands and linked worktrees; no physical devices needed.
set -euo pipefail
SKILLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tool="$SKILLS/scripts/lint_campaign.sh"
tmp=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-hardware.XXXXXX")
trap 'touch "$tmp/done"; rm -rf -- "$tmp"' EXIT
registry="$tmp/registry.json"
for name in one two; do
    git init -q --bare -b main "$tmp/$name.git"
    git init -q -b main "$tmp/$name"
    git -C "$tmp/$name" config user.name test
    git -C "$tmp/$name" config user.email test@example.invalid
    git -C "$tmp/$name" remote add origin "$tmp/$name.git"
    printf 'base\n' >"$tmp/$name/source"
    git -C "$tmp/$name" add source
    git -C "$tmp/$name" commit -qm initial
    git -C "$tmp/$name" push -q origin main
    printf '[{"id":"1","title":"Hardware","depends":[],"paths":["source"]}]\n' >"$tmp/$name-issues.json"
    (cd "$tmp/$name"; bash "$tool" init-issues "$tmp/$name-state" main "$tmp/$name-worktrees" "$tmp/$name-issues.json" 'test -f source')
done
jq -n --arg one "$tmp/one-state" --arg two "$tmp/two-state" '
 {repositories:{one:{state:$one},two:{state:$two}},external_gates:[],hardware_devices:["Wave7","Wyse"]}' >"$registry"
run() { local name=$1 action=$2; shift 2; bash "$tool" "$action" "$tmp/$name-state" "$@"; }
reject() { if "$@" >/dev/null 2>&1; then printf 'unexpected success: %s\n' "$*" >&2; exit 1; fi; }
for name in one two; do
    run "$name" coordinate "$registry"
    run "$name" claim-issue same 1 >/dev/null
done
reject run one hardware-acquire nobody 30 test Wave7
reject run one hardware-acquire same 0 test Wave7
reject run one hardware-acquire same 31 test Wave7
reject run one hardware-acquire same 90 test Wave7
reject run one hardware-acquire same 30 test Wave7 Wave7
reject run one hardware-acquire same 30 test unknown
a=$(run one hardware-acquire same 30 'device test' Wave7)
[[ -f "$a" ]]
reject run one hardware-renew same "$a" 31
reject run one hardware-renew same "$a" 90
[[ $(run one hardware-renew same "$a" 30) == "$a" ]]
expiry=$(date -d "$(sed -n 's/^expiry=//p' "$a")" +%s)
now=$(date +%s)
(( expiry > now+1790 && expiry <= now+1800 ))
run two hardware-status | jq -e 'length==1 and .[0].devices==["Wave7"] and .[0].issue=="1"' >/dev/null
reject run two hardware-acquire same 30 both Wave7 Wyse
# Failed multi-device reservation must not acquire its free peer.
b=$(run two hardware-acquire same 30 independent Wyse)
reject run two hardware-release same "$a"
reject run one release same
reject run one publish same 'true'
# A real command holds the operation lock across its full execution.
# shellcheck disable=SC2016
run one hardware-run same "$a" bash -c 'touch "$1"; while [[ ! -e "$2" ]]; do sleep .05; done' _ "$tmp/started" "$tmp/done" &
pid=$!
for _ in $(seq 1 200); do [[ ! -e "$tmp/started" ]] || break; sleep .05; done
[[ -e "$tmp/started" ]]
reject run one hardware-release same "$a"
reject run one hardware-renew same "$a" 30
run two hardware-run same "$b" touch "$tmp/independent"
[[ -e "$tmp/independent" ]]
touch "$tmp/done"
wait "$pid"
run two hardware-release same "$b"
# An abandoned expired lease is automatically free, even without release.
sed -i 's/^expiry=.*/expiry=2000-01-01T00:00:00Z/' "$a"
chmod a-w "$(dirname "$a")/operation.lock"
run one hardware-status | jq -e 'length==0' >/dev/null
reject run one hardware-run same "$a" touch "$tmp/invalid"
[[ ! -e "$tmp/invalid" ]]
reject run one hardware-renew same "$a" 30
c=$(run two hardware-acquire same 30 both Wave7 Wyse)
run two hardware-status | jq -e 'length==1 and .[0].devices==["Wave7","Wyse"]' >/dev/null
# A late release of the old receipt cannot revoke the replacement lease.
run one hardware-release same "$a"
run two hardware-status | jq -e --arg c "$c" 'length==1 and .[0].receipt==$c' >/dev/null
run two hardware-release same "$c"
# A live command is bounded by the lease deadline, not its own runtime.
d=$(run one hardware-acquire same 30 timed Wave7)
expiry=$(date -u -d '+3 seconds' +%Y-%m-%dT%H:%M:%SZ)
sed -i "s/^expiry=.*/expiry=$expiry/" "$d"
rc=0
# shellcheck disable=SC2016
run one hardware-run same "$d" bash -c 'sleep 30; touch "$1"' _ "$tmp/overrun" || rc=$?
[[ $rc == 124 && ! -e "$tmp/overrun" ]]
run one hardware-status | jq -e 'length==0' >/dev/null
e=$(run two hardware-acquire same 30 replacement Wave7)
run two hardware-release same "$e"
# An abandoned editor is free to be reclaimed; no explicit hardware release needed.
run one release same
printf 'PASS: cross-campaign exclusive hardware reservations, concurrent operations, automatic expiry, bounded execution, stale receipt isolation\n'
