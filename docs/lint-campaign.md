# Temporary parallel lint campaigns

Use this to coordinate parallel lint-debt or issue-driven implementation work.
Lint-debt campaigns use a temporary topic branch and a shared local checkout.
Issue-driven campaigns can target the default branch directly: the serial
validator merges focused, tested changes; hosted CI is the only global policy
gate. This permits independent work to proceed while main has unrelated debt.

## Start once

Requirements: Bash, Git, jq, flock (Linux), uv, the installed nightly
Rust tools, and the existing managed sccache wrapper. All participating agents
must use the same Git common directory on the same host and the same
rust-skills2 revision. The tool is not a distributed lease service for separate
clones. Keep that pinned rust-skills2 checkout available throughout a campaign.
Do not use a moving toolchain or modify compiler flags during a campaign.

For a long-lived campaign, provision a dedicated Rustup home with its
`toolchains/nightly-<host>` alias pointing to the installed dated nightly.
Do not point these aliases at the host's moving toolchains. Keep the
installation available until the campaign is finished. Initialize with
`LINT_CAMPAIGN_RUSTUP_HOME=/absolute/path/to/pinned-rustup`; the campaign
persists that home and exports it for workers, validation and focused tests.

For configuration changes, pause the campaign with the state's
`migrating` marker, stop the sole validator and let active worker commands
finish. Run `lint_campaign.sh migrate STATE SPECIFICATION.json` from the
new, clean policy checkout. The specification is explicit:

```json
{
  "nightly": "nightly-2026-12-03",
  "rustup_home": "/absolute/path/to/pinned-rustup",
  "smoke": {"kind": "provider", "repository": "/absolute/ci-workflows"},
  "focused": {
    "000000238": {
      "kind": "cargo",
      "commands": [{"manifest":"Cargo.toml","subcommand":"test","package":"example","targets":[{"kind":"test","name":"regression"}]}]
    }
  }
}
```

The native target pin and installed compiler must agree. The provider
is resolved from the protected policy's exact pin; the canonical provider
plan is checked before resuming the queue. For a genuinely custom smoke
use `{"kind":"custom","command":"..."}`, retaining the documented three
positional arguments. Every unresolved legacy focused shell string needs an
explicit replacement; existing typed contracts are retained unless replaced.
A custom focused replacement is `{"kind":"custom","command":"..."}`.
Published records remain immutable. Failed jobs stay failed.

The migration takes an exclusive configuration lease and journals old/new
records in `STATE/migrations/`. Incompatible inventory snapshots are
archived. If interrupted after preparation, leave the pause marker in place
and rerun the identical specification with the same policy revision; the
journal resumes without changing source identities or losing failure history.
If the new configuration cannot be applied, use `migrate STATE --rollback`
to restore the old configuration, queue records, coordinator metadata and
archived inventory without losing the journal. Rollback retains the pause
so a corrected specification can be prepared. Only a completed migration
clears the pause. Restart the validator afterward.

From the **target repository**, with a published temporary branch:

```bash
tool=/absolute/path/to/rust-skills2/scripts/lint_campaign.sh
state=/absolute/external/build/lint-campaign
worktrees=/absolute/projects/repo-lint-campaign
# Both named directories must be new, disjoint, and outside any worktree.
# Match the target's actual strict-rust workflow input if it opts in:
export RUST_SKILLS2_ALLOW_TEST_PANICS=true
# RUSTC_WRAPPER already points at the managed cache; never start another.
"$tool" init "$state" chore/strict-cleanup "$worktrees" \
  'cargo +nightly test --locked --lib'
```

The last argument is a required shared regression command for every
publication (defaults to full workspace tests). Choose a sufficiently
representative, affordable command; require additional focused/reference
tests for sensitive changes. The tool pins the compiler versions, policy
revision, test panic default, target and initial Git revision. Special
workspace package overrides are resolved by the normal rust-skills2 resolver.

