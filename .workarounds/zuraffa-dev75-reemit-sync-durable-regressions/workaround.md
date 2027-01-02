# Workaround: dev.75 re-emit behavioral regressions in regenerated sync/durable storage

- **Issue**: https://github.com/arrrrny/zuraffa/issues/2734
- **Related**: #2730 (facade-emit regressions: sqlite commit forces committed,
  FileWalRows `_canonicalKeySlot` erase no-op), #2700 (generated smoke kill test
  emits stale `throwsA(StateError)` for the typed-Result runner).
- **Tracked by**: pool task 01574a30 (zuraffa #2722 facade bump to
  zuraffa_core 8.0.0-dev.75).

## Why

Re-emitting the zuraffa facade on zuraffa_core 8.0.0-dev.75 regenerates 60
lib/ files. Several regenerated sync/durable behaviors now fail hand-written
contract tests that passed on the dev.72 baseline. These are behavioral
regressions/changes in the dev.75 emit, not test staleness — the assertions
encode real contracts. Note: there is no `test/release/dependency_floor_test.dart`
requiring a dev.75 minimum — the committed constraint (`pubspec.yaml:13`,
`zuraffa_core: '>=8.0.0-dev.72 <9.0.0'`) permits dev.72, and
`test/release/emitted_core_pin_test.dart:102-119` only checks that the constraint
floor equals the locked core (dev.72). The dev.75 bump is a deliberate future
step (blocked by #2715 until the dev.75 durable-task regressions are fixed), not
something a floor test forces.

## What (skipped tests)

On the current dev.72 tree this PR does not re-emit to dev.75, so there are NO
inline `WORKAROUND(...)` markers in `test/` and none of these tests are skipped —
they are active and pass on dev.72:

- `test/sync/in_memory_sync_transport_test.dart` — "a seed lands in the history
  so a delta from v0 sees it" (line 159) is ACTIVE. The reported dev.75
  `remotePatches(cursor:'v0')` returning `Err` instead of `Ok` is zuerg #2734
  behavior, not current.
- `test/repository/store_bound_repository_proof_test.dart` — the
  `ZfaStoreAdapter conformance` group (line 327) and "the mirror reconciles to
  durable and the batch answers the error" are ACTIVE. The empty-mutation-set
  and empty-mirror behaviors are the reported dev.75 emit differences (#2734),
  not current.
- `test/testing/durable_owner_arbiter_test.dart` — "an abruptly closed probe
  never surfaces an unhandled socket error" (line 80) and "equal token timestamps
  back the claimant off" (line 110) are ACTIVE. The socket-probe→database-fence
  change is the reported dev.75 re-emit difference, not current.

Each of these would carry an inline `WORKAROUND(...)` marker naming #2734 only if
and when the facade actually re-emits on dev.75. On the current dev.72 tree they
are unskipped.

## Proper implementation plan

Fix the regenerated sync/durable emit on dev.75 in zuraffa_codegen / the
facade emit (or confirm the changed behaviors are intended and update the
affected conformance/arbiter expectations upstream). See #2734 for the
per-test evidence and expected vs actual.

## Exit criteria

#2734 lands and the regenerated behavior is fixed (or the contract tests are
updated upstream to the intended dev.75 behavior); remove the `WORKAROUND(...)`
markers and un-skip the tests, then re-run the full suite green.
