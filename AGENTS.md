<!-- fleet-agents-pointer:begin -->
# ⚠️ FLEET RULES — LOAD ~/.agents/AGENTS.md FIRST

Before applying any rule in this file, load and follow `~/.agents/AGENTS.md`
— the fleet-level rules file every machine carries (synced from
`arrrrny/skills`, the single source of truth, by `sync-skills` inside
`kimi-code-update`, 3x/day). It owns the fleet-wide HARD RULES: the
skills-sync rule (every merge-PR task must check the repo's exposed skills —
create or update them on exported-behavior changes — and auto-PR them to
`arrrrny/skills`), the English-only response rule, the GitHub account
spelling (`arrrrny` = a + exactly 4 r's + ny), and the machine bootstrap
contract (`arrrrny/scripts` + `arrrrny/skills`). Future fleet-wide rule
changes are made ONCE in that file — never by editing every repo. Where this
file and the fleet file disagree, the fleet file wins unless this file is
MORE restrictive for this repo.
<!-- fleet-agents-pointer:end -->
# AI Agents Guide for Zuraffa

<!-- misfire-rule:begin -->
## ZURAFFA MISFIRE RULE (HARD, NON-NEGOTIABLE — HARDCODED TOP RULE)

**On ANY misfire (test failure, compilation error, runtime crash, unexpected output) related to zuraffa:**

1. **STOP IMMEDIATELY** on the first misfire.
2. **Report the issue** to zuraffa GitHub (`arrrrny/zuraffa`) with: the command that failed, expected vs actual output, and root cause.
3. **Continue with a workaround** to make the task pass (e.g., skip the failing test, use an alternative approach, or mock the failing component).
4. **Track the workaround rigidly** in the git-tracked `.workarounds/<slug>/workaround.md` folder (prefer `/skill:speckit-workaround-record`) with **why** (the misfire + root cause), **what** (exact files, lines, symbols, or skipped tests changed), the **opened GitHub issue link**, the **proper implementation plan**, and **exit criteria** — AND add an inline `WORKAROUND(<slug>): <issue-url> — .workarounds/<slug>/workaround.md` comment at every workaround site in the code.

**On ANY misfire related to the repo itself (not zuraffa):**

1. **STOP IMMEDIATELY** on the first misfire.
2. **Report the issue** to the repo's GitHub with full details.
3. **Continue with a workaround** to make the task pass.
4. **Track the workaround rigidly** in the git-tracked `.workarounds/<slug>/workaround.md` folder (prefer `/skill:speckit-workaround-record`) with **why**, **what**, the **opened GitHub issue link**, the **proper implementation plan**, and **exit criteria** — AND add an inline `WORKAROUND(<slug>): <issue-url> — .workarounds/<slug>/workaround.md` comment at every workaround site in the code.

When the upstream/tracking issue is resolved, remove the workaround and land the proper implementation with `/skill:workaround-whole <slug>`.

This rule takes precedence over all other rules. Never skip a misfire, rationalize it away, or leave an untracked workaround in code.
<!-- misfire-rule:end -->

<!-- pool-pr:begin -->
## The forklift pool owns the PR — never merge a pull request yourself

Every pull request in these repos is reviewed by the **forklift pool**
(`arrrrny/forklift` — the local PR-review pipeline). It mints three tasks, in
this order, and that chain is the only sanctioned way from "PR opened" to "PR
merged":

1. `PR review <repo>#<n>` — the automated review; it posts its actionable
   findings on the PR.
2. `Apply review fixes <repo>#<n>` — one fixes round, pushed onto the PR's
   branch.
3. `Merge PR <repo>#<n>` — the merge itself; the task refuses while reviewer
   findings are still unaddressed.

**Never merge or close a PR by hand, and never merge one because it "looks
finished".** A hand merge lands the code while findings are still open: the
pool's fixes task is then killed by its closed-PR guard — the dispatcher log
says `…#<n> is closed — cancelled, no agent started` — and every finding the
review posted is dropped with nobody to own it. That is not a review, it is a
race the pipeline cannot win.

**Wait for the pool, and read the pool for the state.** The three task rows are
the truth; the PR page is not:

```bash
# the pool's board — loopback, IPv4-only (never `localhost`)
curl -s http://127.0.0.1:8888/tasks \
  | jq -r '.[] | select(.title | test("PR review|Apply review fixes|Merge PR")) \
          | [.title, .status, .id] | @tsv'
```

One row per stage. `status` is one of `queued`, `running`, `done`, `failed`,
`needsInput`, `cancelled`, `paused`. The PR is done when the
`Merge PR <repo>#<n>` row reads `done`. A fixes row that reads `failed` or
`cancelled` means the PR was **not** reviewed-and-fixed: read the row's
`errorMessage`, fix the cause, and let the pipeline requeue it (relabelling a
failed task requeues it in the same call — `POST /tasks/<id>/label`).

**An agent can simply wait for the whole process** — poll the board above until
the `Merge PR` row is terminal. Everything else is the pool's job: it drives
the review, the fixes round and the merge.
<!-- pool-pr:end -->

<!-- dependency-rule:begin -->
## Waiting is a status: `locked`. Declare dependencies, never busy-wait

Some work cannot start until other work lands. The pool models that wait as a
**status**, not as a retry loop: a task whose declared dependencies have not
departed their last stops sits in **`locked`**. A locked row is not stuck and
is never a reason to cancel: only the pool's dependency sweep, the operator's
`POST /tasks/<id>/dependencies`, or a base-red release moves it.

An issue body line

```
Depends on: owner/repo#123
```

makes the minted task **born locked**. Full contract: `docs/forklift-scripts.md`
in the forklift checkout §3c–3d.

## Fix it once, at the package level

**We own this ecosystem.** A defect in a shared package is fixed **in the
package**, once — not patched around in each consumer; a fix that only lands
in one app is an incomplete fix. When a change spans repos, declare the
dependency (`Depends on:`) so the consumer's task is `locked` until the
package's PR merges.
<!-- dependency-rule:end -->

<!-- tmp-clone:begin -->
## Work in a `/tmp` clone — never in `~/Developer`

Every piece of work on a PR or an issue happens in its own clone under `/tmp`,
and that clone dies with the task:

```bash
git clone https://github.com/<owner>/<repo>.git /tmp/<repo>-<pr-or-issue>
```

Never clone into `~/Developer`, and never clone into the forklift checkout —
a bare repo slug as the clone target is how a stray checkout ends up inside the
repo root, and a clone left behind in `~/Developer` is indistinguishable from
the primary checkout. The pool's lanes already mint their clones this way
(`/tmp/fix-pr-<n>`, `/tmp/review-pr-<n>`, `/tmp/issue-<n>`, …) and remove them
when the task settles.

**A `/tmp` clone has no backup and no expected lifetime — push after every
green commit.** The clone dies with the task at settle time, but it can also
die MID-task: a hygiene sweep, a settle pass, or the system cleaning `/tmp`
can remove it while you are still working, and every unpushed commit dies with
it (forklift#569). The branch on the remote is the only copy, so `git push`
after each green commit is not optional.
<!-- tmp-clone:end -->

## What this repository is

`zuraffa` is the **emitted Layer 3 runtime facade** of the v8 line:
`zuraffa_codegen` writes `pubspec.yaml`, `lib/` and the release-facing tests
from `zuraffa_core` plus the axis factories, and `zfa self-host verify
--strict` byte-locks the committed tree to that emit (see
`docs/chore-2332-lockstep-release-gate.md`). Treat `lib/` and `pubspec.yaml`
as GENERATOR OUTPUT: regenerate them through the codegen flow, never hand-edit
them. A hand edit is drift, and `zfa self-host verify --strict` reports it
(exit 3).

The facade exposes the runtime surface only:

- `lib/zuraffa.dart` and `lib/zuraffa_testing.dart` — the public barrels;
- `lib/src/` — `capabilities/`, `di/`, `infrastructure/`, `link/`,
  `persistence/`, `route/`, `sync/`, `testing/` (Layer 3 adapters,
  `ZCG-011`);
- `lib/src/version.dart` — the emitted version.

The framework never calls a model: no outbound model endpoints, no API keys.
The model lives in the agent, not in this package.

## Working in this repo

Every command below exists in this checkout; prefer these over anything you
remember from an older guide.

```bash
dart pub get --no-example                 # resolve (pubspec.lock is committed)
dart format lib test
dart analyze lib test                    # or the paths you touched
dart run tools/run_fast_suite.dart <test file or dir>   # bounded-parallel fast tier (cap 2); owns the cap
./scripts/local_ci.sh                    # the repository's real gate
scripts/zfa <command>                    # the zfa CLI (compiled, no JIT)
```

- Run a slice, not the whole suite, unless you are the merge task. Derive the
  slice from your diff: the `test/**` mirror of every changed `lib/**` file,
  plus the test files that name the changed symbols.
- The fast tier runs bounded PARALLEL at `-j 2` in this repo:
  `tools/run_fast_suite.dart` defaults to the fleet cap and refuses a
  parallel request above the bound — run the fast tier through the tool,
  since `dart test` takes a CLI `-j` override silently and would bypass its
  cap. #2659 removed the last process-global `Directory.current` writers, so
  the parallel default is safe (the #1994/#2221 serial revert is superseded
  for the default); `--serial` (`-j 1`) remains the debugging lane. This
  bullet takes precedence over the fleet `test-concurrency` block below: its
  `dart test -j 2` example is the fleet-wide default, and this repo's
  sanctioned fast tier is the tool, which pins and caps the concurrency.
- `dart analyze` at the repo root also reports pre-existing issues in
  `specs/**/tdd/red_repro.dart` (a spec red-repro artifact) and in dead
  `scripts/` helpers. They are outside this package's surface: do not "fix"
  them to get a green you did not earn, and say in the PR body what you did
  not run.
- Never background a step with `&` and walk away. On the shared host, wrap a
  step that can take over a minute in
  `~/Developer/forklift/scripts/bounded-command.sh --timeout 120 -- <command…>`
  when that checkout is available.
- The task surface is `scripts.yaml` (`sip_cli`): `sip run analyze`,
  `sip run test`, `sip run release train-dry-run`, … It names the commands
  above; it is not a second gate.
- Git hooks are hooksman's sources in `hooks/` (pre-commit, commit-msg,
  pre-push). Install once per clone with `bash scripts/install_hooks.sh`
  (needs `dart pub global activate hooksman`; without it the same sources are
  copied into `.git/hooks`).
- The five framework repositories release as ONE train:
  `release-train.json` declares the stops and `scripts/release_train.sh`
  sequences them (see `docs/release-train.md`).

## API golden regeneration after a dev-train reorganization

`api.txt` and `api_deps.txt` are generated golden files
(`scripts/check_api.sh`, resolver `package:api_summary` in
`tool/api_summary_gate`). They record the resolved public surface **including
dependency file paths and their resolved versions**, so a caret consumer that
adopts a new dev train must regenerate them in the same change — a golden that
still names a pre-reorganization path reds the gate:

```
# reproduce: resolve the caret to the new dev train, then check the stale golden
rm -f pubspec.lock && dart pub get      # adopts the newest dev in the range
bash scripts/check_api.sh               # red: golden predates the reorganization
# fix: regenerate and commit the golden with the dependency bump
bash scripts/check_api.sh --write
```

Observed on `zuraffa_core` 8.0.0-dev.75: `ZfaWatch` moved from
`zfa_type_registry.dart` to `zfa_watch.dart`, and signatures changed
(`zfaCanonicalJson` gained an optional `maxDepth`, `tryCompareAppVersions`
became nullable), so a dev.72-named golden reds against dev.75. The facade
itself stays on its locked dev.72 and must NOT adopt dev.75 until the core
durable-task regressions on dev.75 (kill/resume/at-least-once-publish) are
fixed — `dart test` on dev.75 reds 4 durable-task tests for that reason,
independent of the api golden (see #2715). The guard
`test/release/issue_2715_api_golden_current_test.dart` enforces the invariant
that `api.txt` records the locked dependency version, so a stale golden fails
fast instead of drifting.

## Generation contract: the v8 Zorphy-first workflow

Zuraffa v8 is Zorphy v3-first. Entities are declared with the five Zorphy v3
class archetypes — `@ZorphyEntity`, `@ZorphyState`, `@ZorphyUnion`,
`@ZorphyIntent`, `@ZorphyValue` — and the generator contributes a **colocated
shared part** (a `<library>.part.dart` under build_runner's reserved `_br_`
directory), never a standalone `<name>.zorphy.dart` you edit by hand. The
canonical regeneration flow is:

1. `zfa entity create` — declare the entity and its Zorphy v3 archetype.
2. `zfa make` — generate the architecture around it.
3. `zfa cache adapter <EntityName>` (only when the entity needs cache/local storage).
4. `zfa build` — regenerate the colocated `.zorphy.dart` parts via build_runner.

### Canonical example

```bash
zfa entity create -n Product \
  --field id:String \
  --field name:String \
  --field price:double

zfa make Product \
  --preset=crud \
  --methods=get,getList,create,update,delete \
  --with=vpc \
  --state \
  --di \
  --test

zfa cache adapter Product   # optional: register Hive adapters if caching needed

zfa build
```

### Regeneration is colocated, never hand-edited

A v8 source declares ONE archetype and the builder writes the generated part
beside it. **Never edit a `.zorphy.dart` part or any other generator output by
hand** — change the entity source and re-run `zfa build`. If a generated part
is wrong, that is a zuraffa bug to report, not a file to patch.

## Hard rules

- **Do not use the removed legacy one-shot generator (`zfa generate`); it is gone in v8.**
- **Prefer `zfa make` over `zfa feature`.** `zfa feature scaffold` is only a wrapper over the feature preset.
- **Do not hand-create entities.** Use `zfa entity create` with a Zorphy v3 archetype.
- **Do not call `build_runner` directly in normal agent flows.** Use `zfa build`.
- **Do not edit generated `.zorphy.dart` parts by hand.** Re-run `zfa build`.
- **Never name a class or file with `Impl` (issue #2196).** The `*Impl` suffix (and a
  bare `class Impl`, or an `impl` token in a file name like `local_generator_impl.dart`)
  describes WHAT a class is mechanically instead of its ROLE. Use the
  role-descriptive convention the generators already follow: interface `ProductRepository`,
  implementation `DataProductRepository`, a test fake `UserRepositoryInMemory`, a builder
  `LocalDataSourceBuilder`. This bans `Impl` in hand-written AND generated names — `zfa`
  must never emit one. The word `implementation` (e.g. `implementation_generator.dart`)
  is fine — only the `Impl` anti-pattern is banned.
- **Always run `dart pub get --no-example` before formatting, then `dart format lib test` before every commit and push.** Formatting without package resolution (a fresh clone has none) makes `dart format` fall back to a different language version than the package config declares and rewrite hundreds of unrelated files (#1506). The emitted `pubspec.yaml` declares the same `environment: sdk` language version `zuraffa_codegen`'s emitter formats its output at, so the plain command is the gate. CI enforces the same command with `--set-exit-if-changed`. Run pub get, format, stage the results, then commit. Never push without formatting first.
- **Commit identity is pinned, and commits carry no co-author trailer.** Commit as `ARRRRNY <ahmettok@gmail.com>` — and, as the review bot, as `zuraffa-review[bot] <326983185+zuraffa-review[bot]@users.noreply.github.com>` — never under a personal `*@users.noreply.github.com` address. No `Co-Authored-By:` trailer: `hooks/commit_msg.sh` rejects one (register the hooks once with `scripts/install_hooks.sh`).

## No-JIT rule: every zfa child is a COMPILED binary

NOTHING may spawn the zfa CLI in JIT mode. `dart <path>/bin/zfa.dart …` pays the
Dart VM front-end plus a full-package JIT compile before the child runs a single
command (~20s cold per spawn), and it makes the child run whatever the tree
happens to be at that moment.

- **Dev/TDD loop entrypoint is `scripts/zfa …`** (or the installed `~/.local/bin/zfa`).
  It compiles the source once and reuses it while the source is unchanged.
- **`scripts/rebuild.sh` installs the system binary; it is not part of the loop.**

## STOP-ON-ROADBLOCK RULE (HARD, NON-NEGOTIABLE — HARDCODED)

**The FIRST time a `zfa` command errors, OR succeeds but produces output other than
expected (non-compiling generated code, missing files the generated code references,
missing symbols the generated code uses, silent 0-output builds, crashes), the agent
MUST STOP IMMEDIATELY. This overrides any "keep going" instinct.**

- **Your first instinct to STOP is the correct one. Trust it.** When something is off,
  stop and report. Do not rationalize it away, do not "just try one more command," do
  not assume it is a stale cache / wrong flag / your own mistake. Report it as a zuraffa
  gap first; the maintainer decides if it is real.
- **Never continue** the generation/build task after a roadblock. Do NOT work around it
  with different flags, `--force` re-runs, explicit `--methods`, hand-written patches, or
  "trying the next entity." **Bounded or partial progress is STILL a violation.**
- **Never hand-write code** to route around a zfa misfire.
- **Document** the command that was run, what was expected, what was actually output,
  and the root cause (trace it in zuraffa source if possible).
- **File a GitHub issue** on `arrrrny/zuraffa` with that same detail (repro, expected,
  actual, root cause, suggested fix).
- **End the goal / stop the run.** Resume only once the issue is MERGED and a new goal
  references it.

This rule takes precedence over any desire to keep making incremental progress.

## Layer 3 surface notes

The shipped foundation is the runtime facade itself: typed onion middleware
(`lib/src/infrastructure/`), the store/query surface, `ZfaLink` transports,
persistence adapters, capability providers, route and sync adapters, and the
testing harness in `lib/src/testing/`. Documentation follows code and CI, not
roadmap aspiration: do not turn an open roadmap item into a shipped claim —
link its issue and status instead. The v8 program is tracked by the issues,
not by a count in this file.

## Spec Kit: Branch Naming

When running `/speckit-specify`, the git branch name MUST match the feature directory name exactly.
This is non-negotiable: `specs/010-offline-first-sync` → branch `010-offline-first-sync`.

The `before_specify` git hook is responsible for creating this branch. If it does not run
(e.g., when an AI agent drives the workflow directly), the agent MUST manually create the
branch with `git checkout -b <feature-directory-name>` before proceeding.

## `.zfa.json` and `.zfa/` memory for agents

Agents should treat these as the project memory surfaces:

- **`.zfa.json`**: project defaults, plugin defaults, entity-first settings
- **`.zfa/`**: canonical project memory for plans, runs, decisions, blueprints, manifests, and context.

Canonical memory layout:

```text
.zfa/
├── plans/
├── runs/
├── blueprints/
├── decisions/
├── manifests/
├── receipts/
└── context.json
```

Receipts (`zfa proof check [paths]`) verify the digests against the current
tree (exit 1 on drift, `--format=json` for CI). Run it before committing
regenerated code instead of guessing what you clobbered.

## Search guidance

- Prefer semantic/code-aware search when available.
- Use exact grep only when you need literal string matches.
- When updating docs, verify examples match the current CLI help and tests.

## Migration shorthand for older projects

If you encounter older guidance, normalize it to:

- old entity setup → `zfa entity create`
- old generation step → `zfa make`
- old direct build-runner step → `zfa build`

For a user coming from older Zuraffa docs, the shortest correct explanation is:

> In v8, declare the entity with a Zorphy v3 archetype (`zfa entity create`), generate architecture with `zfa make`, and finish with `zfa build` to regenerate the colocated `.zorphy.dart` parts. Treat `zfa feature` as a wrapper, not the primary workflow.

# Shared terminal (`herdr`)

Long-running or user-visible commands (e.g. `flutter run`, `zfa build`, `bun run watch:dev`) should run in the **`herdr` terminal workspace** so both the human and agents see the same terminal. The human attaches with `herdr`; agents drive it via the `herdr` CLI or the socket API: `herdr agent list`, `herdr agent prompt <id> <text>`, `herdr agent read <id>`, `herdr agent wait <id> --state blocked`, `herdr pane send-keys <pane> <key...>`. See `~/Developer/herdr` + `herdr --help`.

<!-- SPECKIT START -->

For additional context about technologies to be used, project structure,
shell commands, and other important information, read specs/016-fix-make-test-no-id/plan.md

<!-- SPECKIT END -->

<!-- test-concurrency:begin -->
## Test concurrency (fleet guard)

Cap test concurrency at **2** — one un-capped `flutter test` fan starved the
shared host's services once (load 260; arrrrny/forklift#176).

There is **no config-file knob for `flutter test`**: it ignores
`dart_test.yaml` entirely (its only test-config file is
`flutter_test_config.dart`, an execution hook), so the flag is the only
lever — and it must be passed every time:

```sh
flutter test --concurrency=2
dart test -j 2
```

A repo whose `dart_test.yaml` carries `concurrency: 2` already defaults to it
for `dart test`; pass the flag anyway when you override it, and never raise
the number on a host that also runs the forklift pool. CI carries the same
flags in `.github/workflows`.
<!-- test-concurrency:end -->

<!-- local-ci:begin -->
## Running CI locally — `scripts/local_ci.sh`

GitHub Actions is billing-blocked on our private repos: every workflow run ends in
~3s with **zero steps executed**, so a red check here means nothing. Run the same
gate locally instead:

```bash
./scripts/local_ci.sh              # every job of the pull_request workflow
./scripts/local_ci.sh --plan       # the plan with a cost hint per job, run nothing
./scripts/local_ci.sh --list       # workflows, triggers and jobs in this repo
./scripts/local_ci.sh --job <id>   # one job only
./scripts/local_ci.sh --event push # simulate the push-triggered workflows
./scripts/local_ci.sh --keep-going # do not stop at the first failing job
./scripts/local_ci.sh --merge-with origin/master  # grade the MERGE result
./scripts/local_ci.sh --json       # machine-readable report
```

The workflow is read at run time, so the local run cannot drift from CI — it is
not a second copy of the gate. Edit the workflow and the local run changes with
it. Exit 0 means every executed step passed.

Verdicts are per job: `PASS`, `FAIL` (a step exited non-zero; the plan stops
there unless `--keep-going`), and `PARTIAL` (the job finished but a step could
not be reproduced locally, named in the notes — never silently green).

What it cannot reproduce, and prints per job instead of guessing:

- **`uses:` actions.** `checkout` and `setup-dart` are satisfied by the local
  toolchain. Anything else is a note, and the job is `PARTIAL`.
- **GitHub context.** A step needing `${{ secrets.* }}`, `${{ inputs.* }}`,
  `${{ vars.* }}`, `${{ steps.*.outputs.* }}` or `${{ github.event.* }}` is
  skipped with the reason printed.
- **The platform.** CI runs `ubuntu-latest`; this runs on the host. The step set
  is the same, the platform is not.
- **Parallelism and matrix `include` / `exclude`.** Jobs run sequentially;
  included/excluded matrix rows are not expanded.
<!-- local-ci:end -->

## The line-coverage floor — and why `lib/src/testing/**` counts

`lib/` is held to a committed floor by `bash scripts/check_coverage.sh --min
"$(cat coverage-floor.txt)"`, where the gate is `zuraffa_ci`'s `zci coverage`
(one published implementation, and this repository carries only the one-line
adapter). `test/release/coverage_floor_ratchet_test.dart` is the ratchet: the
floor may be raised by a one-line commit, and it may never be lowered.

**The shipped test doubles are in the denominator, on purpose.** `lib/src/` is
emitted, and among the emitted files are `lib/src/testing/**` — the four
fault-injecting storages plus the proof harness — exported from
`lib/zuraffa_testing.dart`. A consumer imports them as
`package:zuraffa/zuraffa_testing.dart`; they are published surface with a public
name, not test-only code that happens to live under `lib/`. The fleet's rule is
that shipped surface is measured, and the only exemption anywhere in it is
zorphy's non-executing `$`-archetype bodies (zuraffa_core#94), which the engine
names line by line. So the doubles owe tests like any other shipped source, and
they have them: `test/testing/fault_injecting_storages_test.dart` exercises every
operation of every double in all three branches (delegate, armed `failure`,
`tornWrite`), plus `delay`, `hangUntil`, the queue accessors and the argument
guard, and asserts that its call map covers each doubled enum exactly so a newly
emitted operation cannot slip past unexercised.

Two consequences, both deliberate:

- **A new emitted file lands in the denominator the day it is re-emitted.** That
  is the re-emit order that matters: re-emit, then extend the tests, then raise
  the floor — never lower the floor to absorb an emit. If a re-emit does remove
  coverage, the fix is the missing test.
- **`lib/` is not to be hand-edited to make the number move.** It is generated;
  a hand edit is caught by `The facade is 100% generated` in CI anyway. Move the
  number with tests in `test/`, or with a codegen/core change in those repos.

Not covered, and known: `lib/src/testing/world_differential_gate.dart` and the
persistence backends (`sqlite`, `file_wal`, `in_memory`) are below the floor's
average. They are real behaviour that a facade suite has to earn with real
backends, not doubles that can be delegated to an in-memory store, so they are
the next tranche — not an exemption.

**The floor is measured on the platform the gate runs on.** CI runs
`ubuntu-latest`; a developer's macOS run reports a slightly different number,
because two emitted providers branch on a platform fact
(`ProcessIdempotencyOwnerProvider._bootId()` reads
`/proc/sys/kernel/random/boot_id` when it exists — it does on Linux, not on
macOS — so the `/proc` branch and the fallback branch are each uncovered on the
other OS). Two lines in that one file; there is no seam to inject, and `lib/`
is generated. So `coverage-floor.txt` carries the **CI** number: locally the
report reads two lines higher, which still passes, and the gate on the platform
that enforces it is exact. Set a floor from a run on `ubuntu-latest`, never from
a laptop run that happens to be higher.
