# Chore #2367 — how the per-axis ZFA chain lands (self-host emit is atomic across the five axes)

Issue: https://github.com/arrrrny/zuraffa/issues/2367

## What was asked

`zfa self-host emit` (the hosted `zuraffa_codegen` package) composes all five
Layer 3 axis factories in one call, and `zfa self-host verify --strict`
byte-locks the **whole** emitted tree — an extra file, a missing file or an
edited file is drift (exit 3). The v8 Layer 3 chain is written as a strictly
sequential per-axis sequence (`arrrrny/zuraffa#2324` epic: ZFA-001 `#2325` →
ZFA-002 `#2326` → ZFA-003 `#2327` → ZFA-004 `#2328` → ZFA-005 `#2329` →
ZFA-006 `#2330` → ZFA-007 `#2331` → ZFA-008 `#2332`), each step expected to land
on its own at a 100% mutation gate. It cannot: the first step that moves the pin
takes the entire facade with it. The issue asks for a **decision** between

1. making emission axis-selectable (`zfa self-host emit --axes …`, with
   `verify --strict` grading the same selection from a committed manifest), and
2. re-cutting the DAG so one issue owns the full five-axis regeneration.

This is a **metadata-only chore**. No emitted facade and no runtime source is
changed here: the deliverable is the decision, the dependency edge it implies,
and this record. The repo's `.specify/chores/` directory is gitignored, so the
record lives under `docs/`, as chore #2264's does.

## Re-measured this run

The pin was temporarily raised `8.0.0-dev.7` → `8.0.0-dev.12` in
`tool/zfa_self_host_gate/pubspec.yaml` and reverted before the commit (a pin bump
without axis support is the 37-file drift below, not a shippable change).
Commands run from `tool/zfa_self_host_gate/`.

There is no axis flag to reach for:

```
$ dart run zuraffa_codegen:zfa self-host emit --axes capability --zuraffa <tmp>/za --zuraffa-flutter <tmp>/zf
exit=2
self-host: unknown option --axes
--> fix: run `zfa self-host --help`
```

A full emit at dev.12, and the size of what it produces:

```
$ dart run zuraffa_codegen:zfa self-host emit --zuraffa <tmp>/zuraffa --zuraffa-flutter <tmp>/zuraffa_flutter
self-host emit: zuraffa (9 capabilities) + zuraffa_flutter (5 bridges) -> …

$ find <tmp>/zuraffa/lib -name '*.dart' | wc -l
26
$ find <tmp>/zuraffa/lib -name '*.dart' -exec cat {} + | wc -l
2172
```

Verifying the **committed** dev.7 facade against the dev.12 emitter is drift in
every file of the tree:

```
$ dart run zuraffa_codegen:zfa self-host verify --strict \
    --zuraffa <repo>/zuraffa --zuraffa-flutter <tmp>/zuraffa_flutter
exit=3
self-host verify: DRIFT in 37 file(s):
  zuraffa/lib/src/capabilities/app_update_adapter.dart
  … (the nine committed capability adapters, the eight new providers,
     di/ · infrastructure/durable/ · link/ · persistence/ · testing/,
     lib/zuraffa.dart, lib/zuraffa_testing.dart, pubspec.yaml, test/smoke_test.dart)
--> fix: run `zfa self-host emit` to regenerate
```

> The capability sources named in that dev.7 listing now live under
> `lib/src/data/providers/`; the transcript is kept as the historical drift
> record.

Verifying the **fresh** emit is byte-identical, and the emitted package is sound
(nothing here is broken code — the gates are what the change has to satisfy):

```
$ dart run zuraffa_codegen:zfa self-host verify --strict \
    --zuraffa <tmp>/zuraffa --zuraffa-flutter <tmp>/zuraffa_flutter
exit=0
self-host verify: OK (byte-identical)

$ cd <tmp>/zuraffa && dart pub get && dart analyze lib && dart test -j 2
Analyzing lib...  No issues found!
00:00 +2: All tests passed!
```