Inventory uses the explicit diagnostic-only `scripts/strict_clippy.sh
--inventory` entry point. It shares the canonical lint list, Clippy
configuration, package/workspace test exemptions and Cargo selection rules.
Style and other inherited strict debt are reported as warnings so compilation
can continue into later targets; correctness, suspicious, performance and
unsafe-operation failures remain fatal, plus explicit suspicious-operation
grouping. The ordinary no-argument strict gate is unchanged and required at
finish. Neither the production CI workflow nor its required checks are
temporarily relaxed.

## Any number of workers

Each worker chooses a distinct ID, for example `agent-1`.

```bash
"$tool" claim "$state" agent-1 20 src/ 4
```

This assigns up to four files and approximately twenty current diagnostics.
A single file with more findings is exclusively assigned rather than partitioned
by line; altering its definitions in two worktrees is unsafe. The returned JSON
includes the worktree, topic branch and exact claimed paths, followed by
current diagnostics. An optional path prefix lets a specialist focus on a
subsystem. The state registry uses short flock critical sections for claims,
not a global build lock. Inventories are cached by commit and deduplicated by
primary source location, lint code and diagnostic message.

Claims expire after 15 minutes without worker activity. Campaign commands that
use the claim renew its lease; direct worktree and linked Git metadata edits
also count as activity. Use `heartbeat STATE WORKER` during read-only
investigation (at least every 10 minutes). For long foreground builds or
tests, use `worker-run STATE WORKER COMMAND...` instead: it starts in the
claimed worktree, retains the same exclusive worker lock until completion,
preserves command arguments and exit status, and renews the claim on exit.
Commands may change directory to a separate build tree. Supply the normal
managed compiler/cache configuration and keep logs and artifacts in the
appropriate external build directory. Do not daemonize or invoke another
campaign command for the same worker inside this runner: the worker lock
is intentionally held and inherited by its child processes. Active
campaign commands holding the worker lock are not expired. The validator and
claim/status commands sweep expired claims; queued submissions do not expire.
Expired reservations become available again, but their JSON records remain in
`STATE/expired` and their worktrees and Git refs are preserved. A new claim may
return a different worktree path; never assume it from the worker ID.
An expired claim cannot publish; obtain a new claim before resuming work,
and inspect/cherry-pick or copy any needed edits from the archived worktree.

Work inside the returned worktree. Fix the root cause, preserve project
semantics, add regression tests when appropriate and commit. If a change
legitimately needs another exact Rust file (including a test or a new module),
claim it **before** changing it:

```bash
"$tool" extend "$state" agent-1 src/shared_helper.rs tests/regression.rs
"$tool" checkpoint "$state" agent-1  # optional: save committed work remotely
"$tool" publish "$state" agent-1 --cargo '[{"manifest":"Cargo.toml","subcommand":"test","package":"example","targets":[{"kind":"test","name":"regression"}]}]'
```

Publication is now **submission**, not synchronous validation. It checks
the clean commit and file scope, creates a durable queue checkpoint ref,
transfers the file reservation to the queue, and removes the editor
worktree. The same worker ID is immediately free to claim another set.
Cargo focus selections are checked against the exact worker source with
`cargo metadata --locked --no-deps`, then against the merged candidate
before shared smoke. No compilation runs at enqueue. Use a package name for
named targets; it is not inferred from a test name. A Cargo selection is an
array of invocations with `manifest`, `subcommand`, optional `package` or
`workspace`, `targets`, typed `flags` (release, profile, target, features,
all_features, no_default_features, offline, no_run, doc) and trailing
`args`. Cargo always uses the campaign compiler and locked dependencies.
Use `--custom COMMAND` for genuine non-Cargo or composite checks; those
are explicit shell contracts, not parsed Cargo commands. Do not wait for
the submitted job.

Start exactly one long-lived validator on the shared host. Queue serialization
does not serialize compilation: the campaign defaults to 32 Cargo jobs
and clamps inherited positive job counts below 16 to 16. Do not add lower
explicit job-count overrides to focused commands. The existing managed
sccache and distributed worker configuration remain in use.

```bash
"$tool" serve "$state"
```

