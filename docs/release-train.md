# The framework release train

Issue: https://github.com/arrrrny/zuraffa/issues/2460 (the fleet release-train
unification; builds on arrrrny/zorphy#1120's `sip_cli` + `hooksman` convention)
and https://github.com/arrrrny/zuraffa/issues/2511 (every package on the
`8.0.0-dev.N` line is a train stop).

## What it is

The framework repositories release as ONE line:

```
zuraffa_core -> zuraffa_codegen -> zuraffa -> zuraffa_flutter -> zuraffa_ui -> zuraffa_agent -> zuraffa_browser_core -> zuraffa_browser_agent
```

The order is a topological claim, not a preference: a stop releases only
after every stop it depends on. `scripts/publish_fleet.sh`'s EDGES derives
`zuraffa_ui|zuraffa_flutter` from the inventory pubspecs (`zuraffa_ui` composes
`ZfaScope` and `ZuraffaAppRunner` from the facade, so it depends on
`zuraffa_flutter`), so `zuraffa_flutter` precedes `zuraffa_ui`. The published
7.x line carries the opposite edge (`zuraffa_flutter 7.6.1` depends on
`zuraffa_ui ^7.6.1`) — the two lines genuinely differ, and the manifest is the
v8 authority. `test/release/release_train_manifest_test.dart` grades the
manifest against the fleet EDGES, and against this documented order, so the
two cannot silently diverge again.

The v8 line adds `zuraffa_agent` (consumes the facade),
`zuraffa_browser_core` (consumes the facade, the Flutter facade and the UI
slot) and `zuraffa_browser_agent` (composes `zuraffa_agent` and
`zuraffa_browser_core`) as the last stops. `zuraffa_browser_core` publishes
to `pub.zuzu.dev`, so its stop carries a `pub_api` and the handoff wait polls
that registry instead of `--pub-api`. `zuraffa_browser_agent` is a DRAFT stop:
declared (with the same `pub_api`) so its order and registry are fixed, but
not published until the packages it composes settle.

Each repository used to own a different mechanism for that (a manual publish,
`release.sh`, the legacy `publish_fleet.sh`, a self-host gate, a tag-triggered
workflow), so a coordinator had to remember the order and the per-repo
invocation. `release-train.json` now declares the line in one place and
`scripts/release_train.sh` is the one sequencer over it.

## Files

