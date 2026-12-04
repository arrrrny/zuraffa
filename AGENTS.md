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
4. **Add a comment** in the code explaining the workaround applied and linking to the zuraffa GitHub issue.

**On ANY misfire related to the repo itself (not zuraffa):**

1. **STOP IMMEDIATELY** on the first misfire.
2. **Report the issue** to the repo's GitHub with full details.
3. **Continue with a workaround** to make the task pass.
4. **Add a comment** in the code explaining the workaround applied.

This rule takes precedence over all other rules. Never skip a misfire or rationalize it away.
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
departed their last stops sits in **`locked`**. It is born locked when the hold
already exists at mint, and the pool's 30s dependency sweep locks it otherwise,
storing the hold reason (`dependency lock: …`) on the row.

The lock is structural: the claim CAS wins **`queued`** rows only, so **no agent
decision, no force-start marker and no settings row can put a locked row on a
lane**. Only two things move it:

- the sweep's release (`locked -> queued`), one cycle after the dependency
  departs its last stop;
- the operator's `POST /tasks/<id>/dependencies` — an **empty list clears the
  set and releases at once**.

So never try to "just start" a locked task, and never cancel one because it
looks stuck: waiting is the pool's decision, and the row is doing exactly what
it was told.

**Declare the dependency at issue time.** An issue body line

```
Depends on: owner/repo#123
```

(or `./ingest.sh --depends-on "owner/repo#123, owner/other#9"`, or
`dependencies` on `POST /tasks`) makes the minted task **born locked** — no
window where an agent can claim work whose prerequisite is not in yet. If you
file an issue that unblocks another, say so in the blocker's body and in the
dependent's `Depends on:` line.

## Fix it once, at the package level

**We own this ecosystem.** A defect in a shared package is fixed **in the
package**, once — not patched around in each consumer. If `zuraffa_*` needs a
capability, the capability lands in the framework package; if a bug reproduces
in a base package, the fix belongs there and the dependents simply consume the
release.

This is not a preference, it is the rule:

- a fix that only lands in one app is an incomplete fix — port it down to the
  package that owns the behaviour;
- when a change spans repos, declare the dependency (`Depends on:`) so the
  consumer's task is `locked` until the package's PR merges — the dependency
  rule is exactly the orchestration for "solve it once, at the layer that owns
  it".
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
<!-- tmp-clone:end -->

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
beside it (resolved through `sharedPartUri` / `sharedPartPath` in
`lib/src/utils/zorphy_annotations.dart`). **Never edit a `.zorphy.dart` part or
any other generator output by hand** — change the entity source and re-run
`zfa build`. If a generated part is wrong, that is a zuraffa bug to report,
not a file to patch.

## Hard rules

- **Do not use the removed legacy one-shot generator (`zfa generate`); it is gone in v8.**
- **Prefer `zfa make` over `zfa feature`.** `zfa feature scaffold` is only a wrapper over the feature preset.
- **Do not hand-create entities.** Use `zfa entity create` with a Zorphy v3 archetype.
- **Do not call `build_runner` directly in normal agent flows.** Use `zfa build`.
- **Do not edit generated `.zorphy.dart` parts by hand.** Re-run `zfa build`.
- **Never name a class or file with `Impl` (issue #2196).** The `*Impl` suffix (and a
  bare `class Impl`, or an `impl` token in a file name like `local_generator_impl.dart`)
  describes WHAT a class is mechanically instead of its ROLE, and reads horribly. Use the
  role-descriptive convention the generators already follow: interface `ProductRepository`,
  implementation `DataProductRepository`, a test fake `UserRepositoryInMemory`, a builder
  `LocalDataSourceBuilder`. This bans `Impl` in hand-written AND generated names — `zfa`
  must never emit one. `test/core/no_impl_naming_scan_test.dart` is the CI gate: it fails on
  any `class \w*Impl` declaration or `impl`-token `.dart` file name under lib/, bin/, test/,
  example/, examples/ (generated `.zorphy.dart` / `.g.dart` excluded). The word
  `implementation` (e.g. `implementation_generator.dart`) is fine — only the `Impl`
  anti-pattern is banned.