Run it as a managed user service for unattended campaigns, with the managed
sccache wrapper, Cargo configuration and any project reference tools in
its environment. For finite manual processing, use
`"$tool" drain "$state"`; both commands share the same exclusive
validator lock.

## Coordinate multiple issue campaigns

For independent repositories sharing producer/consumer contracts, place a
coordinator registry outside all worktrees. Associate each initialized issue
campaign with the same registry:

```bash
"$tool" coordinate /absolute/build/producer-campaign /absolute/build/coordinator/registry.json
"$tool" coordinate /absolute/build/consumer-campaign /absolute/build/coordinator/registry.json
"$tool" queue-plan /absolute/build/producer-campaign
```

The registry has this shape (other coordinator metadata is allowed):

```json
{
  "repositories": {
    "producer": {"state": "/absolute/build/producer-campaign"},
    "consumer": {"state": "/absolute/build/consumer-campaign"}
  },
  "external_gates": [
    {"issue": "consumer#23", "requires": ["producer#17"]}
  ],
  "validation_priority": ["producer#17"]
}
```

Each state is a distinct canonical absolute path to a live issue campaign.
Names identify issue namespaces, not Git remotes. Gate targets and prerequisites
must exist in the registered manifests. Repeated gates for an issue are
combined. The registry is authoritative for **publication** dependencies;
claiming and independently qualifying source or consumer work can proceed
before these gates are satisfied. Local issue dependencies still govern claims.

Keep the registry and issue manifests on the same host as the validators.
Coordinator writers must hold an exclusive flock on `registry.lock` beside
the registry while amending related manifests and atomically replacing the
registry. Selection reads one registry document and atomic receipt/manifest
snapshots without holding that lock while acquiring claims. Before target
push, the validator takes the shared registry lock and rechecks every
publication prerequisite against current receipts. It holds that lock only
through push, never during compilation or regression testing. A newly added
unmet prerequisite leaves the candidate pending rather than publishing or
classifying it as a source failure.

The queue plan shows each pending, running, staging or failed job, its exact
missing prerequisites and its number of distinct unfinished transitive
dependants across all registered repositories. Each repository retains its
own serial validator. Eligible interrupted jobs are retried first; other
eligible jobs rank by explicit coordinator priority, effective task priority, impact, then FIFO.
The optional ordered `validation_priority` list names distinct known issue
references, for example a validation-infrastructure improvement whose value
is not reflected by the numerical dependency graph. A pending job receives
the first matching priority if it is that unfinished issue or one of its
actual unfinished transitive prerequisites. The plan reports the one-based
rank and nominated target in `validation_priority` (null when unranked).
Priority never creates dependency edges, admits a blocked job, revokes a
publication, interrupts a running validation, or changes the shared/focused
gates. Published nominations no longer affect ordering. The same nomination and inheritance rank is used for automatic worker claims (external gates still only restrict publication). Edit the registry
under its normal exclusive lock; leave the list empty or omit it when no
explicit acceleration is needed. Unknown references or unavailable
state fail closed. Unresolved dependency cycles and their blocked descendants
are listed separately; unrelated eligible jobs still run. Historical published
receipts satisfy prerequisites even if later coordination links make their
historical order inconsistent; the plan reports these separately.

For an existing campaign, stop its validator and pause new worker commands
using the documented migration procedure. Upgrade to the same clean policy
revision on all participating campaigns, associate their states, inspect
`queue-plan` for unexpected prerequisites or cycles, then restart the
validators. Do not edit a loaded policy script underneath a serving validator.
Association does not change claims, queued source revisions, toolchain,
focused commands or the CI gate.

