# Hardware reservations are separate from expiring editor claims. One
# coordinator host and registry directory own the physical inventory.
# shellcheck shell=bash
# shellcheck disable=SC2154
hardware_lock() {
    hardware_coordinator=$(configured_coordinator)
    [[ -n "$hardware_coordinator" ]] || die "hardware leases require a coordinator registry"
    hardware_root="$(dirname "$hardware_coordinator")/hardware-leases"
    mkdir -p "$hardware_root/waiting"
    exec {hardware_fd}>"$hardware_root/lock"
    flock -x "$hardware_fd"
    hardware_registry=$(cat "$hardware_coordinator") || die "cannot read coordinator registry"
    hardware_devices=$(jq -ce '.hardware_devices |
        select(type=="array" and length>0 and length==(unique|length) and
        all(.[]; type=="string" and test("^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$")))' <<<"$hardware_registry") ||
        die "coordinator must declare hardware_devices"
}
hardware_unlock() { flock -u "$hardware_fd"; exec {hardware_fd}>&-; }
hardware_field() {
    awk -v key="$2=" 'index($0,key)==1 { n++; value=substr($0,length(key)+1) }
        END { if(n!=1 || value=="") exit 1; print value }' "$1"
}
hardware_time() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
hardware_duration() {
    if [[ ! "$1" =~ ^[1-9][0-9]{0,2}$ ]] || (( $1 > 30 )); then
        die "hardware lease duration must be 1–30 minutes"
    fi
}
hardware_receipt() {
    local receipt=$1 name
    name=$(basename "$(dirname "$receipt")")
    [[ "$name" =~ ^lease\.[A-Za-z0-9]+$ &&
        "$receipt" == "$hardware_root/$name/lease.txt" && -f "$receipt" ]] ||
        die "use the canonical hardware lease receipt path"
}
hardware_unreleased() {
    [[ -f "$1" ]] && ! hardware_field "$1" released >/dev/null
}
hardware_expiry() {
    date -d "$(hardware_field "$1" expiry)" +%s
}
hardware_reserved() (
    local receipt=$1 expiry fd
    hardware_unreleased "$receipt" || exit 1
    expiry=$(hardware_expiry "$receipt") || die "invalid hardware expiry: $receipt"
    (( $(date +%s) >= expiry )) || exit 0
    # A timed operation may still be terminating. Never overlap it.
    local lock
    lock="$(dirname "$receipt")/operation.lock"
    if [[ ! -e "$lock" ]]; then : >"$lock" || die "cannot create operation lock: $lock"; fi
    exec {fd}<"$lock" || die "cannot open operation lock: $lock"
    if flock -n "$fd"; then exit 1; fi
    exit 0
)
hardware_owner() {
    hardware_receipt "$1"
    hardware_unreleased "$1" || die "hardware lease already released"
    [[ "$(hardware_field "$1" owner)" == "$worker" &&
        "$(hardware_field "$1" campaign)" == "$state" ]] || die "hardware lease belongs to another worker or campaign"
}
hardware_issue() {
    local issue
    issue=$(jq -er '.issue | select(test("^[1-9][0-9]*$"))' "$claim") ||
        die "hardware leases require an active issue claim"
    printf '%s\n' "$issue"
}
hardware_match_claim() {
    [[ "$(hardware_field "$1" issue)" == "$(hardware_issue)" ]] ||
        die "hardware lease belongs to a different issue"
}
hardware_operation_lock() {
    local lock
    lock="$(dirname "$1")/operation.lock"
    if [[ ! -e "$lock" ]]; then : >"$lock" || die "cannot create operation lock: $lock"; fi
    exec {operation_fd}<"$lock" || die "cannot open operation lock: $lock"
    flock -n "$operation_fd" || die "hardware operation still running"
}
# Requests survive a busy response but never outlive their exact editor
# claim or ten minutes without a retry. The hardware lock serializes
# queue changes and grants; active operations are never preempted.
hardware_request_path() {
    local digest
    digest=$(printf '%s\0%s' "$state" "$worker" | sha256sum) || return 1
    printf '%s/waiting/%s.json\n' "$hardware_root" "${digest%% *}"
}
hardware_schedule() {
    hardware_plan=$(queue_plan "$hardware_coordinator") || die "cannot rank hardware requests"
}
hardware_priority() {
    local directory=$1 issue=$2 name
    name=$(jq -er --arg directory "$directory" '
        .repositories | to_entries[] | select(.value.state == $directory) | .key
    ' <<<"$hardware_registry") || return 1
    jq -er --arg ref "$name#$issue" '.ranking[$ref].effective_priority' <<<"$hardware_plan"
}
hardware_register_request() {
    local issue=$1 requested=$2 scope=$3 now order branch
    now=$(date +%s)
    order=$(date +%s%N)
    branch=$(jq -er .branch "$claim")
    request=$(hardware_request_path)
    if [[ -f "$request" ]]; then
        # Identical retries keep FIFO order, but a different device set,
        # claim epoch or expired request starts a new place in the queue.
        order=$(jq -er --arg branch "$branch" --arg issue "$issue" --argjson requested "$requested" --argjson now "$now" '
            select(.branch==$branch and .issue==$issue and .devices==$requested and .expires>$now) | .requested_at
        ' "$request" 2>/dev/null) || order=$(date +%s%N)
    fi
    jq -cn --arg owner "$worker" --arg campaign "$state" --arg issue "$issue" --arg branch "$branch" \
        --argjson devices "$requested" --arg scope "$scope" --arg order "$order" --argjson expires "$((now+600))" '
        {owner:$owner,campaign:$campaign,issue:$issue,branch:$branch,devices:$devices,scope:$scope,requested_at:$order,expires:$expires}
    ' >"$request.tmp"
    mv "$request.tmp" "$request"
}
hardware_waiting_records() (
    local record entry directory owner issue priority now
    now=$(date +%s)
    shopt -s nullglob
    for record in "$hardware_root"/waiting/*.json; do
        entry=$(cat "$record") || exit 1
        directory=$(jq -er .campaign <<<"$entry") || exit 1
        owner=$(jq -er .owner <<<"$entry") || exit 1
        issue=$(jq -er .issue <<<"$entry") || exit 1
        if ! jq -e --argjson now "$now" --argjson inventory "$hardware_devices" '
            .expires>$now and (.owner|test("^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$")) and
            (.devices|length>0) and (.devices-$inventory)==[]
        ' <<<"$entry" >/dev/null ||
            ! priority=$(hardware_priority "$directory" "$issue") ||
            ! jq -e --argjson entry "$entry" '
                .worker==$entry.owner and .branch==$entry.branch and .issue==$entry.issue
            ' "$directory/claims/$owner.json" >/dev/null 2>&1; then
            rm -- "$record"
            continue
        fi
        jq -c --arg request "$record" --argjson priority "$priority" '
            . + {request:$request,priority:$priority}
        ' <<<"$entry"
    done | jq -s 'sort_by(.priority,.requested_at,.campaign,.owner)'
)
hardware_waiting() (
    hardware_lock
    hardware_schedule
    hardware_waiting_records
)
hardware_cancel() (
    hardware_lock
    rm -f -- "$(hardware_request_path)"
)
hardware_acquire() (
    local minutes=$1 scope=$2 device receipt existing list now issue directory requested request waiting ahead
    shift 2
    hardware_duration "$minutes"
    [[ -n "$scope" && "$scope" != *$'\n'* && "$scope" != *$'\r'* && $# -gt 0 ]] ||
        die "hardware lease requires scope and device(s)"
    issue=$(hardware_issue)
    hardware_lock
    requested=$(jq -cn '$ARGS.positional|sort' --args "$@")
    jq -ne --argjson requested "$requested" --argjson inventory "$hardware_devices" '
        ($requested|length)==($requested|unique|length) and ($requested-$inventory)==[]' >/dev/null ||
        die "unknown or duplicate hardware device"
    hardware_schedule
    hardware_register_request "$issue" "$requested" "$scope"
    waiting=$(hardware_waiting_records) || die "cannot inspect hardware requests"
    ahead=$(jq -cr --arg request "$request" --argjson devices "$requested" '
        (map(.request)|index($request)) as $own |
        if $own==null then error("current hardware request missing")
        else first(.[:$own][] | select(any(.devices[]; . as $d | $devices|index($d)!=null))) // empty end
    ' <<<"$waiting") || die "cannot determine hardware queue position"
    if [[ -n "$ahead" ]]; then
        die "hardware request queued behind $(jq -r '.owner+" (issue "+.issue+", priority "+(.priority|tostring)+")"' <<<"$ahead"); retry within 10 minutes or cancel"
    fi
    shopt -s nullglob
    for existing in "$hardware_root"/lease.*/lease.txt; do
        hardware_reserved "$existing" || continue
        list=$(hardware_field "$existing" devices) || die "invalid hardware receipt: $existing"
        for device in "$@"; do
            [[ ",$list," != *",$device,"* ]] ||
                die "hardware $device reserved: $existing; request queued, retry within 10 minutes or cancel"
        done
    done
    directory=$(mktemp -d "$hardware_root/lease.XXXXXXXX")
    receipt="$directory/lease.txt"
    list=$(IFS=,; printf '%s' "$*")
    now=$(date +%s)
    printf 'owner=%s\nissue=%s\ncampaign=%s\ndevices=%s\nscope=%s\nstart=%s\nexpiry=%s\n' \
        "$worker" "$issue" "$state" "$list" "$scope" "$(hardware_time "$now")" \
        "$(hardware_time "$((now+minutes*60))")" >"$directory/receipt.tmp"
    : >"$directory/operation.lock"
    mv "$directory/receipt.tmp" "$receipt"
    rm -- "$request"
    printf '%s\n' "$receipt"
)
hardware_renew() (
    local receipt=$1 minutes=$2 now expiry priority devices waiting ahead
    hardware_duration "$minutes"
    hardware_lock
    hardware_owner "$receipt"
    hardware_match_claim "$receipt"
    hardware_operation_lock "$receipt"
    now=$(date +%s)
    (( now < $(hardware_expiry "$receipt") )) || die "hardware lease expired; acquire a new lease"
    hardware_schedule
    priority=$(hardware_priority "$state" "$(hardware_issue)") || die "cannot rank hardware owner"
    devices=$(hardware_field "$receipt" devices | jq -Rc 'split(",")')
    waiting=$(hardware_waiting_records) || die "cannot inspect hardware requests"
    ahead=$(jq -cr --arg owner "$worker" --arg campaign "$state" --argjson priority "$priority" --argjson devices "$devices" '
        first(.[] | select((.owner!=$owner or .campaign!=$campaign) and .priority<=$priority and
            any(.devices[]; . as $d | $devices|index($d)!=null))) // empty
    ' <<<"$waiting") || die "cannot determine hardware renewal priority"
    if [[ -n "$ahead" ]]; then
        die "hardware renewal would delay $(jq -r '.owner+" (issue "+.issue+", priority "+(.priority|tostring)+")"' <<<"$ahead"); existing lease remains valid, restore and release before expiry"
    fi
    expiry=$(hardware_time "$((now+minutes*60))")
    # Keep the canonical path and original ownership; replace atomically.
    sed "s/^expiry=.*/expiry=$expiry/" "$receipt" >"$receipt.tmp"
    mv "$receipt.tmp" "$receipt"
    printf '%s\n' "$receipt"
)
hardware_release() (
    local receipt=$1
    hardware_lock
    hardware_owner "$receipt"
    hardware_operation_lock "$receipt"
    # Retain the canonical receipt for historical evidence and revoke it.
    { cat "$receipt"; printf 'released=%s\n' "$(hardware_time "$(date +%s)")"; } >"$receipt.tmp"
    mv "$receipt.tmp" "$receipt"
)
hardware_run() (
    local receipt=$1 expiry remaining
    shift
    hardware_lock
    hardware_owner "$receipt"
    hardware_match_claim "$receipt"
    hardware_operation_lock "$receipt"
    expiry=$(hardware_expiry "$receipt")
    remaining=$((expiry-$(date +%s)))
    (( remaining > 0 )) || die "hardware lease expired; acquire a new lease"
    hardware_unlock
    # Hold the operation lock across the complete command, not the global
    # allocator lock. Disjoint devices may be exercised simultaneously.
    timeout --kill-after=5s "${remaining}s" "$@"
)
hardware_status() (
    local receipt expiry status
    hardware_lock
    shopt -s nullglob
    for receipt in "$hardware_root"/lease.*/lease.txt; do
        hardware_reserved "$receipt" || continue
        expiry=$(hardware_expiry "$receipt")
        status=active
        (( $(date +%s) < expiry )) || status=terminating
        jq -nc --arg receipt "$receipt" --arg status "$status" \
            --arg owner "$(hardware_field "$receipt" owner)" --arg issue "$(hardware_field "$receipt" issue)" \
            --arg campaign "$(hardware_field "$receipt" campaign)" --arg devices "$(hardware_field "$receipt" devices)" \
            --arg expiry "$(hardware_field "$receipt" expiry)" --arg scope "$(hardware_field "$receipt" scope)" \
            '{receipt:$receipt,status:$status,owner:$owner,issue:$issue,campaign:$campaign,devices:($devices|split(",")),expiry:$expiry,scope:$scope}'
    done | jq -s .
)
hardware_require_released() (
    local receipt owner=${1:-} coordinator
    coordinator=$(configured_coordinator)
    [[ -n "$coordinator" ]] || exit 0
    # Campaigns without physical hardware are unaffected.
    jq -e 'has("hardware_devices")' "$coordinator" >/dev/null || exit 0
    hardware_lock
    shopt -s nullglob
    for receipt in "$hardware_root"/lease.*/lease.txt; do
        hardware_reserved "$receipt" || continue
        [[ "$(hardware_field "$receipt" campaign)" == "$state" ]] || continue
        [[ -z "$owner" || "$(hardware_field "$receipt" owner)" == "$owner" ]] || continue
        die "release active hardware before ending claim or campaign: $receipt"
    done
)
