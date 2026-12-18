# The 5-repo framework release train

Issue: https://github.com/arrrrny/zuraffa/issues/2460 (the fleet release-train
unification; builds on arrrrny/zorphy#1120's `sip_cli` + `hooksman` convention)

## What it is

The five framework repositories release as ONE line:

```
zuraffa_core -> zuraffa_codegen -> zuraffa -> zuraffa_flutter -> zuraffa_ui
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

Each repository used to own a different mechanism for that (a manual publish,
`release.sh`, the legacy `publish_fleet.sh`, a self-host gate, a tag-triggered
workflow), so a coordinator had to remember the order and the per-repo
invocation. `release-train.json` now declares the line in one place and
`scripts/release_train.sh` is the one sequencer over it.

## Files

- `release-train.json` — the manifest: the stops in topological order, the
  checkout each one lives in (`${DEV_ROOT}`), the release command each
  repository owns today (`null` + a `manual` note where none exists yet), and
  the optional `final` whole-line gate that runs after the last stop.
- `scripts/release_train.sh` — the orchestrator. Per stop it enforces:
  1. **lockstep** — the checkout's `pubspec.yaml` version equals the train's
     version before that stop releases;
  2. **handoff** — after a release, the package at that version is live on
     pub.dev before the next stop resolves it (`--no-wait` to skip).
- `test/release/release_train_test.dart` — the hermetic seam: every stop's
  release command is a shell fixture appending to `$TRAIN_LOG`, so order,
  selection, version parity, manual stops and stop-on-failure are graded
  without a publish, a sibling checkout or network access.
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

## The current state (2026-12-18)

- **Parity holds at `8.0.0-dev.49`**: `zuraffa_core`, `zuraffa_codegen`,
  `zuraffa`, `zuraffa_flutter` and `zuraffa_ui` are all published at it
  (pub.dev API; `zuraffa_codegen`'s `check_three_layer_version_sync.sh` is the
  three-Layer cross-check).
- **The .49 publishes were NOT in train order** (pub.dev `published`
  timestamps): codegen 05:43Z -> ui 06:13Z -> zuraffa 06:26Z -> flutter
  06:26Z -> **core 06:36Z (last)**. The order cannot be changed
  retroactively, so the next train publish must run through
  `scripts/release_train.sh`; `scripts/publish.sh` now refuses the zuraffa
  stop until core and codegen are live at the same version
  (`scripts/check_publish_order.sh`, issue #2500).
- `scripts/update_fleet.sh 8.0.0-dev.49 --check` still reports drift in
  sibling fleet repos (16 findings across six repos on 2026-12-18). Clearing
  them is the fleet-wide release workflow in `PUBLISH.md`, not a change this
  repository can carry; `update_fleet.sh`'s fleet list also omits
  `zuraffa_core` and `zuraffa_codegen`, so their alignment is each
  repository's task.
- `zuraffa_flutter` and `zuraffa_ui` have no release script to call, so they are
  `manual` stops;
- the v8 companion plugins (`zuraffa_observability`, `zuraffa_auth`, …) still
  have to be published before `zik_zak` and `zuraffa_browser` resolve with zero
  `dependency_overrides`.

Each of those is its own repository's task. When a repository adopts the sip
convention, its stop's `release` line becomes `sip run release …` in this
manifest and nothing else changes.