Committed set vs emitted set: **10 lib files → 26** (`capabilities` 8,
`persistence` 4, `infrastructure/durable` 2, `link` 3, `di` 3, `testing` 4,
barrels 2). The two durable drivers alone are 1013 of the 2172 lines.

## Why no single axis can land green (the three constraints, in-tree)

- `test/release/mutation_scope_inventory_test.dart:75` — "A file missing here is
  never swept, so its mutants are neither killed nor reported": every
  `zuraffa/lib` source **not** listed in `mutation-scope.xml` fails the suite, so
  a partial facade cannot be "scoped down" to the axis being added.
- `.github/workflows/ci.yaml:197-198` — the 6-shard `mutation_gate_shards` job
  turns `required=true` when the PR diff touches `^(zuraffa/lib/|zuraffa/test/|
  …|mutation-scope\.xml$|scripts/mutation_gate\.sh$)`, and each shard grades its
  slice through `scripts/mutation_gate.sh` (`.github/workflows/ci.yaml:245-253`).
- `scripts/mutation_gate.sh:6,10-11` — "enforced, not baselined … it fails
  closed — a missing, stale or gapped report is a gap, never an assumption":
  there is no exemption/baseline mechanism to carry a not-yet-tested axis.

So the PR that adds one axis must also carry 100 %-kill paired tests for every
other axis already in the tree. At dev.7 that is only the capability axis, and
the pin bump **replaces** it (9 adapters → 8 providers) — which is the decisive
fact below.

## Decision — option 1, and the axis whose files the pin moves lands first

**Option 1: make emission axis-selectable, and grade the same selection.**

Filed as `arrrrny/zuraffa_codegen#201` (`feat(self-host): axis-selectable emit +
verify (--axes) so one Layer 3 axis can land on its own`), with the measured
evidence above and these acceptance criteria: `emit --axes capability` writes
only that axis; `emit` with no `--axes` stays byte-identical to today's output;
the committed manifest drives `verify --strict` with no flag, and with no
committed selection all five axes are graded; `verify --strict --axes <subset>`
grades exactly that subset (unselected axes are neither expected nor drift), and
is **rejected** (exit 2, naming the omitted axis) when the subset drops an axis
the committed manifest selects — so a narrower flag can never report success
while a committed axis has drift; an unknown axis exits 2; 100 % mutation gate on
the touched files.

**Landing order changes: the capability axis goes first.** The dev.7 → dev.12
delta *is* the capability-axis rewrite — the drift list proves the emitter no
longer produces the nine committed `*_adapter.dart` files and instead produces
eight `*_provider.dart` ones (Clock, RandomId ×2, CryptoHash, I18n ×2, Session
×2) — which is exactly ZFA-004's stated scope. Every other axis is then a pure
addition under an unchanged pin. So the executable order is

```
capability (ZFA-004 #2328) → persistence (ZFA-003 #2327) → link (ZFA-005 #2329)
  → DI (ZFA-006 #2330) → testing (ZFA-007 #2331) → lockstep release (ZFA-008 #2332)
```

With `tool/zfa_self_host_gate/pubspec.yaml` pinning the committed axis set (the
`axes:` key the codegen CLI consumes), each step in that order touches only its
own files plus the barrel, `pubspec.yaml`, `mutation-scope.xml` and the `axes:`
list — a reviewable PR with a 100 %-kill test set for one axis, not five.

## Why not option 2