- **Always run `dart pub get --no-example` before formatting, then `dart format lib test` before every commit and push.** Formatting without package resolution (a fresh clone has none) makes `dart format` fail to resolve `analysis_options.yaml`'s `package:lints/recommended.yaml` include — it spams a `Package resolution error` warning per file and rewrites hundreds of unrelated files (#1506). CI enforces `dart format --set-exit-if-changed lib test` — any unformatted file blocks the build. Run pub get, format, stage the results, then commit. Never push without formatting first.
- **Commit identity is pinned, and commits carry no co-author trailer.** GitHub credits a commit to an account by its **email**, so the address is part of the repo's attribution record, not a local preference. Commit as `Ahmet TOK <48218623+arrrrny@users.noreply.github.com>` — and, as the review bot, as `zuraffa-review[bot] <326983185+zuraffa-review[bot]@users.noreply.github.com>` — never under a personal `*@users.noreply.github.com` address. No `Co-Authored-By:` trailer: `scripts/git-hooks/commit-msg` rejects one (install once with `scripts/install_hooks.sh`). `.mailmap` records the addresses that already slipped through, including `arcadya@users.noreply.github.com`, which credited the unrelated account Arcadya with `68487404`.

## No-JIT rule: every zfa child is a COMPILED binary

NOTHING may spawn the zfa CLI in JIT mode. `dart <path>/bin/zfa.dart …` pays the Dart
VM front-end plus a full-package JIT compile before the child runs a single command
(~20s cold per spawn — issue #531 measured it), and it makes the child run whatever
the tree happens to be at that moment.

- **Dev/TDD loop entrypoint is `scripts/zfa …`** (or the installed `~/.local/bin/zfa`).
  It compiles the source once into `.dart_tool/zfa_cli_bin/zfa_exe` — the same cache
  `lib/src/cli/zfa_executable.dart` and `test/helpers/run_zfa_source.dart` use — and
  reuses it while the source is unchanged.
- **`dart bin/zfa.dart` is reserved for `dart test` itself.** Never use it as the loop's
  entrypoint, and never hand it to a child process.
- **`scripts/rebuild.sh` installs the system binary; it is not part of the loop.**
- **In code, never hand-roll the argv.** Resolve the entrypoint through
  `ZfaExecutable.ensureCompiled` (a `.dart` candidate is AOT compiled; a compile that
  cannot happen throws — there is no silent fallback) and shape the child argv through
  `ZfaExecutable.commandFor` (the `dart` prefix is reachable only under the explicit
  `ZFA_ALLOW_JIT=1` escape hatch, for degraded environments that cannot run
  `dart compile exe`).
- `test/core/no_jit_zfa_spawn_scan_test.dart` sweeps `lib/src` for the old shapes and
  fails the build if one returns.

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
  with different flags, `--force` re-runs, explicit `--methods`, re-making only the
  "id-having" entities, hand-written patches, or "trying the next entity." **Bounded or
  partial progress is STILL a violation** — if a gap blocks one entity, it blocks the
  whole workflow. The smoke-test goal is to build a seamless app *only* via zfa commands
  so we can **find and fix zuraffa gaps**, not to produce a working mock by skirting them.
- **Never hand-write code** to route around a zfa misfire. Every Dart file in
  `apps/zikzak_demo` must come from a `zfa` command; if `zfa` cannot produce it, that
  *is* the bug to report.
- **Document** in the tracking file (`apps/zikzak_demo/PROGRESS.md`) exactly:
  1. the command that was run,
  2. what was expected,
  3. what was actually output,
  4. the root cause (trace it in zuraffa source if possible).
- **File a GitHub issue** on `arrrrny/zuraffa` with that same detail (repro, expected,
  actual, root cause, suggested fix).
- **End the goal / stop the run.** Wait for the issue to be **MERGED** (not just opened
  or PR'd) before resuming. Resume ONLY when a new goal is invoked that references
  `apps/zikzak_demo/PROGRESS.md` — the resume marker records the exact stopping step so
  the next run picks up from there.

This rule takes precedence over any desire to keep making incremental progress. A
single un-fixed zfa gap invalidates the entire "zfa-only" contract, so one roadblock
stops the whole workflow until zuraffa itself is repaired.

## v8 architecture: shipped foundation vs open roadmap

Documentation follows code and CI, not roadmap aspiration. Do not turn an open
roadmap item into a shipped claim — link its issue and status instead.

### Shipped in `8.0.0-dev.1`

- **ZfaContext** (`lib/src/core/context/zfa_context.dart`) — the typed request
  baggage carried through a use-case dispatch.
- **Signals** (`lib/src/core/signals/`) — `Signal` / `SignalResult`, the
  fine-grained reactive primitive behind view state.
- **Typed onion middleware** (`lib/src/core/middleware/`) — `ZfaMiddleware`,
  `MiddlewarePipeline`, `ZfaContext`, `NextUseCase`, plus the built-in
  policy-gate / timeout-retry / telemetry-cost / cache-and-persistence
  middleware, all exported from the public barrel.
- **Reaction bus** (`lib/src/core/reactions/`) — `ZfaReaction` /
  `ZfaReactionBus`.
- **ID-slice + AsyncSlice state foundation** (`lib/src/core/state_vpc/`) —
  `AsyncSlice<T>` (idle/loading/ready/failed) and the ID-sliced
  `ZfaFeatureState` / `ZfaController` with typed
  `dispatch(ZorphyIntent, ZfaContext)`, plus the typed `ZfaUiState<T>` active-query,
  principal-key, edit-draft, non-committing preview, atomic commit, invert-based undo,
  and signal-disposal contract (issue #2224).
- **ZfaStore / ZfaTypeRegistry / typed `ZfaQuery<T>`**
  (`lib/src/core/store/`) — the Zorphy-typed store, type registry and query
  surface (issue #2156, **merged**), with cross-process `ZfaLink` transports
  (issue #2157), the `ZfaCachePolicy` / `ZfaPersistenceAdapter` /
  `CacheAndPersistenceMiddleware` (issue #2158), and identity/query correctness
  invariants (issue #2223).
- **Zorphy v3 codegen** — `zorphy` / `zorphy_annotation` `^3.0.2`,
  colocated `.zorphy.dart` parts (issue #2212).

### Planned / under review — NOT shipped

- **v7→v8 migration codemod + upgrade corpus** (issue #2168, **open**) — the
  migration gate is not shipped.
- **`<500 LOC zfa verify` + speckit-tdd skills, deterministic structural guards
  and the `8.0.0-dev.1` tag** (issue #2169, **open**) — the release gate is not
  shipped. `plugins/tdd` is still present.
- **Master roadmap** #2148 (epic, **open**) tracks the whole v8 program.

### Removed in v8 (intentional breaks) and their replacements

- **Legacy untyped hook system deleted** (issue #2176): `Hook`, `HookPhase`,
  `HookContext`, `HookErrorPolicy`, `HookVetoException`, `HookRegistry`, and the
  backward-compatible `FailureHook` / `FailureHookManager` / `FailureContext`,
  plus the `Zuraffa.registerHook` / `unregisterHook` / `hooksEnabled` /
  `registerFailureHook` / `unregisterFailureHook` / `disposeFailureHooks`
  shims. **Replace with** the typed onion `ZfaMiddleware` / `MiddlewarePipeline`
  / `ZfaContext` / `NextUseCase` contract from the public barrel. `UseCase.call`
  now runs `execute` with cancellation and error wrapping only — no hook
  metadata bag, no blocking/veto pre phase.
- **`zfa generate` one-shot generator removed** (pre-v7, still gone). **Replace
  with** `zfa entity create` → `zfa make` → `zfa build`.
- **Standalone mock maps dissolved** (issue #2162). **Replace with**
  `ZfaStore.backend<T>()` + `MockScenarioPolicy`.
- **`ZfaDocument.id` (String) dropped** in favour of a typed `key` (v8 identity
  change). Use `ZfaDocument.key`.

The full v7→v8 migration walkthrough is tracked by #2168; until it lands, this
section is the authoritative inventory.

## Layout

v8 keeps the conventional Zuraffa layout but no longer documents a single
"fixed domain root" as a hard contract — the Zorphy-first archetypes and the
colocated part generation are the contract:

```text
lib/src/domain/entities/{entity_snake}/{entity_snake}.dart
```

Example:

```text
lib/src/domain/entities/product/product.dart
```

Output examples target `lib/src`. The entity source declares one Zorphy v3
archetype; `zfa build` writes the colocated `.zorphy.dart` part.

## Spec Kit: Branch Naming

When running `/speckit-specify`, the git branch name MUST match the feature directory name exactly.
This is non-negotiable: `specs/010-offline-first-sync` → branch `010-offline-first-sync`.

The `before_specify` git hook is responsible for creating this branch. If it does not run
(e.g., when an AI agent drives the workflow directly), the agent MUST manually create the
branch with `git checkout -b <feature-directory-name>` before proceeding.

## What `make` should be used for

Use `zfa make` for:

- CRUD architecture around an entity
- adding or regenerating repository/data layers
- adding VPC layers via `--with=vpc` and `--state`
- enabling DI, tests, cache, mock, route, gql, or graphql support
- custom use cases and orchestrators

Examples:

```bash
# Basic CRUD stack
zfa make Product --preset=crud --methods=get,getList,create,update,delete

# Add presentation and tests
zfa make Product --preset=crud --with=vpc --state --test --methods=get,getList

# Add cache + DI + mocks
zfa make Product --preset=crud --cache --di --mock --use-mock --methods=get,getList

# Custom use case
zfa make SearchProducts usecase --domain=search --params=SearchQuery --returns=List<Product>
```

## `feature` is still available, but not primary

If a user explicitly asks for `zfa feature`, treat it as wrapper syntax over the normalized feature preset.

Equivalent examples:

```bash
zfa make Product --preset=feature --plan
```

```bash
zfa feature scaffold Product --plan
```

In tutorials, prompts, and examples, prefer `zfa make`.

## Generated architecture vs manual UI

Use `zfa` for generated architecture ownership:

- entities
- repositories
- datasources
- usecases
- presenters/controllers/state
- DI/test/mock/cache/route/graphql support

Handcraft only the parts that are intentionally manual, such as:

- view composition details
- page-specific widget layout adjustments
- styling and presentation refinements
- feature-specific business implementation inside generated extension points

## `.zfa.json` and `.zfa/` memory for agents

Agents should treat these as the project memory surfaces:

- **`.zfa.json`**: project defaults, plugin defaults, entity-first settings
- **`.zfa/`**: canonical project memory for plans, runs, decisions, blueprints, manifests, and context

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

During the migration period, some internals may still use older storage paths. Use `.zfa/` as the public-facing docs contract and `.zfa.json` as the active config file.

**Receipts (issue #807, proof-carrying generation):** `entity create`,
`entity add-field` and `make` append a `proof.v1` receipt to
`.zfa/receipts/` per run; `zfa proof check [paths]` verifies the digests
against the current tree (exit 1 on drift, `--format=json` for CI). Agents
should run it before committing regenerated code instead of guessing what
they clobbered.

## Search guidance

- Prefer semantic/code-aware search when available.
- Use exact grep only when you need literal string matches.
- When updating docs, verify examples match the current CLI help and tests.

## Validation guidance

After editing generation-related docs or workflows, prefer focused validation such as:

```bash
# fast unit checks (default run)
dart test test/core/artifact_publisher_test.dart
# slow regression tier (excluded by default — use the preset)
dart test --preset=regression test/regression/docs_command_consistency_test.dart
```

`dart test` runs the fast unit suite by default — this is the tier CI and
cloud/CI agents run, and the tier to use for routine validation. The slow
tiers are excluded by default (tagged `slow`); run one explicitly only when the
user asks: `dart test --preset=regression` / `integration` / `property` /
`benchmark`. Do NOT run `dart test --preset=all` on cloud/CI agents — it pulls
in every slow tier, each spinning up temp projects that run `dart pub get` +
`build_runner` and can fill several GB under `/tmp`, exhausting disk/RAM on
small agents. Reserve `--preset=all` for an explicit full-local baseline on a
developer machine. See `test/README.md`. Use `dart analyze` on the files you touched.

**Run the fast tier through `dart run tools/run_fast_suite.dart` — never with
`-j 4` or above (issues #1994, #2221).** This repo's fast tier runs BOUNDED
PARALLEL (`-j 2`, the fleet's shared-host cap) since issue #2221 removed the
process-global causes: no fast-lane suite writes `Directory.current` or the
global `exitCode` (tier-integrity pins B15/B16/B17), every dart child resolves
through `Platform.resolvedExecutable`, and the overlap regression
(`test/regression/parallel_isolation_overlap_test.dart`, pin B18) proves two
formerly conflicting fixtures stay isolated at the named levels. It used to run
SERIAL because `dart test` runs the suites as isolates of ONE process, so one
suite's chdir window redirected every concurrent suite's relative-path I/O into
its temp fixture — the three consecutive red master runs of #1632/#1682.
`dart_test.yaml` pins `concurrency: 2`, but a CLI `-j 4` overrides that pin
SILENTLY (package/test: `concurrency => _concurrency ?? defaultConcurrency`).
On a loaded shared host an unbounded fan produced a fast suite that flaked
(spawn ceilings) while every failing suite passed in isolation — the bound is
what keeps the fan inside the host's resource ceiling. The entrypoint pins
`-j 2`, refuses a run above the bound, keeps `--serial` as the debugging lane,
and runs CI's `dart_core` lane (the bounded ~12-minute tier). The
`spawn` tag (8x ceiling) covers the fast-tier suites that drive a real
`dart analyze` child. The budget ladder behind it — root `4x` (120s),
`spawn`/`e2e`/`ffi` at `8x` (240s) — is what keeps a spawn-heavy suite from
being killed mid-setup. Details: `test/README.md` → "Loaded hosts: the bounded
fast lane and the budget ladder".

Note the scope: the entrypoint makes the SANCTIONED path bounded — a direct
`dart test -j 4` does not go through it and is not intercepted. Run the fast
tier through the entrypoint; do not pass `-j` above 2.

On a small/disposable agent, use `tools/run_tests_chunked.sh` instead: the
entrypoint runs `dart test test`, which compiles the entire test tree's kernel
into one cache that can reach ~6.5 GB (the warning below).

Disk-safe runs on small/disposable agents: a single `dart test test` compiles
the entire test tree's kernel into one cache that can reach ~6.5 GB
(`.dart_tool/test/incremental_kernel.*` plus per-process
`$TMPDIR/dart_test.kernel.*`). On a ~10 GB disk that exhausts space and the run
dies. For cloud/CI agents, run the fast suite in per-folder chunks with the
kernel cache cleared between chunks instead:

```bash
tools/run_tests_chunked.sh          # fast suite, chunked, kernel cache cleaned between chunks
DRY_RUN=1 tools/run_tests_chunked.sh # print the chunk list without running
```

The chunked runner recursively splits heavy folders (e.g. `test/plugins`,
`test/core`) so each chunk's kernel stays a few hundred MB, and it never runs
`--preset=all`.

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

<!-- local-ci:begin -->
## Running CI locally — `scripts/local_ci.sh`

GitHub Actions is billing-blocked on our private repos: every workflow run ends in
~3s with **zero steps executed**, so a red check here means nothing. Run the same
gate locally instead:

```bash
./scripts/local_ci.sh              # every job of the pull_request workflow
./scripts/local_ci.sh --plan       # print every step that would run, run nothing
./scripts/local_ci.sh --list       # workflows, triggers and jobs in this repo
./scripts/local_ci.sh --job <id>   # one job only
./scripts/local_ci.sh --event push # simulate the push-triggered workflow
./scripts/local_ci.sh --keep-going # do not stop at the first failure
./scripts/local_ci.sh -v           # echo each command before running it
```

It reads `.github/workflows/*` at run time and executes that workflow's jobs and
steps in order, so it cannot drift from CI — it is not a second copy of the gate.
Edit the workflow and the local run changes with it. Exit 0 means every executed
step passed.

What it cannot reproduce, and prints on startup instead of guessing:

- **Linux.** CI runs `ubuntu-latest`; this runs on macOS. The step set is the
  same, the platform is not. `sudo apt-get install` steps are mapped to a local
  presence probe rather than silently passed.
- **GitHub context.** A step needing `${{ secrets.* }}`, `${{ inputs.* }}`,
  `${{ vars.* }}`, `${{ steps.* }}` or `${{ github.event.* }}` is SKIPPED with the
  reason printed, never run with a guessed value. Secrets are the one context
  an operator can supply FOR REAL (#708): `LOCAL_CI_SECRET_<NAME>=… ./scripts/local_ci.sh`
  resolves `${{ secrets.<NAME> }}` to that value, and `LOCAL_CI_SECRETS="<NAME>,…"`
  reads each name from the ambient environment (a name it cannot back is named
  at startup and stays blanked). The report says which secrets were real and
  which were blanked; names are printed, values are never echoed — a value a
  step prints is masked to `***` in the echoed and captured output, as GitHub
  masks it in a run log.
- **`uses:` actions** are not executed. Toolchain setups (`setup-dart`,
  `setup-node`, `flutter-action`, `rust-toolchain`, …) become a version assertion
  against the local tool; checkout/cache/artifact are noted as no-ops; anything
  else is skipped by name. A Windows-runner job is skipped outright.
- **Cargo cross targets.** A step that builds for a rust cross target (e.g.
  `cargo build --target wasm32-wasip2`) is answered against this host's
  toolchain: a rustup toolchain carrying EVERY target the step asks for is used
  for that step — selected through the rustup proxy (`RUSTUP_TOOLCHAIN`), so
  `cargo +<toolchain>` keeps working — and when no local toolchain carries them
  the step is SKIPPED with the reason printed (`rustup target add <target>`) —
  never a red step that says nothing about the repo. The toolchain the workflow
  pins wins over another one that merely happens to carry the target. A host
  with no rust toolchain at all is a MISSING TOOLCHAIN, not a missing target:
  the step FAILS, as this script's convention says.
- **`container:`** jobs run on the host toolchain, not in the declared image.
- **`continue-on-error: true`** steps are advisory locally, exactly as in CI.
- **Local-only checkout state.** CI checks out the committed tree; this checkout
  also has gitignored and untracked paths, which whole-tree commands (e.g.
  `dart analyze .`) see. A step that fails naming only such paths is reported as
  a LOCAL-ONLY failure, not as a CI failure — pass `--strict` to count it anyway.
  A step that would `git clone` over a sibling checkout that already exists here
  is skipped; `--allow-outside-clone` forces it.

Canonical copy: `arrrrny/forklift` → `scripts/local_ci.sh` (reference:
`docs/forklift-scripts.md`).
<!-- local-ci:end -->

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

<!-- repo-test-concurrency-override:begin -->
## Test concurrency — THIS repo overrides the fleet `-j 2` default (issue #1994)

The fleet guard above caps concurrency at 2 for `flutter test` and shows
`dart test -j 2`. **This repository is the documented exception and MUST run
its fast tier SERIAL.** `dart test` runs suites as isolates of one process, so
`Directory.current` and `dart:io exitCode` are process-global; a parallel lane
lets one suite's chdir window redirect every concurrent suite's relative-path
I/O into its temp fixture (`dart_test.yaml` pins `concurrency: 1` for exactly
this reason, and a CLI `-j 2` overrides that pin SILENTLY — issue #1994). Run
the fast tier through the entrypoint, which owns the cap and refuses a parallel
request:

```sh
dart run tools/run_fast_suite.dart          # fast tier, serial (CI's dart_core lane)
dart test --preset=regression               # a slow tier, run directly when asked
```

Do NOT pass `-j 2` to `dart test` here. The fleet block is preserved verbatim
above as fleet-owned governance; this note is the repo-specific correction the
fleet file's own "MORE restrictive for this repo" clause allows. See
`test/README.md` → "Loaded hosts: the serial fast lane and the budget ladder".
<!-- repo-test-concurrency-override:end -->

<!-- dependency-bump-rule:begin -->
## Publishing without a dependency bump is a no-op — file the upgrade chore

Before any release, resolve the lockfile and align the DECLARED constraints to
what actually resolved. The lockfile is what ships: a `pubspec.yaml` saying
`^7.3.8` next to a resolved `7.4.2` only guarantees the next machine resolves
to something else, so the release you just cut is not the release anyone else
gets.

```bash
rm -f pubspec.lock
dart pub get --no-example        # or `flutter pub get` for an app
```

**Repo-specific first: a repo may pin its lock on purpose — read its
`PUBLISH.md` and the comments in its `pubspec.yaml` before re-resolving. If
the lock is pinned, skip the `rm -f pubspec.lock` step above and run the
repository-documented resolve command (`dart pub get --no-example` in this
repo) without deleting the lock.**
This repo's own constraints are the worked example: `dart pub get
--no-example` (the `example/` and `examples/*` packages depend on the Flutter
SDK, so a Dart-only resolution fails without it), Dart >= 3.13.0 (the locked
`analyzer` declares that SDK floor, so an older SDK re-resolves to an older
analyzer and un-does the pin), and CI resolves with `--enforce-lockfile`, which
is what makes a drifted lock fail loudly instead of silently re-resolving.

**Do not raise every constraint to the locked version.** The lockfile is what
this repo builds against; the DECLARED constraint is what consumers resolve.
Pub ignores a dependency's lockfile, and a caret constraint does not pin
consumers to one version — raising `^14.4.0` to `^14.6.0` because the root lock
resolved 14.6.0 removes support for the Dart versions 14.4.0 was kept for. Align
a constraint upward only when a dependency change actually requires it, and
preserve the supported lower bound otherwise.

**Then look at what is still held back.** `dart pub outdated` (or
`flutter pub outdated`) lists every package whose declared constraint refuses
an available upgrade — the canonical example is `google_fonts` sitting on
`8.2.1` while `9.0.0` is out. Those are the upgrades this release did NOT take.

**The rule:** when a package could be upgraded but was not bumped
automatically, the publish **continues as normal** — do not block the release
on it — and you MUST file a GitHub chore issue for the available upgrades.
A publish that silently leaves upgrades on the table is not a smaller publish;
it is a publish nobody knows is stale. File the issue with the package names,
the current and available versions, and whether the constraint or a transitive
pin is what holds it.

Two corollaries worth remembering:

- **A `dart pub upgrade` that changes nothing is a signal, not a success.**
  If the constraint blocks the upgrade, bumping the constraint is the fix —
  and that is exactly the chore issue above.
- **Transitive holds are still chore material.** A package held only because
  a dependency pins it is not this repo's constraint to widen, but it is still
  an available upgrade a human should decide on.

This applies to every Dart/Flutter repo in the fleet. A repo whose publish
flow already runs the lockfile dance (see each repo's `PUBLISH.md`) still owes
the chore issue for whatever `pub outdated` reports.
<!-- dependency-bump-rule:end -->