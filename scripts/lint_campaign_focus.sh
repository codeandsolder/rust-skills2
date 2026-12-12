# shellcheck shell=bash
# Structured focused validation. Selection and invocation share the same contract.
# shellcheck disable=SC2154
focus_schema() {
    jq -ce '
      def string: type=="string" and length>0 and (contains("\u0000")|not);
      def name: string and (startswith("-")|not);
      def names: type=="array" and all(.[]; name) and length==(unique|length);
      def only($keys): (keys_unsorted-$keys|length)==0;
      def command:
        type=="object" and only(["manifest","package","workspace","subcommand","targets","flags","args"]) and
        (.manifest|name) and (.subcommand|IN("test","check","build","run","bench","clippy")) and
        (if has("package") then (.package|name) else true end) and
        (if has("workspace") then (.workspace|type=="boolean") else true end) and
        (if .workspace==true then .package==null else true end) and
        ((if has("targets") then .targets else [] end) | type=="array" and all(.[];
            type=="object" and only(["kind","name"]) and
            (if .kind|IN("lib","bins","tests","examples","benches","all-targets") then (has("name")|not)
             else (.kind|IN("bin","test","example","bench")) and (.name|name) end)
        ) and length==(unique|length)) and
        (if any(.targets[]?; has("name")) then (.package|name) else true end) and
        ((if has("flags") then .flags else {} end) | type=="object" and only(["release","all_features","no_default_features","features","target","profile","offline","no_run","doc"]) and
          all(to_entries[]; if .key|IN("features") then (.value|names)
          elif .key|IN("target","profile") then (.value|name)
          else (.value|type=="boolean") end)) and
        ((if has("args") then .args else [] end)|type=="array" and all(.[]; type=="string" and (contains("\u0000")|not))) and
        (if (.flags.doc // false) then .subcommand=="test" and ((.targets // [])|length)==0 else true end) and
        (if (.flags.no_run // false) then (.subcommand|IN("test","bench")) else true end) and
        (if .subcommand=="run" then (.workspace!=true and ((.targets // [])|length)<=1 and all(.targets[]?; .kind|IN("bin","example"))) else true end) and
        (if ((.args // [])|length)>0 then (.subcommand|IN("test","bench","run","clippy")) else true end);
      if type!="object" then error("focused contract must be an object")
      elif .kind=="none" and only(["kind"]) then .
      elif .kind=="custom" and only(["kind","command"]) and (.command|string) and (.command|test("^\\s*(:\\s*)?$")|not) then .
      elif .kind=="cargo" and only(["kind","commands"]) and
         (.commands|type=="array" and length>0 and all(.[];command)) then .
      else error("invalid focused contract") end
    ' <<<"$1"
}
focus_require() {
    local contract=$1
    focus_schema "$contract" >/dev/null || die "invalid focused validation contract"
    if [[ -f "$state/issues.json" && $(jq -r .kind <<<"$contract") == none ]]; then
        die "issue submission requires a focused regression gate"
    fi
}
focus_cargo() (
    local mode=$1 command=$2 manifest root metadata package kind name value workspace
    local -a argv selectors features args
    root=$(pwd -P)
    manifest=$(jq -er .manifest <<<"$command")
    valid_repo_path "$manifest"
    manifest=$(realpath -e -- "$manifest") || die "focused Cargo manifest not found"
    [[ "$manifest" == "$root/"* && "${manifest##*/}" == Cargo.toml ]] || die "focused manifest must be inside the candidate"
    package=$(jq -r '.package // ""' <<<"$command")
    argv=(cargo "+$nightly" "$(jq -er .subcommand <<<"$command")" --locked --manifest-path "$manifest")
    if [[ -n "$package" ]]; then argv+=(--package "$package"); fi
    workspace=$(jq -r '.workspace // false' <<<"$command")
    if [[ "$workspace" == true ]]; then argv+=(--workspace); fi
    mapfile -t selectors < <(jq -c '.targets // [] | .[]' <<<"$command")
    if [[ "$mode" == preflight ]]; then
        metadata=$(cargo "+$nightly" metadata --locked --no-deps --format-version 1 --manifest-path "$manifest") || die "focused Cargo metadata failed"
        if [[ -n "$package" ]]; then
            jq -e --arg p "$package" '
                .workspace_members as $members |
                [.packages[]|select(.name==$p and (.id as $id | $members|index($id)!=null))]|length==1
            ' <<<"$metadata" >/dev/null || die "focused package missing or ambiguous: $package"
        fi
    fi
    for value in "${selectors[@]}"; do
        kind=$(jq -er .kind <<<"$value")
        name=$(jq -r '.name // ""' <<<"$value")
        if [[ "$mode" == preflight ]]; then
            jq -e --arg p "$package" --arg k "$kind" --arg n "$name" --argjson workspace "$workspace" '
                def matches($kind):
                   if $kind=="lib" then any(.kind[]; IN("lib","rlib","dylib","cdylib","staticlib","proc-macro"))
                   elif $kind=="all-targets" then true
                   elif $kind=="bins" then (.kind|index("bin")!=null)
                   elif $kind=="tests" then (.test==true or (.kind|index("test")!=null))
                   elif $kind=="examples" then (.kind|index("example")!=null)
                   elif $kind=="benches" then (.bench==true or (.kind|index("bench")!=null))
                   else (.kind|index($kind)!=null) end;
                (if $workspace then .workspace_members else .workspace_default_members end) as $members |
                any(.packages[] | select(if $p!="" then .name==$p else (.id as $id | $members|index($id)!=null) end) | .targets[];
                    matches($k) and ($n=="" or .name==$n))
            ' <<<"$metadata" >/dev/null || die "focused target missing: $package --$kind $name"
        fi
        argv+=("--$kind")
        if [[ -n "$name" ]]; then argv+=("$name"); fi
    done
    if [[ "$mode" == preflight ]]; then return; fi
    for kind in release all_features no_default_features offline no_run doc; do
        if [[ $(jq -r --arg k "$kind" '.flags[$k] // false' <<<"$command") == true ]]; then
            argv+=("--${kind//_/-}")
        fi
    done
    for kind in target profile; do
        value=$(jq -r --arg k "$kind" '.flags[$k] // ""' <<<"$command")
        if [[ -n "$value" ]]; then argv+=("--$kind" "$value"); fi
    done
    mapfile -d '' -t features < <(jq -j '.flags.features // [] | .[]+"\u0000"' <<<"$command")
    for value in "${features[@]}"; do argv+=(--features "$value"); done
    mapfile -d '' -t args < <(jq -j '.args // [] | .[]+"\u0000"' <<<"$command")
    if ((${#args[@]})); then argv+=(-- "${args[@]}"); fi
    "${argv[@]}"
)
focused_gate() (
    local mode=$1 contract=$2 command kind
    focus_require "$contract"
    kind=$(jq -r .kind <<<"$contract")
    case "$kind" in
        none) ;;
        custom)
            command=$(jq -er .command <<<"$contract")
            if [[ "$mode" == preflight ]]; then
                bash -n -c "$command"
            else
                bash -euo pipefail -c "$command"
            fi
            ;;
        cargo)
            local -a commands
            mapfile -t commands < <(jq -c '.commands[]' <<<"$contract")
            for command in "${commands[@]}"; do focus_cargo "$mode" "$command" || exit; done
            ;;
    esac
)