Folding ZFA-003…ZFA-007 into one issue means one PR carrying all 26 emitted files
and 100 %-kill paired tests for five axes — 2172 lines, 1013 of them the durable
storage drivers — in a single change gated by the same aggregate sweep. That is
the shape the fleet already knows fails: the sweep is a fixed six-way shard
fan-out (`mutation_gate_shards`, matrix `[0..5]`) and neither it nor the
`mutation_gate` aggregate carries a `timeout-minutes` in
`.github/workflows/ci.yaml:150-319`, so each shard is bounded only by GitHub's
default 360-minute job cap. Five axes' worth of new sources in one scope makes
every shard's slice proportionally larger, so exhausting that cap is a **risk
this record does not claim as measured** — the shards run in parallel and the
aggregate job only unions their artifacts, so no shard is shown to overrun the
cap today. What the coupling does establish is that one axis' overrun holds the
other four, and the change is unreviewable regardless. It also throws away the
per-axis release notes and per-axis attribution the epic exists to provide, and
it does not reduce the test-writing work. Fix it once, at the package level.

## What this run changed (metadata only)

`Depends on:` edges, written into the issue bodies as **issue metadata, outside
this PR's diff** — the commit carries this record alone. Each "after" below was
read back from the live body (`gh api repos/arrrrny/zuraffa/issues/<n>`) while
revising this record, so it states a verified edit, not one this diff performs:

| Issue | Before | After |
|-------|--------|-------|
| #2328 ZFA-004 capability | `Depends on: arrrrny/zuraffa#2327` | `Depends on: arrrrny/zuraffa#2326, arrrrny/zuraffa_codegen#201` |
| #2327 ZFA-003 persistence | `Depends on: arrrrny/zuraffa#2326` | `Depends on: arrrrny/zuraffa#2328, arrrrny/zuraffa_codegen#201` |
| #2329 ZFA-005 link | `Depends on: arrrrny/zuraffa#2328` | `Depends on: arrrrny/zuraffa#2327, arrrrny/zuraffa_codegen#201` |
| #2330 ZFA-006 DI | `Depends on: arrrrny/zuraffa#2329` | `Depends on: arrrrny/zuraffa#2329, arrrrny/zuraffa_codegen#201` |
| #2331 ZFA-007 testing | `Depends on: arrrrny/zuraffa#2330` | `Depends on: arrrrny/zuraffa#2330, arrrrny/zuraffa_codegen#201` |

Those edges are **not in force until they are re-pointed onto the minted pool
rows**, and this run does not assume the body sync does it: the pool applies a
row's set from the body on a **best-effort** post-mint sync, not
unconditionally — an operator edit wins over the body, a write that would create
a cycle is refused and retried, and terminal rows are never re-synced
(`_depSyncSkipStatuses = {running, dispatched, inReview, done, failed,
cancelled}`, forklift `lib/src/agent/issue_poller.dart:1127`). At review time
all five rows still carried the superseded sets, `#2328`'s row waiting on
`#2327` while `#2327`'s body waits on `#2328` — the deadlock this record exists
to remove, one layer below it:

| Issue | Minted row | `dependencies` on the row | What the body declares |
|---|---|---|---|
| #2328 ZFA-004 | `ecd64ee5-efad-426e-beaa-e111796e75b8` | `arrrrny/zuraffa#2327` | `#2326, codegen#201` |
| #2327 ZFA-003 | `9aa86726-cda3-478b-adf8-54a4f1375230` | `codegen#192, codegen#201` | `#2328, codegen#201` |
| #2329 ZFA-005 | `d7d7ba47-ca9e-423f-bb02-46bc382ecfa8` | `arrrrny/zuraffa#2328` | `#2327, codegen#201` |
| #2330 ZFA-006 | `9c4c7c88-1ec2-4cc1-a09e-35f636a6aed8` | `arrrrny/zuraffa#2329` | `#2329, codegen#201` |
| #2331 ZFA-007 | `d85bb71e-1197-4fec-b0b7-545ad5886026` | `arrrrny/zuraffa#2330` | `#2330, codegen#201` |

Re-pointing is a replace write per row: the stored set becomes exactly what the
call sends, `[]` clears it and releases at once, and an omitted `source` stamps
the write as an operator edit — which then wins over the next body sync. So the
rows are corrected explicitly rather than waited for, one call per row; a row
left alone keeps honouring the old order:

