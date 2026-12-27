# zuraffa example

Offline, deterministic, self-verifying runnable example covering every primary
public symbol of `package:zuraffa/zuraffa.dart` (46 symbols) and
`package:zuraffa/zuraffa_testing.dart` (22 symbols), plus re-exports from
`zuraffa_core` and `zorphy_annotation`.

## Setup, Codegen & Run

```bash
cd example

# 1. Resolve local path dependency to the working copy (../)
dart pub get

# 2. Optional: regenerate the Zorphy v3 TaskItem entity
#    (build_runner 2.17+ no longer uses --delete-conflicting-outputs)
dart run build_runner build

# 3. Format & strict static analysis
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos

# 4. Run all REQ-01..REQ-10 checks offline (prints ALL CHECKS PASSED, exits 0)
dart run
```

All filesystem demos run inside an isolated temporary directory removed in
`finally`. Sync and socket link demos bind on loopback (`127.0.0.1:0`). Zero
external network calls or credentials are required.

## Feature × Public Surface × Assertion Matrix

| ID | Feature Area | Public Surface | Assertions Verified | Status |
| -- | ------------ | -------------- | ------------------- | ------ |
| `REQ-01` | Version, Re-exports & DI Bootstrap | `version`, `packageVersion`, `ZfaContainer`, `ZuraffaBootstrap`, `ZfaStartupReport` + `zuraffa_core` & 18 `zorphy_annotation` re-exports | Version parity with `../pubspec.yaml`, all re-exports resolve, `requireStore()` throws `ZfaMisuseError` before bootstrap, child container isolates bindings, double `dispose()` is idempotent | `PASS` |
| `REQ-02` | Core Service Providers | `ClockSchedulerProvider`, `SystemClockProvider`, `VirtualClockProvider`, `SeededRandomIdProvider`, `UuidRandomIdProvider`, `Sha256CryptoHashProvider`, `MapI18nProvider`, `InMemorySessionProvider`, `PersistedSessionProvider`, `ProcessIdempotencyOwnerProvider` | System vs fixed virtual clock + scheduler cancel/zero-period guard, deterministic seeded IDs, UUID v4 format, SHA-256 vector for `'zuraffa'`, i18n interpolation/plurals/overlay/fallback, persisted session seed copy & hydrate reload, boot ID ladder | `PASS` |
| `REQ-03` | File Rows & Key-Value Providers | `FileRowsReader`, `FileRowsWriter`, `FileKeyValueStoreProvider`, `InMemoryKeyValueStoreProvider` | Rows typedef round-trip, missing key returns `null`, persistence across reopen, corrupt WAL file surfaces typed `Err` (`key_value_store.read.failed`) | `PASS` |
| `REQ-04` | Durable Storage Backends | `JsonlDurableStorage`, `SqliteDurableStorage` | Single-owner lock refusal (`storage.lock_held`), journal/idempotency/outbox/task/checkpoint reopen durability & order, idempotent double `close()` | `WORKAROUND(arrrrny/zuraffa_codegen#1964)` |
| `REQ-05` | Store Data Sources & WAL Recovery | `InMemoryStoreDataSource`, `PersistentStoreRows`, `PersistentStoreDataSource`, `FileWalRows`, `FileWalStoreDataSource`, `WalCorruption`, `SqliteStoreDataSource` | CRUD parity across memory/FileWal/SQLite, strict decode rejects unknown field, reopen hydration, `WalCorruption(tornTail: true)` on tail & auto-repair on append, `tornTail: false` on interior corruption | `PASS` |
| `REQ-06` | Cross-Boundary Link Adapters | `InProcessZfaLink`, `IsolateZfaLinkAdapter`, `SocketZfaLinkAdapter` | FIFO frame delivery across in-process, isolate, and loopback TCP (`127.0.0.1:0`), idempotent double close and post-close send | `PASS` |
| `REQ-07` | Runtime Providers & Compute Pool | `AppVersionGateProvider`, `FeatureFlagProvider`, `ZfaConnectivityProvider`, `ZfaMarketContextProvider`, `IsolateComputePool`, `FileFlightRecorderArchive`, `ZfaFlightRecorderProvider` | Version/flag JSON persistence, connectivity `whenOnline` & transitions, market fan-out to services, non-overwriting flight bundles, isolate compute + typed `Err` after `close()` | `PASS` |
| `REQ-08` | Sync Transports & Coordinator | `InMemorySyncTransport`, `HttpJsonSyncTransport`, `GraphQLSyncTransport`, `ZfaSyncRegistration`, `ZfaSyncCoordinator`, `ZfaSyncOutcome`, `ZfaSyncEntityReport`, `ZfaSyncReport` | Push/pull & outbox drain over memory, loopback REST JSON, and loopback GraphQL; HTTP `500` and malformed JSON return typed `AppFailure` in `ZfaSyncEntityReport` | `PASS` |
| `REQ-09` | Fault Injectors & Lease Stealer | `FaultInjectingDataSource`, `ZfaIdempotencyStorageOp`, `FaultInjectingIdempotencyStorage`, `ZfaJournalStorageOp`, `FaultInjectingJournalStorage`, `ZfaOutboxStorageOp`, `FaultInjectingOutboxStorage`, `FaultInjectingProvider`, `ZfaTaskStorageOp`, `FaultInjectingTaskStorage`, `LeaseStealer` | Full `ZfaStoreOp` coverage, every `*Op` enum fault fires once & drains to 0, `tornWrite` forwards before throwing, `LeaseStealer` fences stale owner on renew & checkpoint | `PASS` |
| `REQ-10` | Proof Harness Builder, Refresh Cycle, Diff Gate & X-Ray | `RefreshCycleProof`, `RefreshCycleScenario`, `RefreshCycleScenarioProof`, `WorldDifferentialGate`, `ZfaProofHarnessBuilder`, `xrayExtensionPrefix`, `isXrayExtension`, `xrayExtensionOf`, `xrayExtensions`, `expectXrayCoherent`, `matchesXrayUiTree` | Empty proof suite certification, virtual-clock refresh cycle & wrong-count check, kill/restart memoized fetch & idempotent publish, differential parity & drift detection, X-Ray helpers & missing-child rejection | `PASS` |

## Notes

- `VirtualClockProvider` is a fixed-instant `ClockService` (no `advance()`
  method; `sleep()` completes immediately). Advancing virtual-clock tests use
  `ZfaVirtualClock` from `zuraffa_core` (demonstrated in `REQ-09` and `REQ-10`).
- `ZfaContainer.store` is a nullable getter; `ZfaContainer.requireStore()` is
  the method that throws `ZfaMisuseError` before bootstrap (`REQ-01`).
- `example/lib/src/task_item/task_item.dart` was scaffolded with
  `dart run zorphy:zorphy_cli create` and generated with `dart run build_runner build`.

## Known Gaps & Workarounds

- **`arrrrny/zuraffa_codegen#1964`** (`REQ-04`): In both
  `JsonlDurableStorage` and `SqliteDurableStorage`, `_acquireOwner` calls
  `client.close().ignore()` on accepted owner-probe sockets without first
  draining the inbound stream (`client.drain<void>().ignore()`). After a
  refused concurrent `open()` (`storage.lock_held`), the undrained server-side
  socket keeps the Dart VM alive forever after `main()` returns.
  - **Workaround in `example/bin/zuraffa_example.dart`**: flush stdout/stderr
    and call `exit(0)` (or `exit(1)` on failure) after all checks finish.
    All `REQ-04` assertions (including concurrent-open refusal and reopen
    durability) still run normally.
