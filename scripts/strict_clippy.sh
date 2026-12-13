#!/usr/bin/env bash
set -euo pipefail

TOOLCHAIN=$(bash "$(dirname "${BASH_SOURCE[0]}")/toolchain-pin.sh")
PHASE=all
INVENTORY=false
PLAN=
while (( $# )); do
    case "$1" in
        --inventory)
            INVENTORY=true
            shift ;;
        --toolchain|--phase|--plan)
            if (( $# < 2 )); then
                echo "rust-skills2: missing value for $1" >&2
                exit 2
            fi
            case "$1" in
                --toolchain) TOOLCHAIN=$2 ;;
                --phase) PHASE=$2 ;;
                --plan) PLAN=$2 ;;
            esac
            shift 2 ;;
        *)
            echo "usage: strict_clippy.sh [--toolchain nightly-YYYY-MM-DD] [--phase all|format|preflight|compile] [--plan absolute-path]" >&2
            exit 2 ;;
    esac
done
if [[ "$INVENTORY" == true ]]; then
    [[ "$PHASE" == all && -z "$PLAN" ]] || { echo "inventory is a diagnostic-only full scan" >&2; exit 2; }
    exec 3>&1 1>&2
fi
case "$PHASE" in
    all|format)
        [[ -z "$PLAN" ]] || { echo "unexpected plan for $PHASE" >&2; exit 2; } ;;
    preflight|compile)
        [[ "$PLAN" == /* ]] || { echo "split strict phases require an absolute plan path" >&2; exit 2; } ;;
    *) echo "unknown strict phase: $PHASE" >&2; exit 2 ;;
esac
[[ "$TOOLCHAIN" =~ ^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || {
    echo "rust-skills2: expected a nightly toolchain" >&2
    exit 2
}

ROOT="${GITHUB_WORKSPACE:-$(pwd)}"
WORKDIR="${RUST_SKILLS2_WORKING_DIRECTORY:-.}"
ACTION_DIR="${RUST_SKILLS2_ACTION_DIR:-}"

if [[ -z "$ACTION_DIR" ]]; then
    # When called by the composite action, GITHUB_ACTION_PATH points at
    # .github/actions/rust-strict. For repository-local self-tests, derive it
    # from this script instead.
    if [[ -n "${GITHUB_ACTION_PATH:-}" ]]; then
        ACTION_DIR="$GITHUB_ACTION_PATH"
    else
        SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        ACTION_DIR="$SCRIPT_DIR/../.github/actions/rust-strict"
    fi
fi

if [[ ! -f "$ACTION_DIR/clippy.toml" ]]; then
    echo "rust-skills2: strict Clippy config missing at $ACTION_DIR/clippy.toml" >&2
    exit 2
fi

cd "$ROOT/$WORKDIR"

if [[ ! -f Cargo.toml ]]; then
    echo "rust-skills2: no Cargo.toml in $PWD" >&2
    exit 2
fi

read -r -a CARGO_ARGS <<< "${RUST_SKILLS2_CARGO_ARGS:---locked --workspace --all-targets}"
ALLOW_TEST_PANICS="${RUST_SKILLS2_ALLOW_TEST_PANICS:-false}"
case "$ALLOW_TEST_PANICS" in
    true|false) ;;
    *)
        echo "rust-skills2: RUST_SKILLS2_ALLOW_TEST_PANICS must be true or false" >&2
        exit 2
        ;;
esac

# cargo-args is deliberately a selector surface, not an arbitrary Cargo CLI.
# Fail closed so current or future options cannot mutate the checkout, exit
# successfully without checking, inject rustc flags, or override Cargo policy.
# A named build profile is separate from source/dependency selection. Bind it
# into the preflight plan and pass it only to the actual compiler invocation.
PROFILE=dev
profile_selected=false
selectors=()
for ((i = 0; i < ${#CARGO_ARGS[@]}; i++)); do
    arg="${CARGO_ARGS[$i]}"
    case "$arg" in
        --profile|--profile=*)
            if [[ "$profile_selected" == true ]]; then
                echo "rust-skills2: cargo profile specified more than once" >&2
                exit 2
            fi
            if [[ "$arg" == --profile ]]; then
                if ((i + 1 >= ${#CARGO_ARGS[@]})); then
                    echo "rust-skills2: --profile requires a name" >&2
                    exit 2
                fi
                ((i += 1))
                PROFILE="${CARGO_ARGS[$i]}"
            else
                PROFILE="${arg#*=}"
            fi
            if [[ ! "$PROFILE" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$ ]]; then
                echo "rust-skills2: invalid Cargo profile name: $PROFILE" >&2
                exit 2
            fi
            profile_selected=true
            ;;
        --locked|--frozen|--offline|--workspace|--all-targets|--all-features|--no-default-features|--lib|--bins|--examples|--tests|--benches|--keep-going|--no-deps)
            selectors+=("$arg")
            ;;
        -p|--package|--exclude|-F|--features|--target|--bin|--example|--test|--bench)
            if ((i + 1 >= ${#CARGO_ARGS[@]})); then
                echo "rust-skills2: cargo-args option requires a value: $arg" >&2
                exit 2
            fi
            ((i += 1))
            value="${CARGO_ARGS[$i]}"
            if [[ -z "$value" || "$value" == -* ]]; then
                echo "rust-skills2: invalid value for cargo-args option $arg: $value" >&2
                exit 2
            fi
            selectors+=("$arg" "$value")
            ;;
        --package=*|--exclude=*|--features=*|--target=*|--bin=*|--example=*|--test=*|--bench=*)
            value="${arg#*=}"
            if [[ -z "$value" ]]; then
                echo "rust-skills2: cargo-args option requires a non-empty value: $arg" >&2
                exit 2
            fi
            selectors+=("$arg")
            ;;
        *)
            echo "rust-skills2: unsupported cargo-args option: $arg" >&2
            echo "rust-skills2: cargo-args may select workspace/package/features/target/target-kind, build profile and lock/offline behavior only" >&2
            exit 2
            ;;
    esac
done
CARGO_ARGS=("${selectors[@]}")

has_cargo_arg() {
    local needle=$1
    local arg
    for arg in "${CARGO_ARGS[@]}"; do
        if [[ "$arg" == "$needle" ]]; then
            return 0
        fi
    done
    return 1
}

if [[ "$PHASE" == all || "$PHASE" == format ]]; then
    echo "rust-skills2: cargo +$TOOLCHAIN fmt --all --check"
    cargo "+$TOOLCHAIN" fmt --all --check
    [[ "$PHASE" != format ]] || exit 0
fi

# A Cargo invocation has one Clippy configuration. Refuse conflicting
# selected-package policies rather than weakening a strict sibling or
# multiplying compiler passes. Callers may deliberately select separate
# scopes if their packages truly need different test-panic settings.
resolve_test_policy() {
    local rows=$1 effective='' visibility='' policy spec selected_visibility
    while IFS=$'\t' read -r policy spec selected_visibility; do
        case "$policy" in
            strict|relaxed) ;;
            *) echo "rust-skills2: invalid selected test policy: $policy" >&2; return 2 ;;
        esac
        [[ -n "$spec" ]] || return 2
        case "$selected_visibility" in
            explicit|standard) ;;
            *) echo "rust-skills2: invalid selected visibility policy" >&2; return 2 ;;
        esac
        [[ -z "$visibility" || "$visibility" == "$selected_visibility" ]] || return 2
        visibility=$selected_visibility
        if [[ -n "$effective" && "$effective" != "$policy" ]]; then
            echo "rust-skills2: conflicting test-panic policies in selected packages; choose one policy for the scope" >&2
            return 2
        fi
        effective=$policy
    done <<< "$rows"
    [[ -n "$effective" ]] || return 2
    printf '%s\t%s\n' "$effective" "$visibility"
}

if [[ "$PHASE" != compile ]]; then
    if [[ "$PHASE" == preflight && -e "$PLAN" ]]; then
        echo "rust-skills2: strict preflight requires a fresh plan path" >&2
        exit 2
    fi
    # Mandatory release-license policy belongs to the strict implementation,
    # not any particular workflow wrapper. Each feature/target selection must
    # validate its own normal dependency graph before compilation.
    SOURCE_POLICY_HOST="$ACTION_DIR/../../../policy-wasm/host.sh"
    SOURCE_POLICY_MODULE="$ACTION_DIR/../../../policy-wasm/module.json"
    if [[ ! -f "$SOURCE_POLICY_HOST" || ! -f "$SOURCE_POLICY_MODULE" ]]; then
        echo "rust-skills2: source policy host missing at $SOURCE_POLICY_HOST" >&2
        exit 2
    fi
    bash "$SOURCE_POLICY_HOST" licenses "$TOOLCHAIN" "${CARGO_ARGS[@]}"
    POLICY_OUTPUT="$(bash "$SOURCE_POLICY_HOST" check "$TOOLCHAIN" "$ALLOW_TEST_PANICS" "${CARGO_ARGS[@]}")"
    resolved_policy=$(resolve_test_policy "$POLICY_OUTPUT")
    IFS=$'\t' read -r TEST_POLICY VISIBILITY_POLICY <<< "$resolved_policy"

    if [[ "$PHASE" == preflight ]]; then
        # The provider allocates one private runner-local plan per exact scope.
        # Publish only after every mandatory source/license check has succeeded.
        (
            umask 077
            printf '%s\n' "$TOOLCHAIN" "$PWD" "$ALLOW_TEST_PANICS" "${CARGO_ARGS[*]}" "$PROFILE" "$TEST_POLICY" "$VISIBILITY_POLICY" > "$PLAN"
        )
        exit 0
    fi
else
    {
        IFS= read -r plan_toolchain
        IFS= read -r plan_directory
        IFS= read -r plan_panics
        IFS= read -r plan_selectors
        IFS= read -r plan_profile
        if [[ "$plan_toolchain" != "$TOOLCHAIN" || "$plan_directory" != "$PWD" ||
            "$plan_panics" != "$ALLOW_TEST_PANICS" || "$plan_selectors" != "${CARGO_ARGS[*]}" || "$plan_profile" != "$PROFILE" ]]; then
            echo "rust-skills2: strict plan does not match the compilation scope" >&2
            exit 2
        fi
        IFS= read -r TEST_POLICY
        IFS= read -r VISIBILITY_POLICY
        if IFS= read -r _extra; then
            echo "rust-skills2: unexpected trailing strict plan data" >&2
            exit 2
        fi
    } < "$PLAN"
fi

# The reusable gate intentionally owns Clippy configuration. A project-local
# clippy.toml may contain useful developer preferences, but it must not be able
# to weaken the central CI policy (for example by allowing unwrap in consts).
case "$TEST_POLICY" in
    strict) policy_file="$ACTION_DIR/clippy.toml" ;;
    relaxed)
        # Both configurations are provider-owned, stable paths visible to the
        # compiler sandbox. Only the three native test-context switches differ.
        if ! sed -E 's/^(allow-(panic|expect|unwrap)-in-tests) = false$/\1 = true/' \
            "$ACTION_DIR/clippy.toml" | cmp -s - "$ACTION_DIR/test-panics/clippy.toml"; then
            echo "rust-skills2: test-panic configuration differs from canonical policy" >&2
            exit 2
        fi
        policy_file="$ACTION_DIR/test-panics/clippy.toml"
        ;;
    *) echo "rust-skills2: invalid strict plan policy: $TEST_POLICY" >&2; exit 2 ;;
esac
# Keep provider configuration content and its execution path stable across
# checkouts; an opaque procedural macro can observe CLIPPY_CONF_DIR literally.
CLIPPY_CONF_DIR="$(bash "$ACTION_DIR/materialize-policy.sh" "$policy_file")"
export CLIPPY_CONF_DIR
echo "rust-skills2: one strict Clippy invocation (test panic policy: $TEST_POLICY)"
if [[ "$INVENTORY" == true ]]; then
    unset CARGO_BUILD_WARNINGS
else
    export CARGO_BUILD_WARNINGS=deny
fi

# CI compilation is required to run through the centrally configured sccache.
# The private strict-CI backend is intentionally local-only so clippy-driver can
# read this checked-out policy directory; public runners use runner-local sccache.
if [[ "${GITHUB_ACTIONS:-false}" == "true" ]]; then
    case "${CODEANDSOLDER_SCCACHE_MODE:-}" in
        public-actions|private-local-garage) ;;
        *)
            echo "rust-skills2: CI requires canonical sccache setup; invalid/missing CODEANDSOLDER_SCCACHE_MODE=${CODEANDSOLDER_SCCACHE_MODE:-<unset>}" >&2
            exit 2
            ;;
    esac
    if [[ -z "${RUSTC_WRAPPER:-}" || -z "${SCCACHE_BIN:-}" ]]; then
        echo "rust-skills2: CI requires RUSTC_WRAPPER and SCCACHE_BIN from canonical sccache setup" >&2
        exit 2
    fi
    if [[ -n "${RUSTC_WORKSPACE_WRAPPER:-}" ]]; then
        echo "rust-skills2: RUSTC_WORKSPACE_WRAPPER may not override the canonical CI compiler cache" >&2
        exit 2
    fi
    "$SCCACHE_BIN" --version
    echo "rust-skills2: mandatory CI sccache mode: $CODEANDSOLDER_SCCACHE_MODE"
fi

# Everything is deny-level at compiler/Clippy level. Proc macros legitimately
# inject internal allow attributes, so command-line forbid is not composable
# even for concrete lints (for example Leptos/TypedBuilder allows clippy::panic).
# The source-policy pass above makes selected lints unsuppressible in handwritten
# source while still allowing macro-generated code to manage its own internals.
LINT_ARGS=(
    -Dwarnings

    -Dunfulfilled_lint_expectations
    -Dunexpected_cfgs
    -Dunsafe_op_in_unsafe_fn

    # Proc-macro expansions legitimately inject internal allow attributes.
    # Keep groups fatal at source boundaries while allowing macro internals to
    # lower lint levels where their generated implementation requires it.
    -Dclippy::correctness
    -Dclippy::suspicious
    -Dclippy::perf

    -Dclippy::style
    -Dclippy::complexity
    -Dclippy::pedantic
    -Dclippy::nursery

    -Dclippy::unwrap_used
    -Dclippy::expect_used
    -Dclippy::panic
    -Dclippy::todo
    -Dclippy::unimplemented
    -Dclippy::dbg_macro

    -Dclippy::undocumented_unsafe_blocks
    -Dclippy::missing_safety_doc
    -Dclippy::await_holding_lock

    # Handwritten suppressions are validated by the source-policy pass:
    # #[allow] is forbidden; narrow reasoned #[expect] is the only supported
    # handwritten suppression form for policy-suppressible lints. Keep
    # unreasoned allow attributes fatal in generated/macro-expanded code too.
    -Dclippy::allow_attributes_without_reason
    -Dclippy::deprecated_attributes_without_note
    -Dclippy::must_use_without_reason
)

# A scope that already requires reachable public declarations must not also
# require the opposite style preference. Promote unreachable_pub to an
# explicit denial for the entire invocation, and replace only its conflicting
# Clippy lint. Scopes without the existing Cargo constraint are unchanged.
case "$VISIBILITY_POLICY" in
    explicit) LINT_ARGS+=(-Dunreachable_pub -Aclippy::redundant_pub_crate) ;;
    standard) ;;
    *) echo "rust-skills2: invalid strict plan visibility policy" >&2; exit 2 ;;
esac

run_clippy() {
    printf 'rust-skills2: cargo +%s clippy' "$TOOLCHAIN"
    printf ' %q' --profile "$PROFILE" "${CARGO_ARGS[@]}"
    printf ' --'
    printf ' %q' "${LINT_ARGS[@]}"
    printf '\n'
    if [[ "$INVENTORY" == true ]]; then
        local -a diagnostics=() selectors=("${CARGO_ARGS[@]}")
        local arg
        for arg in "${LINT_ARGS[@]}"; do
            case "$arg" in
                -Dclippy::correctness|-Dclippy::suspicious|-Dclippy::perf|-Dunsafe_op_in_unsafe_fn) diagnostics+=("$arg") ;;
                -D*) diagnostics+=("-W${arg#-D}") ;;
                *) diagnostics+=("$arg") ;;
            esac
        done
        if ! has_cargo_arg --keep-going; then selectors+=(--keep-going); fi
        cargo "+$TOOLCHAIN" clippy --profile "$PROFILE" "${selectors[@]}" --message-format=json -- "${diagnostics[@]}" -Dclippy::suspicious_operation_groupings >&3
    else
        cargo "+$TOOLCHAIN" clippy --profile "$PROFILE" "${CARGO_ARGS[@]}" -- "${LINT_ARGS[@]}"
    fi
}

run_clippy
