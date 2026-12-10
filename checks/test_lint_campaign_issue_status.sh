#!/usr/bin/env bash
# Exact scope and status semantics independent of workspace size.
set -euo pipefail
SKILLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
state=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-issue-status.XXXXXX")
trap 'rm -rf -- "$state"' EXIT
source "$SKILLS/scripts/lint_campaign_issues.sh"
git_repo() {
    [[ "$*" == 'ls-tree -r --name-only -z tip' ]]
    printf '%s\0' 'dir/a' 'dir/sub/b' 'dir/weird [x]' 'dirish/x' 'another'
}
issue_claims() {
    printf '%s\n' '[{"issue":"2","files":["dir/a","dir/sub/b","dir/a"]}]'
}
queue_records() {
    cat <<'JSON'
[
  {"issue":"1","status":"published","files":["dir/a"]},
  {"issue":"6","status":"pending","files":["dir/weird [x]"]},
  {"issue":"7","status":"running","files":["another"]},
  {"issue":"8","status":"failed","files":["dirish/x","dir/a"]},
  {"issue":"9","status":"recovered","files":["future.rs"]}
]
JSON
}
cat >"$state/issues.json" <<'JSON'
[
  {"id":"1","depends":[],"paths":["dir/"]},
  {"id":"2","depends":[],"paths":["dir/sub/","dir/a"]},
  {"id":"3","depends":["2"],"paths":["dir/sub/b"]},
  {"id":"4","depends":["1"],"paths":["dir/","dir/sub/","future.rs","dir/a"]},
  {"id":"5","depends":[],"paths":["missing/"]},
  {"id":"6","depends":[],"paths":["dir/weird [x]"]},
  {"id":"7","depends":[],"paths":["another"]},
  {"id":"8","depends":[],"paths":["dirish/x"]},
  {"id":"9","depends":[],"paths":["future.rs"]}
]
JSON
mkdir "$state/expired"
cat > "$state/expired/previous.json" <<'JSON'
{"issue":"4","files":["new file","another historical path"]}
JSON
cat > "$state/expired/other.json" <<'JSON'
{"issue":"9","files":["other historical path"]}
JSON
issue_status tip | jq -e '
  map(.status) == ["published","claimed","blocked","ready","empty-scope","pending","running","failed","ready"] and
  .[2].waiting_for == ["2"] and
  .[3].files == ["another historical path","dir/a","dir/sub/b","dir/weird [x]","future.rs","new file"] and
  .[3].conflicts == ["dir/a","dir/sub/b","dir/weird [x]"] and
  .[3].waiting_for == [] and
  .[4].files == [] and
  .[8].files == ["future.rs","other historical path"] and
  .[8].conflicts == []
' >/dev/null
printf 'Issue scope and status tests passed.\n'