The validator processes jobs in a dedicated reusable detached worktree.
Within one candidate's transaction, all Cargo invocations share an explicit
campaign-owned target/build directory (Cargo's supported build-dir override).
This preserves fingerprints, test binaries and dependency artifacts across
nightly inventory, smoke and focused commands, without
disabling the host's ephemeral mode globally or bypassing managed sccache.
Within one locked queue drain, successful adjacent candidates may reuse only the
Cargo target (up to 12 GiB allocated). Every candidate still runs its own gate;
non-target scratch is discarded after each transaction, and a failed transaction,
idle queue or new drain clears the entire build directory.
Diagnostic logs and inventory receipts remain in STATE. Disposable baseline
and final-validation directories use the same build-dir setup and cleanup.
Stage timings are recorded in the existing gate logs. Configuration
migration preserves original unresolved queue records in its journal.
Never infer or rewrite an arbitrary shell command into a Cargo selector.
New structured Cargo submissions always use the campaign compiler.
Issue campaigns immediately validate one ready submission at a time in
dependency-priority order. The merged candidate is scope-audited and
runs the configured shared and focused checks against the current target.
The validator rechecks publication prerequisites under the coordinator
lock before publishing that candidate. A failing submission retains
its source and diagnostics without delaying unrelated eligible work.
Interrupted jobs are retried individually, checking remote ancestry first.
Transaction-owned Cargo output is cleaned normally.

Lint-only jobs are FIFO. Issue-mode pending jobs are ranked by the number
of distinct unfinished transitive dependants, with FIFO ties. An interrupted
running job is retried first; an active validation is never preempted.
Priorities are recomputed from the live dependency graph and published
receipts at each job boundary, so recovering a key prerequisite does not
send it to the back of an unrelated queue. A submitted issue with unmet
publication prerequisites remains queued, including an interrupted job.
Published receipts are terminal, not retroactively invalidated by a later
coordination link. It incorporates the latest target, reuses the accepted tip's
cached lint inventory, scans the exact candidate once, checks scope and
lint delta, and runs the authoritative nightly formatting/Clippy/source-policy
inventory followed by nightly shared and focused regressions. No duplicate
compiler or source-policy pass. It alone pushes accepted candidates
directly to the target. There is no designated integration agent, no
competing validation loop, and no per-worker revalidation on each merge.
A non-campaign external target update may cause a non-fast-forward push
failure; the candidate is retained for recovery rather than force-pushed.

Queue reservations remain disjoint from all editor reservations, including
failed submissions. Each job has an immutable source checkpoint and a
persistent status: staging, pending, running, published, failed, or
recovered. Failed validation never stops subsequent jobs. Check results
between submissions, and recover a failed job into a free worker ID when ready:

```bash
"$tool" results "$state" agent-1
"$tool" recover "$state" 000000001 agent-1
```

Inspect the queue job log and referenced gate log, fix its retained source,
and submit again. A successful merge releases that job's reservations and
cleans up its checkpoint refs when they are ancestors of the accepted tip.
If the editor already has another claim, finish it first or recover using a
different free worker ID.

## Progress and recovery

```bash
"$tool" status "$state"
"$tool" release "$state" agent-1
"$tool" defer "$state" agent-2 'Needs coordinated change to another API'
"$tool" retry "$state" src/blocked.rs
```

Status uses the latest cached accepted inventory and shows file counts,
active claims, queued submissions and deferred files. Only the serial
validator refreshes a missing target inventory. Inactive claims expire as described above; explicit release/defer require
an unchanged or already published clean checkout.
Deferral is keyed to file content, so editing that file makes it eligible
again; `retry` clears the deferral explicitly. Deferral does not make the
strict gate pass. For interrupted work, resume the existing claim or publish
an intermediate checkpoint before making any intentional abandonment decision.
Never run ordinary editing on the target checkout while the campaign owns
the branch. An external merge is allowed only when coordinated with current
claims; a source-level merge conflict remains in the worker checkout for
explicit resolution.

Logs, inventories, review patches and durable claim information live under
the external state directory. No policy or automation file is added to the
target project. Nontracked or unlocated diagnostics are visible in the
inventory but cannot be automatically claimed as ordinary Rust files. Resolve
those explicitly. Keep the primary checkout untouched while workers publish;
when idle, fetch and fast-forward it to the target.

## Finish

When claims are released and the target is ready:

```bash
"$tool" finish "$state" 'cargo +nightly test --workspace --locked'
```

When the queue is empty, the final command excludes the validator and runs the real, normal strict CI gate and the complete
project regression command on a clean detached checkout of the current
remote tip. It rejects outstanding claims, failures or a changed target
revision. Include project goldens, reference checks and other required tests
in the final command. Successful completion unregisters the campaign while
retaining its evidence; normal PR review/CI then proceeds as usual. To abandon
an unfinished campaign, release all clean claims and use `stop STATE`; it
unregisters and archives evidence without representing the strict gate as passed.

Use `bash checks/test_lint_campaign.sh` with managed sccache to exercise the
real Git/Cargo fixture, exclusive serial validation, immediate reassignment
while an earlier job is running, queued-file reservations, stale-base merge,
no-progress and failed focused-check recovery, deferral, final strict
rejection and final successful completion.

## Issue queues after strict cleanup

The same validator can coordinate larger, dependency-ordered refactors
without requiring a lint count reduction. Initialize a fresh campaign only
after the lint campaign has finished and the target inventory is empty:

```bash
"$tool" init-issues "$state" "$target" "$worktrees" /absolute/issue-plan.json \
  'cargo +nightly test --workspace --locked'
"$tool" serve "$state"
```

The manifest is an ordered JSON array (dependencies must precede dependants).
Each task has a unique string issue number, title, dependencies and starting
scope. Exact repository-relative paths may include new files; directory
prefixes ending in / expand to tracked files at claim time.

```json
[
  {"id":"10","title":"Introduce checked handles","depends":[],"paths":["src/index.rs"]},
  {"id":"11","title":"Use checked handles in solver","depends":["10"],"paths":["src/solver/"]}
]
```

Workers use `issues STATE` to inspect readiness and `claim-issue STATE WORKER
[ISSUE_ID]` to take the highest-priority ready task or an explicitly requested ready task.
Only successfully published prerequisites unblock dependants. Issue IDs
are exclusive, but file scopes may overlap; the scheduler prefers ready work
without overlap within the same effective priority, then greater unfinished
dependency impact. Each issue may set an integer `priority` from 0 (highest)
to 1000 (lowest), default 100. An unfinished prerequisite inherits the
highest urgency (minimum number) of its unfinished transitive dependants,
including coordinated repositories. Explicit registry nominations outrank
numeric priorities. `issues` and `queue-plan` report the configured
`task_priority`, inherited `effective_priority`, and nomination rank.
Priority never bypasses dependencies, changes scope, or preempts validation. Extend a claim before
editing additional files to retain scope auditing. The
same publish/results/recover protocol applies; issue submissions require a
focused regression command. Give the issue's acceptance evidence in the
commits and link the accepted revision on GitHub after publication. A
published receipt means the declared work passed the gates, not that the
tool independently judged the entire issue's design complete. Do not close
a GitHub issue merely because a partial implementation passed.

On a topic branch, accepted issue revisions must keep the strict inventory
empty and run shared and focused gates. On main, the validator preflights the focused selection and runs the shared
smoke gate followed by the focused gate on the exact merged candidate; it
does not run a separate historical Clippy inventory. The actual hosted CI workflow owns the
current strict policy and full regression suite; repair failures on main.
Finish refuses
while any task remains neither published nor explicitly retired. Use `amend-issues STATE MANIFEST` to add tasks or revise unstarted tasks.
All existing IDs and started task execution definitions are retained, the DAG is
validated, and manifest snapshots are preserved. A started task with a missing
or empty closure URL may be enriched with the exact GitHub URL for its numeric
issue ID and configured origin repository. This is explicit closure metadata;
changing an existing closure URL or any other started task field is rejected, except priority metadata which may be changed live without altering execution definitions or claims.
Use `retire-issue STATE ISSUE_ID REASON` for obsolete unclaimed work with no unfinished dependants. Retirement cancels queued/failed submissions without fabricating a publication receipt, preserves checkpoints for archival, and does not satisfy dependencies. Close the external issue as not planned separately. Use `reconcile STATE` after enrichment to retry closure of published issues. Merge conflicts are recorded with their
paths and target revision. `recover` merges the latest target into the recovered
worker checkout, leaving conflicts for the worker to resolve and commit.
Publication still checks the exact merged candidate. Lint mode remains file-exclusive.

## Direct-main lifecycle

Use `retarget STATE main` after pausing and integrating all previous target
history; this preserves claims, queue jobs and identity. `reconcile STATE`
closes published issues whose accepted revisions are reachable from main and
collects obsolete refs. `gc STATE` preserves divergent checkpoints in one
archive ref before removing stale branches. Neither archive nor previous topic
branches are integration targets. Keep non-force pushes and branch-deletion
protections where the GitHub plan permits them.

## Physical hardware leases

A coordinator registry may declare `"hardware_devices":["Wave7","Wyse"]`.
All campaigns associated with that registry directory share a single physical
inventory. Device names identify exclusive hardware, not worktree ownership.
An active issue worker requests the exact devices it needs, atomically:

```bash
receipt=$("$tool" hardware-acquire "$state" agent-1 30 'DMA drain qualification' Wave7)
"$tool" hardware-status "$state"
"$tool" hardware-run "$state" agent-1 "$receipt" ./scripts/physical-test.sh "$receipt"
# Restore the hardware and verify wired management/stock state as appropriate.
"$tool" hardware-release "$state" agent-1 "$receipt"
```

A multi-device request succeeds completely or not at all. The returned absolute
receipt path is authoritative; pass it directly to the test harness, not a copy.
The receipt includes the issue, worker, campaign, scope, devices, start and
expiry. Use `hardware-run` for operations: it holds the per-lease operation lock
until the command exits. Independent devices can be tested concurrently.
Renew between operations with `hardware-renew STATE WORKER RECEIPT MINUTES`
(1–30 minutes). A running operation cannot be renewed or released.

A busy acquisition queues the exact requested device set for ten minutes.
Retry the same request before that deadline to keep its original FIFO
position; a different device set starts a new request. The allocator
uses the current dependency-inherited issue priority (lower is better),
then FIFO among equal-priority overlapping requests. Disjoint requests
can proceed independently. Pending requests are bound to the exact
editor claim, and are discarded on expiry or claim replacement.
Inspect them with `hardware-waiting STATE`; abandon a request with
`hardware-cancel STATE WORKER`. A successful acquisition removes its
request. Active leases are never revoked early. Renewal cannot overtake
an overlapping request of equal or higher priority, so leave sufficient
time to restore the device before the current lease expires.

When a test can leave hardware unsafe after an interrupted command, establish
an explicit persistent hold before exposure:

```bash
"$tool" hardware-hold "$state" agent-1 "$receipt" 'DMA ownership retained' Wave7
# Run the experiment, obtain independent recovery evidence, then:
"$tool" hardware-unhold "$state" agent-1 "$receipt" 'cold power and stock receipt: /path/to/evidence' Wave7
"$tool" hardware-release "$state" agent-1 "$receipt"
```

Holds survive lease expiry, release, and replacement of the issue's worker.
Only that campaign and issue may acquire held devices. Recovery still requires
an exclusive active lease and operation lock. Other requests overlapping a
held device are discarded, not allowed to delay recovery; unrelated devices
remain available. The hold and its explicit recovery evidence are retained in
the coordinator's hardware-leases/holds.json. The scheduler records the
operator's evidence; it does not certify physical recovery. Publication of
the owning issue and campaign completion require all its holds cleared.
Use hardware-status to inspect persistent holds (status held, expiry null)
alongside active operation leases. Holding a device is never a substitute for
a bounded lease when operating it.

An expired hardware lease automatically frees devices without a persistent hold. A timed operation
is terminated at expiry (with a five-second forced-kill grace period); the
operation lock prevents overlapping access while it exits. Expired receipts
cannot be renewed or reused: acquire a new lease. Restore hardware when
practical before releasing it; a new owner should inspect the actual device
state. The scheduler is a cooperative single-host allocator, not a remote
SSH access-control boundary. Release marks the original receipt revoked and
preserves it for audit; a subsequent allocation gets a new path.
Publishing/releasing a claim or stopping/finishing its campaign requires
its active hardware reservations to be released. Ordinary software claims and
the serial validator are not blocked by hardware operations.