- `release-train.json` — the manifest: the stops in topological order, the
  checkout each one lives in (`${DEV_ROOT}`), the release command each
  repository owns today (`null` + a `manual` note where none exists yet), the
  optional per-stop `pub_api` (the registry its handoff wait polls; default
  `--pub-api`, pub.dev), and the optional `final` whole-line gate that runs
  after the last stop (it names `${VERSION}`, so the parity gate certifies the
  line the train released instead of re-reading a checkout's `pubspec.yaml`).
  The shipped gate then runs `update_fleet.sh <version> --check` with
  `ZURAFFA_DEV_ROOT=${DEV_ROOT}`, so fleet carets and package metadata cannot
  remain outside the line that the train just published. This is a structural
  check, not a rewrite: consumer repositories adopt the exact latest train
  through `zci deps latest` or the reusable workflow's `enforce-latest` input.
  A run that recorded a manual stop (`--skip-manual`) skips that gate — the
  line is not certified — and reports `INCOMPLETE` instead of `PASS`;
  `--dry-run` prints the same decision.
- `scripts/release_train.sh` — the orchestrator. Per stop it enforces:
  1. **lockstep** — the checkout's `pubspec.yaml` version equals the train's
     version before that stop releases;
  2. **handoff** — after a release, the package at that version is live on
     the registry before the next stop resolves it (`--no-wait` to skip).
- `test/release/release_train_test.dart` — the hermetic seam: every stop's
  release command is a shell fixture appending to `$TRAIN_LOG`, so order,
  selection, version parity, per-stop registries, manual stops and
  stop-on-failure are graded without a publish, a sibling checkout or network
  access. It also pins the shipped manifest's stop order.
- `test/release/release_train_manifest_test.dart` — the order guard: grades
  `release-train.json` against `scripts/publish_fleet.sh`'s EDGES graph and
  against the order documented above, so a reorder that violates a declared
  dependency cannot land silently.
- `scripts/check_publish_order.sh` — the per-stop precondition (issue #2500):
  every upstream stop must be resolvable on the registry at the same version
  before `zuraffa` publishes. `scripts/publish.sh` runs it before it mutates
  anything; `--skip` does not bypass it.

## Running it

```bash
# from the zuraffa checkout (the fleet hub)
scripts/release_train.sh --dry-run       # print every stop's command
scripts/release_train.sh                # the whole line at this checkout's version
scripts/release_train.sh --from zuraffa  # resume at one stop
scripts/release_train.sh --only zuraffa_codegen --environment staging
scripts/release_train.sh --skip-manual  # record manual stops and continue
```

The same surface through sip:

```bash
sip run release train-dry-run
sip run release train
```

Sibling checkouts are read from `--dev-root`, `$DEV_ROOT` or
`$ZURAFFA_DEV_ROOT`, then `~/Developer`. The manifest's `${VERSION}`,
`${ENVIRONMENT}` and `${DEV_ROOT}` are expanded by the train.

## Historical snapshot (2026-12-21, 8.0.0-dev.58)

> Historical snapshot, not live state: the registry positions below were
> measured 2026-12-21 on the `8.0.0-dev.58` line. Current alignment is
> whatever `scripts/lockstep_release_gate.sh --gate parity` reports — that
> gate, not this page, is the source of truth.

- **The line is skewed**: at this checkout's `8.0.0-dev.58`,
  `scripts/lockstep_release_gate.sh --gate parity --version 8.0.0-dev.58`
  reports `FAIL (3 of 8 package(s) off the 8.0.0-dev.58 line)`:
  `zuraffa_ui`, `zuraffa_browser_core` and `zuraffa_ui_testing` still serve
  `8.0.0-dev.51` on their registries (measured 2026-12-21); the next train
  publish is what re-aligns them.
- **The parity gate grades the whole line (issue #2555)**: `zuraffa_ui_testing`
  is a federated package published from this repository's sibling
  `zuraffa_ui` (`packages/zuraffa_ui_testing`), and it now shares that
  repository's tag namespace in the gate instead of being ungraded.
- `zuraffa_flutter` owns its publish: `arrrrny/zuraffa_flutter#105` landed
  `scripts/publish.sh` (closing arrrrny/zuraffa_flutter#72), so the stop's
  release line is its own script. The `zuraffa` stop runs
  `./scripts/publish.sh ${VERSION} --skip-flutter`, so one package has one
  publisher; step 6 stays for a standalone facade release, and the flutter
  script's `v<VERSION>` tag guard is never raced by it.
- `zuraffa_ui` remains a manual stop (tag-triggered workflow,
  arrrrny/zuraffa#2454).
- `zuraffa_agent` is a stop; its federated packages publish through the
  tag-triggered workflow, and no release script exists yet. Its workspace
  lockstep finding is closed (arrrrny/zuraffa_agent#335, 2026-12-20): every
  workspace member is `8.0.0-dev.58` (measured 2026-12-21).
- `zuraffa_browser_core` is a stop on `pub.zuzu.dev`. It pins
  `zuraffa_ui: ^8.0.0-dev.58` (measured 2026-12-21): the `8.0.0-dev.49` ui
  pin is gone. Its release is still the tag-triggered workflow; the
  remainder is tracked by arrrrny/zuraffa_browser_core#107.
- `zuraffa_browser_agent` is the last stop and a DRAFT: it composes
  `zuraffa_agent` and `zuraffa_browser_core`, so both must be live before it
  releases, and its package has no pubspec in the fleet checkout yet
  (planning artifacts only). It declares `pub.zuzu.dev` as its registry and
  stays out of the parity gate until it publishes.
- The v8 companion plugins (`zuraffa_observability`, `zuraffa_auth`, …) still
  have to be published before `zik_zak` and `zuraffa_browser` resolve with zero
  `dependency_overrides`.

The parity gate grades the line's eight graded packages, each against the
registry it publishes to (`zuraffa_browser_core` on `pub.zuzu.dev`, the rest on
pub.dev), so a published stop cannot drift outside the gate that certifies the
line. The draft `zuraffa_browser_agent` stop joins the gate when it publishes.

Each of those is its own repository's task. When a repository adopts the sip
convention, its stop's `release` line becomes `sip run release …` in this
manifest and nothing else changes.
