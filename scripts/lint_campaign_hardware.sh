# Hardware reservations are separate from expiring editor claims. One
# coordinator host and registry directory own the physical inventory.
# shellcheck shell=bash
# shellcheck disable=SC2154
hardware_lock() {
    local coordinator
    coordinator=$(configured_coordinator)
    [[ -n "$coordinator" ]] || die "hardware leases require a coordinator registry"
    hardware_devices=$(jq -ce '.hardware_devices |
        select(type=="array" and length>0 and length==(unique|length) and
        all(.[]; type=="string" and test("^[A-Za-z0-9][A-Za-z0-9_-]{0,47}$")))' "$coordinator") ||
        die "coordinator must declare hardware_devices"
    hardware_root="$(dirname "$coordinator")/hardware-leases"
    mkdir -p "$hardware_root"
    exec {hardware_fd}>"$hardware_root/lock"
    flock -x "$hardware_fd"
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
hardware_acquire() (
    local minutes=$1 scope=$2 device receipt existing list now issue directory
    shift 2
    hardware_duration "$minutes"
    [[ -n "$scope" && "$scope" != *$'\n'* && "$scope" != *$'\r'* && $# -gt 0 ]] ||
        die "hardware lease requires scope and device(s)"
    issue=$(hardware_issue)
    hardware_lock
    list=$(jq -cn '$ARGS.positional' --args "$@")
    jq -ne --argjson requested "$list" --argjson inventory "$hardware_devices" '
        ($requested|length)==($requested|unique|length) and ($requested-$inventory)==[]' >/dev/null ||
        die "unknown or duplicate hardware device"
    shopt -s nullglob
    for existing in "$hardware_root"/lease.*/lease.txt; do
        hardware_reserved "$existing" || continue
        list=$(hardware_field "$existing" devices) || die "invalid hardware receipt: $existing"
        for device in "$@"; do
            [[ ",$list," != *",$device,"* ]] ||
                die "hardware $device reserved: $existing"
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
    printf '%s\n' "$receipt"
)
hardware_renew() (
    local receipt=$1 minutes=$2 now expiry
    hardware_duration "$minutes"
    hardware_lock
    hardware_owner "$receipt"
    hardware_match_claim "$receipt"
    hardware_operation_lock "$receipt"
    now=$(date +%s)
    (( now < $(hardware_expiry "$receipt") )) || die "hardware lease expired; acquire a new lease"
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
