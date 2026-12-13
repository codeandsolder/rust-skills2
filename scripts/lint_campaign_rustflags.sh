#!/usr/bin/env bash
# Apply only compiler-configuration variables authenticated by the native receipt.
# The receipt is bound to the exact candidate by the caller.
apply_native_rustflags_receipt() {
    local receipt=$1 name value
    jq -e '
      .rustflags_env | type == "object" and
      all(to_entries[]; (.key | test("^(RUSTFLAGS|CARGO_ENCODED_RUSTFLAGS|CARGO_BUILD_RUSTFLAGS|CARGO_BUILD_TARGET|CARGO_TARGET_[A-Z0-9_]+_RUSTFLAGS)$")) and
        (.value | type == "string" and (contains("\u0000") | not)))
    ' "$receipt" >/dev/null || return 1
    while IFS= read -r name; do
        case "$name" in
            RUSTFLAGS|CARGO_ENCODED_RUSTFLAGS|CARGO_BUILD_RUSTFLAGS|CARGO_BUILD_TARGET|CARGO_TARGET_*_RUSTFLAGS)
                unset "$name" || return 1
                ;;
        esac
    done < <(compgen -e)
    while IFS= read -r -d '' name && IFS= read -r -d '' value; do
        export "$name=$value" || return 1
    done < <(jq -j '.rustflags_env | to_entries[] | .key, "\u0000", .value, "\u0000"' "$receipt")
}
