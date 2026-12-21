# Chore #2332 — the lockstep release gate (ZFA-008)

Issue: https://github.com/arrrrny/zuraffa/issues/2332

## What was asked

Cut `zuraffa` `v8.0.0-dev.N` **in lockstep** with `zuraffa_core` /
`zuraffa_codegen` / `zuraffa_flutter`, with four gates green: `zfa self-host
verify --strict` (exit 0), the full `mutation_gate` (0 survivors), a
clean-consumer `pub get` smoke (zero analyzer / code_builder / dart_style /
vm_service / args transitive deps), and the tag itself. Acceptance:
`scripts/local_ci.sh` exits 0 + `dart pub publish --dry-run` clean.

`zuraffa` is the **emitted** Layer 3 facade: `pubspec.yaml`, `lib/` and
`test/smoke_test.dart` are all written by `zuraffa_codegen` and byte-locked by
`zfa self-host verify --strict`. A release is therefore not a version bump — it
is the codegen release dragging the whole line with it, and every gate above is
a check *on* that line. In this repo three of the four existed only as prose and
as inline CI YAML (`AGENTS.md` § "Planned / under review" records the gap:
"the release gate is not shipped"), and the fifth — the consumer resolve gate —
did not exist anywhere.

This chore ships the gates as one runnable command,
`scripts/lockstep_release_gate.sh`, and fixes the two release-integrity defects
the measurement found. The run it was measured with is recorded below.

## Measured this run — the dev.14 line is aligned

Every command below was run in a `/tmp` clone of `master` at `b254757c`
(`chore(release): re-emit at 8.0.0-dev.14`), Dart 3.14.0, with
`zuraffa_codegen 8.0.0-dev.14` activated and `zuraffa_core 8.0.0-dev.14`
resolved from the committed lock (refreshed: it pinned `dev.13` while
`pubspec.yaml` already said `^8.0.0-dev.14`, so a fresh clone resolved to a
different core than the committed tree did).

**parity** — the four packages serve one version and carry one tag:

```
$ scripts/lockstep_release_gate.sh --gate parity
== parity: every package of the 8.0.0-dev.14 line ==
  ✓ zuraffa 8.0.0-dev.14 v8.0.0-dev.14
  ✓ zuraffa_core 8.0.0-dev.14 v8.0.0-dev.14
  ✓ zuraffa_codegen 8.0.0-dev.14 v8.0.0-dev.14
  ✓ zuraffa_flutter 8.0.0-dev.14 v8.0.0-dev.14
lockstep parity: OK (4 packages at 8.0.0-dev.14, tagged v8.0.0-dev.14)
```

**verify** — the committed facade is exactly the emit:

```
$ scripts/lockstep_release_gate.sh --gate verify
== verify: the committed facade is byte-identical to the emit ==
self-host emit: zuraffa (5 capabilities) + zuraffa_flutter (5 bridges) -> ., <scratch>/zuraffa_flutter
self-host verify: OK (byte-identical)
```

**mutation** — exempt at the release commit, enforced on any `lib/` movement:

```
$ scripts/lockstep_release_gate.sh --gate mutation
== mutation: 100 % kill on the emitted lib/ ==
mutation_gate: no lib/ change in origin/master..HEAD — pass
```

**consumer** — a clean app resolving the facade drags none of the toolchain:

```
$ scripts/lockstep_release_gate.sh --gate consumer
== consumer: a clean app resolving zuraffa ^8.0.0-dev.14 ==
  ✓ analyzer — absent
  ✓ code_builder — absent
  ✓ dart_style — absent
  ✓ vm_service — absent
  ✓ args — absent
clean-consumer: OK (0 forbidden of analyzer code_builder dart_style vm_service args)
```

The resolved graph is nine packages — `zuraffa`, `zuraffa_core`,
`zorphy_annotation`, `crypto`, `uuid`, `fixnum`, `json_annotation`, `logging`,
`meta` — which is what the facade's own dependency contract implies; nothing in
the generated-code toolchain reaches a consumer.

**publish** — the one gate that is still red, and why:

```
$ scripts/lockstep_release_gate.sh --gate publish
== publish: dart pub publish --dry-run ==
  Package validation found the following potential issue:
  * It's strongly recommended to include a "homepage" or "repository" field in your pubspec.yaml
  Package has 1 warning.
publish --dry-run: FAIL (exit 65, 1 warning(s))
```

## What shipped

- **`scripts/lockstep_release_gate.sh`** — the five gates as one command
  (`parity`, `verify`, `mutation`, `consumer`, `publish`; `--gate` selects,
  `--tag` cuts this repo's tag once the line is green). `--parity-from` /
  `--deps-from` are the hermetic seams the suite drives.
- **`test/release/lockstep_release_gate_test.dart`** — the parity comparison,
  graded from fixtures through the `--parity-from` seam: an aligned line, a
  lagging package, a stale tag, a partial fixture (refused, never read as
  aligned), and the federated `zuraffa_ui_testing` resolving its tag from the
  `zuraffa_ui` repository (issue #2555). The exact-name forbidden-dependency
  check (`analyzer` must not read as `analyzer_plugin_shim`) is still ungraded
  by this suite.
- **`README.md`** — the install guide is now `zuraffa: ^8.0.0-dev.14`; it still
  advertised `^8.0.0-dev.2`, twelve prereleases behind the line, against
  `PUBLISH.md`'s rule that the install guide moves in the same change.
- **`pubspec.lock`** — refreshed to the `zuraffa_core 8.0.0-dev.14` the
  committed `pubspec.yaml` already declared.

## The two pub-validation warnings, and who owns each

`dart pub publish --dry-run` is a release gate here, and it fails on a
**warning** (exit 65), not only on an error. At `8.0.0-dev.14` it reported two:

1. **`.zfa/receipts/downstream.v1.json` is checked in while `.gitignore`
   declares `.zfa/` generated.** Fixed here: `.gitignore` now ignores the
   directory's *contents* and re-includes that one receipt (it is a deliberate
   record — `tool/record_downstream_receipt.dart` pins the published line a
   release claim was measured against), and `.pubignore` keeps `.zfa/` out of
   the archive. Two warnings → one. The record later moved to
   `.zfa/manifests/downstream.v1.json` (zuraffa#2507): the proof chain owns
   `.zfa/receipts/` and grades a foreign `*.json` there as receipt drift.
2. **No `homepage`/`repository` in `pubspec.yaml`.** Not fixable in this repo:
   the emitter owns that file. Adding the field by hand is erased by the next
   `zfa self-host emit` and the tree still verifies byte-identical, which is the
   proof: filed as `arrrrny/zuraffa_codegen#267`.

So the acceptance's second half ("`dart pub publish --dry-run` clean") is met
for this repo's share and **blocked on the emitter** for the rest. The gate
reports that as a failure rather than rounding it to green — a release gate that
can be talked into passing is the defect this chore exists to remove.

## Cutting the next `dev.N`

The line moves when `zuraffa_codegen` publishes `dev.N`: the facade re-emits at
that version (the emitter writes `pubspec.yaml`, so there is nothing to bump by
hand), and the release commit is the emit plus this gate's output.

```bash
scripts/lockstep_release_gate.sh --tag      # all five gates, then v<version>
```