```bash
curl -s -X POST "$POOL_URL/tasks/9aa86726-cda3-478b-adf8-54a4f1375230/dependencies" \
  -H "Authorization: Bearer $POOL_TOKEN" -H 'Content-Type: application/json' \
  -d @- <<'JSON'   # #2327 — replace semantics
{"dependencies": ["arrrrny/zuraffa#2328", "arrrrny/zuraffa_codegen#192", "arrrrny/zuraffa_codegen#201"]}
JSON
```

`arrrrny/zuraffa_codegen#192` stays in that set on purpose: it is the
persistence prerequisite (emitted `_persist` is a no-op, `load()` decodes an
empty snapshot, still OPEN), and the `Depends on:` line above — a body this run
does not re-open — omits it, so the replace write is the only place it is
pinned. Dropping it here would release the persistence axis before the behavior
it emits works.

`#2326` is CLOSED, so the ZFA-004 edge on it is satisfied; `#2332` (ZFA-008
release) is unchanged — it depends on `#2331` and inherits the chain. No cycle
is introduced: `#2328 → #2327 → #2329 → #2330 → #2331`.

### Supersedes: the prose mirrors still encode the old chain

Only the machine `Depends on:` line was rewritten. Four prose statements still
read in the superseded order, so **this record — not an issue header — is the
single source of truth for the landing order** until they are refreshed in the
same metadata write:

| Where | Still says | The order this record fixes |
|---|---|---|
| `#2328` header | `Requires: ZFA-003 (#2327) \| Unblocks: ZFA-005` | requires `#2326` + `codegen#201`; unblocks `#2327` (ZFA-003) |
| `#2327` header | `Requires: ZFA-002 (#2326) \| Unblocks: ZFA-004` | requires `#2328` (ZFA-004) + `codegen#201`; unblocks `#2329` (ZFA-005) |
| `#2329` header | `Requires: ZFA-004 (#2328) \| Unblocks: ZFA-006` | requires `#2327` (ZFA-003) + `codegen#201`; unblocks `#2330` (ZFA-006) |
| `#2324` epic | `Execution: STRICTLY SEQUENTIAL` … `ZFA-003 (persistence) → ZFA-004 (capabilities)` | `ZFA-002` → `ZFA-004 (capability)` → `ZFA-003 (persistence)` → `ZFA-005` … |

A reader who trusts a header block waits on the wrong step — exactly the failure
mode this record exists to end. The three headers and the epic's order sentence
belong to the same metadata write as the `Depends on:` edges above.

## Acceptance criteria — result

- [x] The conflict is re-measured on this checkout rather than quoted: 26 files /
      2172 lines emitted at dev.12, `DRIFT in 37 file(s)` (exit 3) against the
      committed facade, `OK (byte-identical)` (exit 0) against a fresh emit, and
      `--axes` rejected with exit 2 today.
- [x] One of the two options is chosen, with the reason the other one fails.
- [x] The chosen option has an owner outside this repo and a declared edge:
      `arrrrny/zuraffa_codegen#201` (OPEN — the `--axes` capability itself),
      carried by every axis issue that depends on it. Read from the five live
      bodies, which this PR does not touch: the edge is verified, not asserted,
      and the body edits that carry it are issue metadata this diff never
      contains.
- [x] The axis that can actually go first is named, and the chain order the
      edges encode is the one that lands — not the order that reproduces this
      deadlock.
- [x] The decision is recorded in the repo (this file); no generated file, no
      emitted facade and no runtime source is touched.

## What this run deliberately did NOT do

- **Did not bump the pin.** dev.12 against the committed facade is 37-file
  drift; the pin moves with the first axis PR that can select an axis.
- **Did not implement `--axes` here.** It is `zuraffa_codegen`'s CLI; the
  decision record and the filed issue are this repo's side of it.
- **Did not touch the emitted persistence behavior gap**
  (`arrrrny/zuraffa_codegen#192`, no-op `_persist` / empty `load()`), which the
  issue keeps out of scope.
