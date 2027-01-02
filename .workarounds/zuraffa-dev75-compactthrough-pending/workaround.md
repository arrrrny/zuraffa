# Workaround: dev.75 JsonlDurableStorage.compactThrough regressed #2679 (drops pending WAL)

- **Issue**: https://github.com/arrrrny/zuraffa/issues/2734 (dev.75 re-emit durable-storage regressions umbrella; this is the `JsonlDurableStorage.compactThrough` member)
- **Guarded by**: `test/testing/durable_jsonl_compact_through_pending_test.dart` (regression for arrrrny/zuraffa#2679)
- **Related**: #2679 (the original fix: compactThrough must retain pending WAL records); dev.80 core retains pending (`r.sequence <= N && r.status != pending`), dev.75 does not.

## Why

Re-emitting the zuraffa facade on zuraffa_core 8.0.0-dev.75 regressed the
#2679 fix: the emitted `JsonlDurableStorage.compactThrough` (and the SQLite
backend it is documented alongside) now removes **every** record at/below the
boundary, pending included, instead of retaining pending records. The #2679
regression test fails on the dev.75 emit:

```
Expected: contains all of [1, 2]
Actual:   []
pending WAL records at/below the compaction boundary must be retained
```

The facade `lib/` is generated from dev.75 core, which itself drops pending in
`compactThrough` (no status filter), so this is a **dev.75 core/emit regression
of #2679**, not a facade logic bug and not test staleness — the assertion
encodes the correct #2679 contract. It cannot be fixed on the dev.75 pin
without re-emitting onto a core that retains pending (dev.80 does), so the
hand-written test is externalized (skipped with this marker) rather than the
generated facade being hand-patched (generated-file rule / STOP-ON-ROADBLOCK).

## What (test skipped)

- `test/testing/durable_jsonl_compact_through_pending_test.dart` — the single
  test is skipped with the inline `WORKAROUND(...)` marker naming this issue.
  `lib/` was NOT edited (generated). The test is otherwise correct; it fails
  only because of the dev.75 emit behavior above.

## Proper implementation plan

Re-emit the facade onto a zuraffa_core that retains pending in `compactThrough`
(dev.80 does: `sequence <= N && status != pending`), or land a core fix on
dev.75 and re-emit; then remove this `.workarounds` entry and the inline
marker and re-run the suite green. (Alternatively, if dev.75's drop-pending is
ever confirmed to be the intended contract, update the #2679 test/upstream
expectation explicitly — but dev.80 retaining pending indicates it is a
regression, not intended.)

## Exit criteria

The facade is re-emitted onto a core/build that retains pending WAL records in
`compactThrough` (dev.80, or a dev.75 core fix), the
`durable_jsonl_compact_through_pending_test` passes un-skipped, and this
`.workarounds` entry plus the inline `WORKAROUND(...)` marker are removed.