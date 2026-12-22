#!/usr/bin/env bash
# Real Git lifecycle regression: no compiler build or mock remote needed.
set -euo pipefail
SKILLS=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tool="$SKILLS/scripts/lint_campaign.sh"
tmp=$(mktemp -d "${LINT_CAMPAIGN_TEST_ROOT:-${RUNNER_TEMP:-/tmp}}/lint-campaign-main.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
repo="$tmp/repo"; state="$tmp/state"
git init --quiet --bare -b campaign "$tmp/origin.git"
git init --quiet -b campaign "$repo"
git -C "$repo" config user.name 'Campaign test'
git -C "$repo" config user.email 'campaign@example.invalid'
git -C "$repo" remote add origin "$tmp/origin.git"
printf 'initial\n' > "$repo/README.md"
git -C "$repo" add README.md
git -C "$repo" commit -qm initial
git -C "$repo" push -q origin campaign
printf '[{"id":"1","title":"Test","depends":[],"paths":["README.md"]}]\n' > "$tmp/issues.json"
# A custom smoke fixture emulates the provider's successful receipt. Verify
# the exact merged candidate and ensure focused tests inherit its flags.
cat >"$tmp/shared-gate.sh" <<'GATE'
#!/usr/bin/env bash
set -euo pipefail
here=$(dirname -- "$0")
[[ "$1" == "$(git rev-parse HEAD^1)" && "$2" == main && -f README.md && ! -f "$here/block-shared" ]]
head=$(git rev-parse HEAD)
if [[ -f "$here/bad-context" ]]; then head=$1; fi
jq -cn --arg base "$1" --arg head "$head" --arg branch "$2" \
    --arg compiler "$RUSTUP_TOOLCHAIN" --arg target "$CARGO_TARGET_DIR" --arg build "$CARGO_BUILD_BUILD_DIR" '
    {base:$base,head:$head,branch:$branch,compiler:$compiler,
     rustflags_env:{"CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS":"-C target-cpu=x86-64-v2"},target_dir:$target,build_dir:$build}
' >"$3"
GATE
(cd "$repo"; bash "$tool" init-issues "$state" campaign "$tmp/worktrees" "$tmp/issues.json" \
    "bash '$tmp/shared-gate.sh' \"\$1\" \"\$2\" \"\$3\"")
run() { bash "$tool" "$1" "$state" "${@:2}"; }
id=$(jq -er .id "$state/config.json")
old_registry=$(jq -er .registry "$state/config.json")
# Extend an issue beyond its manifest, then expire the editor and reclaim
# the same issue under a new worker. The original source must checkpoint
# without manually reconstructing its authorized paths.
run claim-issue previous 1 >/dev/null
run extend previous 'new source.txt' >/dev/null
printf "worker change\n" >> "$tmp/worktrees/previous/README.md"
printf "recovered source\n" > "$tmp/worktrees/previous/new source.txt"
git -C "$tmp/worktrees/previous" add .
git -C "$tmp/worktrees/previous" commit -qm worker
run checkpoint previous
previous=$(git -C "$tmp/worktrees/previous" rev-parse HEAD)
(
    source "$SKILLS/scripts/lint_campaign_queue.sh"
    source "$SKILLS/scripts/lint_campaign_leases.sh"
    say() { printf '%s\n' "$*" >&2; }
    exec {claim_lock}>"$state/claims.lock"
    flock -x "$claim_lock"
    expire_claims "$(( $(date +%s) + 1800 ))"
)
[[ ! -e "$state/claims/previous.json" ]]
run claim-issue active 1 >/dev/null
active=$(jq -er .branch "$state/claims/active.json")
git -C "$tmp/worktrees/active" cherry-pick "$previous"
run checkpoint active
[[ $(git -C "$tmp/worktrees/active" show 'HEAD:new source.txt') == "recovered source" ]]
# An actual foreground command outside the worktree must protect the
# original claim even when the editor, metadata and source are idle.
mkfifo "$tmp/runner-ready" "$tmp/runner-release"
mkdir "$tmp/external-build"
cat >"$tmp/runner-fixture.sh" <<'RUNNER'
    set -eu
    [[ "$PWD" == "$1" && "$2" == "argument with spaces" ]]
    cd "$3"
    printf "%s\n" "$PWD" >"$4"
    IFS= read -r signal <"$5"
    [[ "$signal" == release ]]
    exit 37
RUNNER
run worker-run active bash "$tmp/runner-fixture.sh" "$tmp/worktrees/active" "argument with spaces" "$tmp/external-build" \
    "$tmp/runner-ready" "$tmp/runner-release" &
runner=$!
[[ $(timeout 30s cat "$tmp/runner-ready") == "$tmp/external-build" ]]
touch -d '30 minutes ago' "$state/claims/active.json"
(
    source "$SKILLS/scripts/lint_campaign_queue.sh"
    source "$SKILLS/scripts/lint_campaign_leases.sh"
    say() { printf '%s\n' "$*" >&2; }
    exec {claim_lock}>"$state/claims.lock"
    flock -x "$claim_lock"
    expire_claims "$(( $(date +%s) + 1800 ))"
)
[[ -f "$state/claims/active.json" && -d "$tmp/worktrees/active" ]]
if run heartbeat active; then echo "competing worker command accepted" >&2; exit 1; fi
if run worker-run active true; then echo "competing runner accepted" >&2; exit 1; fi
if run claim-issue duplicate 1; then echo "running claim reassigned" >&2; exit 1; fi
timeout 30s tee "$tmp/runner-release" <<<release >/dev/null
runner_rc=0
wait "$runner" || runner_rc=$?
[[ "$runner_rc" == 37 ]]
[[ $(stat -c %Y "$state/claims/active.json") -ge $(( $(date +%s) - 30 )) ]]
run worker-run active true
if run worker-run nonexistent true; then echo "unclaimed runner accepted" >&2; exit 1; fi
if run worker-run active; then echo "missing command accepted" >&2; exit 1; fi
base=$(git -C "$repo" rev-parse HEAD)
arch="lint-campaign/${id:0:12}/abandoned"
merged="lint-campaign/${id:0:12}/merged"
sha=$(printf 'abandoned alternative\n' | git -C "$repo" commit-tree "$base^{tree}" -p "$base")
git -C "$repo" push -q origin "$sha:refs/heads/$arch" "$base:refs/heads/$merged" "$base:refs/heads/main"
git --git-dir="$tmp/origin.git" symbolic-ref HEAD refs/heads/main
touch "$state/migrating"
run retarget main
[[ $(jq -er .id "$state/config.json") == "$id" ]]
[[ ! -e "$old_registry" && -e $(jq -er .registry "$state/config.json") ]]
[[ $(jq -er .target "$state/config.json") == main ]]
[[ $(jq -er .branch "$state/claims/active.json") == "$active" ]]
run status >/dev/null
run gc campaign
refs=$(git -C "$repo" ls-remote --heads origin)
for removed in "$arch" "$merged" campaign; do
    if [[ $'\n'"$refs"$'\n' == *$'\t'"refs/heads/$removed"$'\n'* ]]; then echo "obsolete ref survived: $removed" >&2; exit 1; fi
done
[[ $'\n'"$refs"$'\n' == *$'\t'"refs/heads/$active"$'\n'* ]]
archive=$(git -C "$repo" rev-parse origin/archive/campaign-checkpoints)
git -C "$repo" merge-base --is-ancestor "$sha" "$archive"
manifest=$(git -C "$repo" show "$archive:checkpoints.tsv")
[[ $'\n'"$manifest"$'\n' == *$'\t'"$arch"$'\n'* ]]
run gc
[[ $(git -C "$repo" rev-parse origin/archive/campaign-checkpoints) == "$archive" ]]
# An expired linked worktree can have a dangling symbolic HEAD after
# an out-of-band branch deletion. Clean archived worktrees are removable;
# dirty or unarchived worktrees must survive without blocking later sweeps.
mkdir -p "$state/expired"
unique=$(printf 'unarchived checkpoint\n' | git -C "$repo" commit-tree "$base^{tree}" -p "$base")
for scenario in clean dirty unarchived; do
    dangling="lint-campaign/${id:0:12}/dangling-$scenario"
    path="$tmp/worktrees/dangling-$scenario"
    revision=$sha
    if [[ "$scenario" == unarchived ]]; then revision=$unique; fi
    git -C "$repo" worktree add -q -b "$dangling" "$path" "$revision"
    if [[ "$scenario" == dirty ]]; then printf 'uncommitted\n' >> "$path/README.md"; fi
    git -C "$repo" update-ref -d "refs/heads/$dangling" "$revision"
    jq -n --arg branch "$dangling" --arg worktree "$path" '{branch:$branch,worktree:$worktree}' > "$state/expired/dangling-$scenario.json"
done
run gc
[[ ! -e "$tmp/worktrees/dangling-clean" ]]
[[ -d "$tmp/worktrees/dangling-dirty" && -d "$tmp/worktrees/dangling-unarchived" ]]
[[ $(git -C "$repo" rev-parse origin/archive/campaign-checkpoints) == "$archive" ]]
! git -C "$repo" show-ref --verify --quiet "refs/heads/lint-campaign/${id:0:12}/dangling-dirty"
! git -C "$repo" show-ref --verify --quiet "refs/heads/lint-campaign/${id:0:12}/dangling-unarchived"
# A direct-main issue must pass both its repository-wide gate and focused
# evidence. Failure of either must retain the submission.
# Collection must also run before a busy queue's next validation, not
# only after the queue is empty. The running submission stays protected.
busy="lint-campaign/${id:0:12}/busy-abandoned"
git -C "$repo" push -q origin "$sha:refs/heads/$busy"
rm -f -- "$state/lifecycle-last"
NGSPICE_BIN="$tmp/oracle-first" run publish active --custom "test \"\$CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS\" = '-C target-cpu=x86-64-v2' && test -z \"\$(git ls-remote --heads origin refs/heads/$busy)\" && touch \"$tmp/collected-before-validation\"; false"
run drain
[[ -f "$tmp/collected-before-validation" ]]
[[ $(jq -er .status "$state/queue/000000001.json") == failed ]]
[[ -n $(git -C "$repo" ls-remote --heads origin "refs/heads/$active") ]]
run recover 000000001 active
[[ $(jq -er .oracle "$state/claims/active.json") == "$tmp/oracle-first" ]]
touch "$tmp/block-shared"
unset NGSPICE_BIN
run publish active --custom 'test -f README.md'
[[ $(jq -er .oracle "$state/queue/000000002.json") == "$tmp/oracle-first" ]]
run drain
[[ $(jq -er .status "$state/queue/000000002.json") == failed ]]
[[ $(git -C "$repo" show origin/main:README.md) == initial ]]
rm "$tmp/block-shared"
run recover 000000002 active
touch "$tmp/bad-context"
NGSPICE_BIN="$tmp/oracle-replacement" run publish active --custom "touch '$tmp/unqualified-focused'"
[[ $(jq -er .oracle "$state/queue/000000003.json") == "$tmp/oracle-replacement" ]]
run drain
[[ $(jq -er .status "$state/queue/000000003.json") == failed ]]
[[ ! -e "$tmp/unqualified-focused" ]]
[[ $(git -C "$repo" show origin/main:README.md) == initial ]]
rm "$tmp/bad-context"
run recover 000000003 active
run publish active --custom 'test "$CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS" = "-C target-cpu=x86-64-v2" && test -f README.md'" && test \"\$NGSPICE_BIN\" = '$tmp/oracle-replacement'"
[[ $(jq -er .oracle "$state/queue/000000004.json") == "$tmp/oracle-replacement" ]]
# Simulate an out-of-band invalid manifest: preserve the pending queue and
# report failure from a one-shot drain. A serving validator must retry.
cp "$state/issues.json" "$tmp/valid-manifest.json"
jq '.[0].depends = ["999"]' "$state/issues.json" > "$state/issues.json.tmp"
mv "$state/issues.json.tmp" "$state/issues.json"
if run drain > "$tmp/drain.log" 2>&1; then
    echo 'invalid manifest unexpectedly drained' >&2; exit 1
fi
grep -q 'cannot schedule validation' "$tmp/drain.log"
[[ $(jq -er .status "$state/queue/000000004.json") == pending ]]
mkdir "$tmp/caller"
(cd "$tmp/caller"; run serve) > "$tmp/serve.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
for _ in {1..100}; do
    if grep -q 'cannot schedule validation' "$tmp/serve.log"; then break; fi
    kill -0 "$server"
    sleep 0.1
done
grep -q 'cannot schedule validation' "$tmp/serve.log"
rmdir "$tmp/caller"
mv "$tmp/valid-manifest.json" "$state/issues.json"
for _ in {1..200}; do
    if [[ $(jq -er .status "$state/queue/000000004.json") == published ]]; then break; fi
    kill -0 "$server"
    sleep 0.1
done
touch "$state/migrating"
wait "$server"
trap 'rm -rf -- "$tmp"' EXIT
[[ $(jq -er .status "$state/queue/000000004.json") == published ]]
! grep -q 'error retrieving current directory' "$tmp/serve.log"
[[ $(git -C "$repo" show origin/main:README.md) == $'initial\nworker change' ]]
# The accepted task intentionally had no GitHub closure URL. An explicit
# canonical URL can be supplied later, but no execution definition or
# existing closure target may be changed. Use a configured GitHub origin
# only for metadata amendment; all Git publication above was to the real
# local bare repository, and no GitHub API calls are made by this test.
rm -f -- "$state/migrating"
jq '.[0].url="https://github.com/example/campaign/issues/1"' "$state/issues.json" > "$tmp/enriched.json"
if run amend-issues "$tmp/enriched.json"; then echo 'non-GitHub origin accepted closure URL' >&2; exit 1; fi
git -C "$repo" remote set-url origin https://github.com/example/campaign.git
for url in https://github.com/example/other/issues/1 https://github.com/example/campaign/issues/2; do
    jq --arg url "$url" '.[0].url=$url' "$state/issues.json" > "$tmp/invalid.json"
    if run amend-issues "$tmp/invalid.json"; then echo 'noncanonical closure URL accepted' >&2; exit 1; fi
done
jq '.[0].title="changed definition"' "$tmp/enriched.json" > "$tmp/invalid.json"
if run amend-issues "$tmp/invalid.json"; then echo 'closure enrichment changed execution definition' >&2; exit 1; fi
run amend-issues "$tmp/enriched.json"
run amend-issues "$tmp/enriched.json"
cmp "$tmp/enriched.json" "$state/issues.json"
for change in 'del(.[0].url)' '.[0].url="https://github.com/example/campaign/issues/2"'; do
    jq "$change" "$state/issues.json" > "$tmp/invalid.json"
    if run amend-issues "$tmp/invalid.json"; then echo 'existing closure URL changed' >&2; exit 1; fi
done
[[ $(jq -er .status "$state/queue/000000004.json") == published ]]
git -C "$repo" remote set-url origin "$tmp/origin.git"
printf 'Direct-main campaign lifecycle passed\n'
