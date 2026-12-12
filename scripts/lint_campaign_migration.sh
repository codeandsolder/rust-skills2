# shellcheck shell=bash
# Paused migration: prepare immutable replacement records before changing any
# live configuration. The journal remains authoritative through interruption.
# shellcheck disable=SC2154
migration_write() {
    local source=$1 destination=$2
    cp -- "$source" "$destination.migration-tmp"
    mv -- "$destination.migration-tmp" "$destination"
}
migration_preflight_source() (
    local revision=$1 focus=$2 tip=$3 status=$4 temporary
    if [[ "$status" == failed ]]; then
        focus_require "$focus"
        return
    fi
    temporary=$(mktemp -d "$workroot/.migration-source.XXXXXXXX")
    trap 'git_repo worktree remove --force "$temporary" >/dev/null 2>&1 || true; rmdir "$temporary" 2>/dev/null || true' EXIT
    git_repo worktree add --quiet --detach "$temporary" "$revision"
    cd "$temporary" || exit
    focused_gate preflight "$focus"
    clean_at "$temporary"
    if ! git_repo merge-base --is-ancestor "$revision" "$tip"; then
        # Test the current integrated tree when possible. A real Git
        # conflict remains a source conflict for the normal validator.
        git checkout --quiet --detach "$tip"
        if git -c user.name="Campaign migration" -c user.email="campaign@localhost" merge --no-edit --no-ff "$revision" >/dev/null 2>&1; then
            focused_gate preflight "$focus"
            clean_at "$temporary"
        else
            [[ -n $(git diff --name-only --diff-filter=U) ]] || die "cannot construct migration candidate"
            say "source $revision conflicts with target; preserving its existing queue state"
            git merge --abort
        fi
    fi
)
migration_preflight_target() (
    local tip=$1 provider=$2 temporary build pin host
    temporary=$(mktemp -d "$workroot/.migration-target.XXXXXXXX")
    build=$(mktemp -d "$state/build/migration.XXXXXXXX")
    trap 'git_repo worktree remove --force "$temporary" >/dev/null 2>&1 || true; rmdir "$temporary" 2>/dev/null || true; rm -rf -- "$build"' EXIT
    git_repo worktree add --quiet --detach "$temporary" "$tip"
    cd "$temporary" || exit
    if [[ -f rust-toolchain.toml && ! -L rust-toolchain.toml && ! -e rust-toolchain ]]; then
        # The installed Rustup toolchain resolver is authoritative, not a
        # regex over a potentially differently formatted TOML manifest.
        pin=$(unset RUSTUP_TOOLCHAIN; rustup show active-toolchain)
        host=$(rustc "+$nightly" -vV | sed -n 's/^host: //p')
        [[ -n "$host" && "$pin" == "$nightly-$host (overridden by '$temporary/rust-toolchain.toml')" ]] ||
            die "target toolchain pin disagrees or is masked by a Rustup override: $pin"
    else
        die "campaign migration target requires a native rust-toolchain.toml pin"
    fi
    if [[ -n "$provider" ]]; then
        configure_campaign_build "$build"
        bash "$SKILLS/scripts/lint_campaign_ci.sh" "$tip" "$target" "$SKILLS" "$provider" "$build/receipt.json" --preflight
    fi
)
migration_lock() {
    validator_lock
    coordinator=$(configured_coordinator)
    if [[ -n "$coordinator" ]]; then
        exec {coordinator_fd}>"$(dirname "$coordinator")/registry.lock"
        flock -x "$coordinator_fd"
    fi
    lock_claims
    # Older pinned worker processes do not yet hold operation.lock. Their
    # existing per-worker locks still prevent migration during active work.
    local worker_lock worker_guard
    shopt -s nullglob
    for worker_lock in "$state/locks/"*.lock; do
        case "${worker_lock##*/}" in inventory-*|close-issue-*) continue ;; esac
        exec {worker_guard}>"$worker_lock"
        flock -xn "$worker_guard" || die "active worker operation: ${worker_lock##*/}"
    done
}
migration_coordinator() {
    local config_source=$1 mode=$2
    [[ -n "$coordinator" ]] || return 0
    if [[ "$mode" == restore ]]; then
        jq --arg state "$state" --slurpfile old "$config_source" '
            .repositories |= with_entries(if .value.state==$state then
                .value |= (del(.nightly,.nightly_version,.rustup_home,.skills_revision,.smoke,.smoke_provider) + $old[0])
            else . end)
        ' "$coordinator" >"$coordinator.migration-tmp"
    else
        jq --arg state "$state" --slurpfile new "$config_source" '
            .repositories |= with_entries(if .value.state==$state then
                .value += ($new[0]|{nightly,nightly_version,rustup_home,skills_revision,smoke,smoke_provider})
            else . end)
        ' "$coordinator" >"$coordinator.migration-tmp"
    fi
    mv -- "$coordinator.migration-tmp" "$coordinator"
}
rollback_migration() {
    local coordinator coordinator_fd digest journal record job
    [[ -e "$state/migrating" && -f "$state/migration-active" ]] || die "no active paused migration to roll back"
    migration_lock
    digest=$(<"$state/migration-active")
    [[ "$digest" =~ ^[0-9a-f]{64}\.[a-zA-Z0-9]{8}$ ]] || die "invalid migration journal identity"
    journal="$state/migrations/$digest"
    [[ -f "$journal/prepared" && ! -f "$journal/committed" ]] || die "migration has already committed or journal is incomplete"
    if [[ -f "$journal/rolled-back" ]]; then
        rm -f -- "$state/migration-active"
        say "migration already rolled back; campaign remains paused"
        return
    fi
    if ! cmp -s "$config" "$journal/old-config.json" && ! cmp -s "$config" "$journal/new-config.json"; then
        die "live configuration changed during migration"
    fi
    shopt -s nullglob
    for record in "$journal/old-queue/"*.json; do
        job=${record##*/}
        if ! cmp -s "$state/queue/$job" "$record" && ! cmp -s "$state/queue/$job" "$journal/new-queue/$job"; then
            die "queue identity changed during paused migration: $job"
        fi
    done
    touch "$journal/rolling-back"
    for record in "$journal/old-queue/"*.json; do
        migration_write "$record" "$state/queue/${record##*/}"
    done
    if [[ -d "$journal/inventory" ]]; then
        [[ ! -d "$state/inventory" ]] || rmdir "$state/inventory" || die "new inventory must be reconciled before rollback"
        mv -- "$journal/inventory" "$state/inventory"
    fi
    if [[ -n "$coordinator" ]]; then migration_coordinator "$journal/old-coordinator-metadata.json" restore; fi
    migration_write "$journal/old-config.json" "$config"
    touch "$journal/rolled-back"
    rm -f -- "$state/migration-active"
    # Preserve the pause and historical journal. Starting a new spec is an
    # explicit decision, not an automatic retry of the old configuration.
    say "migration rolled back; campaign remains paused; journal: $journal"
}
migrate_campaign() {
    local spec=$1 plan journal digest identity temporary tip provider replacement record job status focus revision
    local old_version old_revision coordinator coordinator_fd archive_inventory new_smoke
    [[ -e "$state/migrating" ]] || die "pause the campaign before migration"
    clean_policy
    need_cache
    jq -e '
      type=="object" and (keys-["nightly","rustup_home","smoke","focused"]|length)==0 and
      (.nightly|type=="string" and test("^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$")) and
      (.rustup_home|type=="string" and startswith("/")) and
      (.smoke|type=="object" and
       (if .kind=="provider" then (keys==["kind","repository"] and (.repository|type=="string" and startswith("/")))
        elif .kind=="custom" then (keys==["command","kind"] and (.command|type=="string" and length>0))
        else false end)) and
      (.focused|type=="object" and all(keys[];test("^[0-9]{9}$")))
    ' "$spec" >/dev/null || die "invalid migration specification"
    # Canonicalize the complete spec for resumability across whitespace changes.
    plan=$(jq -cS . "$spec")
    digest=$(printf '%s\n%s' "$(git -C "$SKILLS" rev-parse HEAD)" "$plan" | sha256sum | cut -d' ' -f1)
    mkdir -p "$state/migrations"
    migration_lock
    if [[ -f "$state/migration-active" ]]; then
        identity=$(<"$state/migration-active")
        [[ "$identity" =~ ^[0-9a-f]{64}\.[a-zA-Z0-9]{8}$ && "${identity%.*}" == "$digest" ]] ||
            die "resume the existing migration with its original specification"
        journal="$state/migrations/$identity"
        [[ -f "$journal/prepared" ]] || die "incomplete migration journal"
        if [[ -f "$journal/rolling-back" ]]; then
            die "resume interrupted rollback with migrate --rollback"
        fi
        if [[ -f "$journal/committed" ]]; then
            cmp -s "$config" "$journal/new-config.json" || die "committed migration differs from live configuration"
            rm -f -- "$state/migration-active" "$state/migrating"
            say "migration already committed; pause released"
            return
        fi
    else
        temporary=$(mktemp -d "$state/migrations/.prepare.XXXXXXXX")
        identity="$digest.${temporary##*.}"
        journal="$state/migrations/$identity"
        (
            trap 'rm -rf -- "$temporary"' EXIT
            mkdir "$temporary/old-queue" "$temporary/new-queue"
            cp -- "$config" "$temporary/old-config.json"
            if [[ -n "$coordinator" ]]; then
                jq -e --arg state "$state" '
                  .repositories[] | select(.state==$state) |
                  with_entries(select(.key|IN("nightly","nightly_version","rustup_home","skills_revision","smoke","smoke_provider")))
                ' "$coordinator" >"$temporary/old-coordinator-metadata.json"
            fi
            printf '%s\n' "$plan" >"$temporary/spec.json"
            old_version=$nightly_version; old_revision=$skills_revision
            nightly=$(jq -er .nightly <<<"$plan")
            rustup_home=$(jq -er .rustup_home <<<"$plan")
            use_campaign_rustup
            nightly_version=$(rustc "+$nightly" --version)
            check_compilers
            skills_revision=$(git -C "$SKILLS" rev-parse HEAD)
            provider=''
            if [[ $(jq -er .smoke.kind <<<"$plan") == provider ]]; then
                provider=$(realpath -e "$(jq -er .smoke.repository <<<"$plan")")
                git -C "$provider" rev-parse --git-dir >/dev/null
                # shellcheck disable=SC2016 # positional arguments bind at execution
                printf -v new_smoke 'bash %q "$1" "$2" %q %q "$3"' "$SKILLS/scripts/lint_campaign_ci.sh" "$SKILLS" "$provider"
            else
                new_smoke=$(jq -er .smoke.command <<<"$plan")
                bash -n -c "$new_smoke"
            fi
            tip=$(remote_tip)
            migration_preflight_target "$tip" "$provider"
            # Every unresolved record keeps its source, status, scope and
            # oracle. Old shell strings require an explicit operator choice.
            shopt -s nullglob
            local -a unresolved=()
            for record in "$state/queue/"*.json; do
                status=$(jq -er .status "$record")
                case "$status" in staging|pending|running|failed) ;; *) continue ;; esac
                job=$(jq -er .job "$record")
                unresolved+=("$job")
                focus=$(jq -ec --arg job "$job" --slurpfile rec "$record" '.focused[$job] // $rec[0].focused' <<<"$plan")
                focus_require "$focus"
                revision=$(jq -er .source "$record")
                migration_preflight_source "$revision" "$focus" "$tip" "$status"
                cp -- "$record" "$temporary/old-queue/$job.json"
                jq --argjson focus "$focus" '.focused=$focus' "$record" >"$temporary/new-queue/$job.json"
            done
            replacement=$(printf '%s\n' "${unresolved[@]}" | jq -Rsc 'split("\n")|map(select(length>0))')
            jq -e --argjson unresolved "$replacement" '(.focused|keys)-$unresolved|length==0' <<<"$plan" >/dev/null ||
                die "focused replacements must refer to unresolved jobs"
            archive_inventory=false
            if [[ "$old_version" != "$nightly_version" ]] ||
               ! git -C "$SKILLS" diff --quiet "$old_revision" "$skills_revision" -- scripts/strict_clippy.sh scripts/toolchain-pin.sh scripts/run-wasi.sh scripts/wasmer-runtime.sh policy-wasm .github/actions/rust-strict .github/workflows/strict-rust.yml; then
                archive_inventory=true
            fi
            jq --arg rev "$skills_revision" --arg home "$rustup_home" --arg nightly "$nightly" \
                --arg nv "$nightly_version" --arg smoke "$new_smoke" --arg provider "$provider" \
                '.skills_revision=$rev | .rustup_home=$home | .nightly=$nightly | .nightly_version=$nv |
                 .smoke=$smoke | .smoke_provider=$provider | del(.stable,.stable_version)' "$config" >"$temporary/new-config.json"
            printf '%s\n' "$archive_inventory" >"$temporary/archive-inventory"
            printf '%s\n' "$tip" >"$temporary/target-tip"
            touch "$temporary/prepared"
            [[ ! -e "$journal" ]] || die "migration already recorded"
            mv -- "$temporary" "$journal"
        )
    fi
    # New attempts get a distinct journal even for an identical specification.
    # An interruption before the active pointer leaves only an inert archive.
    if [[ ! -f "$state/migration-active" ]]; then
        cmp -s "$config" "$journal/old-config.json" || die "prepared migration no longer matches live config"
        printf '%s\n' "$identity" >"$state/migration-active.tmp"
        mv -- "$state/migration-active.tmp" "$state/migration-active"
    fi
    [[ "$(git -C "$SKILLS" rev-parse HEAD)" == "$(jq -er .skills_revision "$journal/new-config.json")" ]] ||
        die "resume using the prepared policy revision"
    nightly=$(jq -er .nightly "$journal/new-config.json")
    nightly_version=$(jq -er .nightly_version "$journal/new-config.json")
    rustup_home=$(jq -er .rustup_home "$journal/new-config.json")
    use_campaign_rustup
    check_compilers
    if ! cmp -s "$config" "$journal/old-config.json" && ! cmp -s "$config" "$journal/new-config.json"; then
        die "live configuration changed during migration"
    fi
    provider=$(jq -r '.smoke_provider // ""' "$journal/new-config.json")
    tip=$(remote_tip)
    migration_preflight_target "$tip" "$provider"
    shopt -s nullglob
    if [[ "$tip" != "$(<"$journal/target-tip")" ]]; then
        for record in "$journal/new-queue/"*.json; do
            migration_preflight_source "$(jq -er .source "$record")" "$(jq -ec .focused "$record")" "$tip" "$(jq -er .status "$record")"
        done
    fi
    for record in "$journal/new-queue/"*.json; do
        job=${record##*/}
        if ! cmp -s "$state/queue/$job" "$journal/old-queue/$job" && ! cmp -s "$state/queue/$job" "$record"; then
            die "queue identity changed during paused migration: $job"
        fi
        migration_write "$record" "$state/queue/$job"
    done
    if [[ $(<"$journal/archive-inventory") == true ]]; then
        if [[ ! -e "$journal/inventory" ]]; then mv -- "$state/inventory" "$journal/inventory"; fi
        mkdir -p "$state/inventory"
    fi
    # Merge only this campaign's metadata into the live registry under
    # the same exclusive lock used to synchronize publication decisions.
    migration_coordinator "$journal/new-config.json" apply
    migration_write "$journal/new-config.json" "$config"
    touch "$journal/committed"
    rm -f -- "$state/migration-active" "$state/migrating"
    unlock_claims
    validator_unlock
    say "migrated campaign configuration; journal: $journal"
}
