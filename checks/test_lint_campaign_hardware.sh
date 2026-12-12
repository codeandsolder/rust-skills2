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
    printf '[{"id":"1","title":"Hardware","depends":[],"paths":["source"]},{"id":"2","title":"Independent","depends":[],"paths":["source"]},{"id":"3","title":"Dependent","depends":["1"],"paths":["source"]}]\n' >"$tmp/$name-issues.json"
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
reject run one publish same --custom 'true'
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
# Priority is the live issue scheduler's dependency-inherited priority, not
# a worker-provided label. Existing leases are not preempted by a request.
jq 'map(.priority=220)' "$tmp/one-state/issues.json" >"$tmp/one-priority.json"
jq '.[0].priority=220 | .[1].priority=0 | .[2].priority=0' "$tmp/two-state/issues.json" >"$tmp/two-priority.json"
run one amend-issues "$tmp/one-priority.json"
run two amend-issues "$tmp/two-priority.json"
run one claim-issue same 1 >/dev/null
run one claim-issue optional 2 >/dev/null
run two claim-issue peer 2 >/dev/null
low=$(run one hardware-acquire same 30 'optional live' Wave7)
reject run two hardware-acquire same 30 'baseline waiting' Wave7
run two hardware-waiting | jq -e 'length==1 and .[0].owner=="same" and .[0].priority==0 and .[0].devices==["Wave7"]' >/dev/null
first=$(run two hardware-waiting | jq -er '.[0].requested_at')
reject run two hardware-acquire same 30 'baseline retry' Wave7
[[ $(run two hardware-waiting | jq -er '.[0].requested_at') == "$first" ]]
# A second baseline worker cannot jump the FIFO queue on the same device.
reject run two hardware-acquire peer 30 'equal priority' Wave7
# A low-priority worker can still operate on another device.
other=$(run one hardware-acquire optional 30 'disjoint optional' Wyse)
run one hardware-run same "$low" touch "$tmp/active-unchanged"
[[ -e "$tmp/active-unchanged" ]]
before=$(sed -n 's/^expiry=//p' "$low")
reject run one hardware-renew same "$low" 30
[[ $(sed -n 's/^expiry=//p' "$low") == "$before" ]]
run one hardware-release same "$low"
reject run one hardware-acquire same 30 'cannot steal' Wave7
reject run two hardware-acquire peer 30 'cannot jump FIFO' Wave7
high=$(run two hardware-acquire same 30 'baseline wins' Wave7)
run one hardware-status | jq -e --arg high "$high" --arg other "$other" 'length==2 and any(.[]; .receipt==$high) and any(.[]; .receipt==$other)' >/dev/null
# An equal-priority waiter gets the next turn rather than being starved.
reject run two hardware-renew same "$high" 30
run two hardware-release same "$high"
equal=$(run two hardware-acquire peer 30 'FIFO successor' Wave7)
# A lower-priority pending request cannot prevent baseline renewal.
[[ $(run two hardware-renew peer "$equal" 30) == "$equal" ]]
run two hardware-release peer "$equal"
# Cancellation immediately removes an unwanted multi-device request.
reject run two hardware-acquire same 30 'both baseline devices' Wave7 Wyse
reject run one hardware-acquire same 30 'atomic waiter' Wave7
run two hardware-cancel same
low=$(run one hardware-acquire same 30 'cancelled waiter' Wave7)
run one hardware-release same "$low"
# A multi-device waiter expires without claiming or holding either device.
reject run two hardware-acquire same 30 'expire waiter' Wave7 Wyse
request=$(run two hardware-waiting | jq -er '.[]|select(.owner=="same" and .priority==0)|.request')
jq '.expires=0' "$request" >"$request.tmp"
mv "$request.tmp" "$request"
low=$(run one hardware-acquire same 30 'expired waiter' Wave7)
run one hardware-release same "$low"
# Reassignment under the same worker ID must not inherit stale hardware
# demand from the old claim. A new editor must request its own devices.
reject run two hardware-acquire same 30 'stale epoch' Wave7 Wyse
run two release same
run two claim-issue same 1 >/dev/null
run two hardware-waiting | jq -e 'all(.[]; .priority!=0)' >/dev/null
low=$(run one hardware-acquire same 30 'new epoch free' Wave7)
run one hardware-release same "$low"
run one hardware-release optional "$other"
run one hardware-waiting | jq -e 'length==0' >/dev/null
# Hold only the device that has been exposed to an operation whose
# recovery cannot be assumed on timeout. A held device is still subject
# to ordinary exclusive operation leases.
h=$(run one hardware-acquire same 30 'cold boot' Wave7)
reject run one hardware-hold same "$h" 'invalid subset' Wave7 Wyse
run one hardware-status | jq -e 'all(.[]; .status!="held")' >/dev/null
# A queued higher-priority waiter must not prevent recovery.
reject run two hardware-acquire same 30 'waiter' Wave7
run one hardware-hold same "$h" 'DMA owners retained' Wave7
run two hardware-waiting | jq -e 'length==0' >/dev/null
reject run two hardware-acquire same 30 'held device' Wave7 Wyse
unrelated=$(run two hardware-acquire peer 30 'free peer' Wyse)
run two hardware-release peer "$unrelated"
run one hardware-renew same "$h" 30 >/dev/null
reject run one hardware-hold same "$h" duplicate Wave7
sed -i 's/^expiry=.*/expiry=2000-01-01T00:00:00Z/' "$h"
run one hardware-status | jq -e 'length==1 and .[0].status=="held" and .[0].devices==["Wave7"] and .[0].expiry==null' >/dev/null
reject run one hardware-unhold same "$h" 'expired receipt' Wave7
reject run one publish same --custom 'true'
mkdir "$tmp/other-coordinator"
cp "$registry" "$tmp/other-coordinator/registry.json"
reject run one coordinate "$tmp/other-coordinator/registry.json"
reject run two hardware-acquire same 30 'cannot steal expired hold' Wave7
run one release same
run one claim-issue replacement 1 >/dev/null
recovery=$(run one hardware-acquire replacement 30 'recover held device' Wave7)
reject run one hardware-unhold replacement "$recovery" 'invalid subset' Wave7 Wyse
run one hardware-unhold replacement "$recovery" 'independent cold power and stock identity receipt' Wave7
run one hardware-status | jq -e 'length==1 and .[0].status=="active"' >/dev/null
run one hardware-release replacement "$recovery"
next=$(run two hardware-acquire same 30 'restored hardware' Wave7)
run two hardware-release same "$next"
jq -e 'length==1 and .[0].cleared_by=="replacement" and .[0].recovery_reason=="independent cold power and stock identity receipt"' "$tmp/hardware-leases/holds.json" >/dev/null
# Atomic multi-device holds and clears.
both=$(run one hardware-acquire replacement 30 'both' Wave7 Wyse)
run one hardware-hold replacement "$both" 'two exposed devices' Wave7 Wyse
run one hardware-release replacement "$both"
run one hardware-status | jq -e 'length==2 and all(.[]; .status=="held")' >/dev/null
both=$(run one hardware-acquire replacement 30 'recover both' Wyse Wave7)
run one hardware-unhold replacement "$both" 'restoration receipts' Wave7 Wyse
run one hardware-release replacement "$both"
run one hardware-status | jq -e 'length==0' >/dev/null
# Retirement must not strand an issue-owned hold after worker release.
retained=$(run one hardware-acquire optional 30 'retirement guard' Wave7)
run one hardware-hold optional "$retained" 'recovery required' Wave7
run one hardware-release optional "$retained"
run one release optional
reject run one retire-issue 2 obsolete
run one claim-issue successor 2 >/dev/null
retained=$(run one hardware-acquire successor 30 'recover before retirement' Wave7)
run one hardware-unhold successor "$retained" 'restoration evidence' Wave7
run one hardware-release successor "$retained"
run one release successor
run one retire-issue 2 obsolete
printf 'PASS: cross-campaign exclusive hardware reservations, concurrent operations, expiry, bounded execution, stale receipt isolation, priority admission, FIFO, cancellation, claim epochs and durable recovery holds\n'
