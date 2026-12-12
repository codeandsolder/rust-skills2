#!/usr/bin/env bash
# Compare every accepted frozen selection against Cargo's independent unit graph.
set -euo pipefail
[[ $# -ge 3 && $1 =~ ^nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo 'usage: compare_workspace_policy.sh NIGHTLY NATIVE_HOST MODULE...' >&2; exit 2; }
toolchain=$1 host=$(realpath "$2"); shift 2
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
golden="$root/policy-wasm/tests/golden/workspace-policy.json"
jq -b -e '.schema==1 and .historical==12 and (.cases|length)==21 and ([.cases[]|select(.status==0)]|length)==15' "$golden" >/dev/null
scratch=$(mktemp -d "$(cd -- "${RUNNER_TEMP:-${TMPDIR:-/tmp}}" && pwd -P)/workspace-policy.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
for fixture in strict-ci-pass strict-ci-workspace-overrides strict-ci-workspace-default-panics; do
    (cd "$root/checks/fixtures/$fixture"; cargo "+$toolchain" metadata --no-deps --format-version 1) > "$scratch/$fixture.metadata"
    actual=$(jq -b -c '.workspace_members as $members | [.packages[]|select(.id as $id|$members|index($id))|.name+"@"+.version]|sort' "$scratch/$fixture.metadata")
    case "$fixture" in
        strict-ci-pass) expected='["strict-ci-pass@0.0.0"]' ;;
        *) expected='["legacy-member@0.1.0","strict-member@0.1.0"]' ;;
    esac
    [[ $actual == "$expected" ]]
done
jq -b -e '[.cases[].fixture]|unique==["strict-ci-pass","strict-ci-workspace-default-panics","strict-ci-workspace-overrides"]' "$golden" >/dev/null
while IFS= read -r item; do
    fixture=$(jq -b -er .fixture <<< "$item")
    selectors=()
    while IFS= read -r selector; do selectors+=("$selector"); done < <(jq -b -r '.selectors[]' <<< "$item")
    if [[ $(jq -b -er .status <<< "$item") == 0 ]]; then
        key=$(jq -b -c '[.fixture,.selectors]' <<< "$item" | git hash-object --stdin)
        if [[ ! -f "$scratch/$key" ]]; then
            (cd "$root/checks/fixtures/$fixture"; cargo "+$toolchain" check ${selectors[@]+"${selectors[@]}"} --all-targets --unit-graph -Z unstable-options) > "$scratch/$key"
        fi
        actual=$(jq -b -c --slurpfile metadata "$scratch/$fixture.metadata" '
            ($metadata[0].packages|map({key:.id,value:(.name+"@"+.version)})|from_entries) as $names
            | [.roots[] as $i|.units[$i].pkg_id|$names[.]|select(.!=null)]|unique' "$scratch/$key")
        expected=$(jq -b -c '[.rows[]|split("\t")[1]]|sort' <<< "$item")
        [[ $actual == "$expected" ]] || { echo "Cargo graph mismatch: $item" >&2; exit 1; }
    fi
done < <(jq -b -c '.cases[]' "$golden")
for module in "$@"; do
    module=$(realpath "$module")
    while IFS= read -r item; do
        fixture=$(jq -b -er .fixture <<< "$item")
        default=$(jq -b -r .default <<< "$item")
        selectors=()
        while IFS= read -r selector; do selectors+=("$selector"); done < <(jq -b -r '.selectors[]' <<< "$item")
        status=0
        (cd "$root/checks/fixtures/$fixture"; bash "$root/policy-wasm/host.sh" --host "$host" --module "$module" check "$toolchain" "$default" ${selectors[@]+"${selectors[@]}"}) > "$scratch/stdout" 2> "$scratch/stderr" || status=$?
        expected_status=$(jq -b -er .status <<< "$item")
        if [[ $status != "$expected_status" ]]; then cat "$scratch/stderr" >&2; echo "Wrong status $status: $item" >&2; exit 1; fi
        jq -b -r '.rows[]+"\tstandard"' <<< "$item" > "$scratch/expected"
        diff -u "$scratch/expected" "$scratch/stdout"
        if (( status != 0 )); then [[ $(<"$scratch/stderr") == *rust-skills2:* ]]; fi
    done < <(jq -b -c '.cases[]' "$golden")
    printf '%s: 21 frozen workspace policy acceptances and real Cargo unit-graph parity passed\n' "$module"
done
