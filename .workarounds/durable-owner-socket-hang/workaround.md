# Workaround: durable-owner-socket-hang

- **Slug**: `durable-owner-socket-hang`
- **Issue**: https://github.com/arrrrny/zuraffa_codegen/issues/1964
- **Status**: Active (waiting on upstream `arrrrny/zuraffa_codegen#1964` fix + facade re-emit)

## Why

In both `JsonlDurableStorage` and `SqliteDurableStorage` (`zuraffa@8.0.0-dev.66`),
the emitted `_acquireOwner` socket listener in:

- `lib/src/infrastructure/durable/jsonl_durable_storage/sync_outbox.dart`
- `lib/src/infrastructure/durable/sqlite_durable_storage/sync_outbox.dart`

calls `client.close().ignore()` on accepted owner-probe sockets without first
draining the inbound stream (`client.drain<void>().ignore()`). In Dart
`dart:io`, an unsubscribed accepted `Socket` keeps the Dart VM event loop
alive forever after a refused concurrent `open()` (`storage.lock_held`), even
after `probe.destroy()`, `storage.close()`, and `main()` return.

Because `lib/` is generated output owned by `arrrrny/zuraffa_codegen`, it must
not be hand-edited in this repository.

## What

- `example/bin/zuraffa_example.dart`: flushes `stdout`/`stderr` and calls
  `exit(0)` (or `exit(1)` when `runner.failed > 0`) after all `REQ-01..REQ-10`
  checks complete, so the self-verifying example runner terminates instead of
  hanging indefinitely after `ALL CHECKS PASSED`.
- All `REQ-04` assertions — including concurrent-open refusal
  (`storage.lock_held`), reopen durability, and double-close idempotency — still
  execute normally.

## Proper Implementation Plan

1. Fix `lib/src/core/builder/factories/durable_storage_container_emitters.dart`
   in `arrrrny/zuraffa_codegen` by calling `client.drain<void>().ignore();`
   immediately before `client.close().ignore();` inside `_acquireOwner`
   (order matters: calling `close()` before `drain()` still hangs).
2. Add the subprocess exit regression test specified in
   `arrrrny/zuraffa_codegen#1964`.
3. Re-emit `arrrrny/zuraffa` from the released `zuraffa_codegen` carrying the
   fix.

## Exit Criteria

- `arrrrny/zuraffa_codegen#1964` is merged, released, and re-emitted into
  `arrrrny/zuraffa`.
- Removing `exit(0)` / `exit(1)` and `workaroundIssue` from
  `example/bin/zuraffa_example.dart` lets `cd example && dart run` exit `0`
  naturally within 5 seconds after printing `ALL CHECKS PASSED`.
- Delete `.workarounds/durable-owner-socket-hang/` and update `REQ-04` in
  `EXAMPLE_PLAN.md` and `example/README.md` to `PASS`.
