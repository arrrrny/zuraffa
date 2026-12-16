# The 5-repo framework release train

Issue: https://github.com/arrrrny/zuraffa/issues/2460 (the fleet release-train
unification; builds on arrrrny/zorphy#1120's `sip_cli` + `hooksman` convention)

## What it is

The five framework repositories release as ONE line:

```
zuraffa_core -> zuraffa_codegen -> zuraffa -> zuraffa_ui -> zuraffa_flutter
```

The order is a topological claim, not a preference: a stop releases only
after every stop it depends on. `scripts/publish_fleet.sh`'s EDGES (the
legacy v7 cascade) declares `zuraffa_flutter|zuraffa_ui`, and the published
7.x line carries the same edge (`zuraffa_flutter 7.6.1` depends on
`zuraffa_ui ^7.6.1`), so `zuraffa_ui` precedes `zuraffa_flutter`. The current
v8 checkouts declare no edge in either direction (`zuraffa_flutter` depends
on `zuraffa`, `zuraffa_ui` on `zuraffa_core`), so the conservative order is
valid for both graphs. `test/release/release_train_manifest_test.dart` grades
the manifest against the fleet EDGES, so the two cannot silently diverge
again.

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
  `release-train.json` against `scripts/publish_fleet.sh`'s EDGES graph, so a
  reorder that violates a declared dependency cannot land silently.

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

## The current state (2026-12-15)

The manifest is the unification seam, not the finished migration. Today:

- `zuraffa_core`, `zuraffa_codegen`, `zuraffa` and `zuraffa_ui` are on different
  `8.0.0-dev.N` versions, so the train's lockstep check fails until the line is
  aligned. `scripts/update_fleet.sh <version>` cannot do it alone: it aligns
  the package fleet (it accepts the `8.0.0-dev.N` prerelease line since
  #2471), and its fleet list omits `zuraffa_core` and `zuraffa_codegen`.
  Align the five checkouts at the train
  version directly — set `version:` in each checkout's `pubspec.yaml` (and the
  matching version constant, if the package carries one) to `8.0.0-dev.N`, then
  read them back:

  ```bash
  for repo in zuraffa_core zuraffa_codegen zuraffa zuraffa_flutter zuraffa_ui; do
    grep -H '^version:' "$DEV_ROOT/$repo/pubspec.yaml"
  done
  ```

  In `zuraffa` itself `pubspec.yaml` and `lib/src/version.dart` are generator
  output (AGENTS.md): align them through the codegen release, never by hand;
- `zuraffa_flutter` and `zuraffa_ui` have no release script to call, so they are
  `manual` stops;
- the v8 companion plugins (`zuraffa_observability`, `zuraffa_auth`, …) still
  have to be published before `zik_zak` and `zuraffa_browser` resolve with zero
  `dependency_overrides`.

Each of those is its own repository's task. When a repository adopts the sip
convention, its stop's `release` line becomes `sip run release …` in this
manifest and nothing else changes.
