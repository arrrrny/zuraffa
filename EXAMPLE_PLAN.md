---
schema_version: 1
repo: arrrrny/zuraffa
layout: multi-package
primary_package: zuraffa@8.0.0-dev.72
generated_from_commit: 6442d822f
existing_example_status: stub
packages:
  - name: zuraffa
    path: .
    kind: dart
    example_dir: example
    entrypoint: example/bin/zuraffa_example.dart
total_requirements: 10
---

# Example Plan — zuraffa

## 1. Package Mission, Ecosystem Role & Repo Rules

- **Mission**: `zuraffa` is the Layer 3 pure-Dart runtime facade generated from `zuraffa_core` by `zuraffa_codegen`. It provides concrete batteries-included adapters (clock, UUID/seeded ID, SHA-256 hash, i18n, session, scheduler, file/memory key-value, SQLite/JSONL durable storage, WAL/SQLite/in-memory store data sources, HTTP/GraphQL/in-memory sync transports, isolate/socket/in-process links, flight recorder archive, isolate compute pool) plus the `zuraffa_testing.dart` fault-injection, refresh-cycle, differential-gate, and X-Ray test harness.
- **Ecosystem role**: Layer 3 generated facade (`arrrrny/zuraffa#2259`), re-exporting `package:zuraffa_core/durable.dart`, `package:zuraffa_core/runtime.dart`, `package:zuraffa_core/testing.dart` (via `zuraffa_testing.dart`), and 18 core symbols from `package:zorphy_annotation/zorphy_annotation.dart`. Upstream deps: `crypto`, `http`, `sqlite3`, `uuid`, `zorphy_annotation: ^3.11.8`, `zuraffa_core: '>=8.0.0-dev.72 <9.0.0'`. Downstream consumer: `zuraffa_flutter` and every Zuraffa v8 application.
- **Package & barrel inventory**:
  - Package: `zuraffa@8.0.0-dev.72` (path `.`, SDK `^3.14.0`, zero CLI executables)
  - Public barrels (2):
    - `lib/zuraffa.dart` (46 primary symbols; re-exports `zuraffa_core/durable.dart`, `zuraffa_core/runtime.dart`, and 18 symbols from `zorphy_annotation`)
    - `lib/zuraffa_testing.dart` (22 primary symbols; re-exports `zuraffa_core/testing.dart`)
- **Mandatory repo rules** (from `AGENTS.md` and `~/.agents/AGENTS.md`):
  - **No hand-written `lib/` changes**: `lib/` is generated output from `zuraffa_codegen`; any runtime defect must be reported against `arrrrny/zuraffa` or fixed upstream in `zuraffa_core` / `zuraffa_codegen`.
  - **Misfire rule**: STOP on the first misfire, file an issue on the owning GitHub repo (`arrrrny/<repo>`), apply a minimal isolated workaround in `example/`, and link the issue.
  - **Zorphy v3 generation**: never hand-write `$Entity` specs or edit `*.zorphy.dart` files; use `zorphy create` / `zfa entity create` + `build_runner`.
  - **Spelling rule**: GitHub owner is `arrrrny` (exactly four `r`s).

## 2. Current Example Audit & Pub.dev Compliance Gap

| Check | Current State | Required Target | Gap? |
| ----- | ------------- | --------------- | ---- |
| Example directory location | `example/` at repo root (contains stale `android/`, `ios/` shells and `.dart_tool/`) | Clean pub.dev-discoverable pure-Dart `example/` | Yes |
| `example/pubspec.yaml` | **Missing** | `publish_to: none` + `zuraffa: {path: ../}` (+ `zorphy_annotation`, `zorphy`, `build_runner` if generating a demo entity) | Yes |
| `example/README.md` | Stub (151 bytes; 5-line comment snippet) | Full feature × surface × assertion table + run commands | Yes |
| Entrypoint (`example/bin/zuraffa_example.dart`) | **Missing** (0 Dart files) | Self-verifying runnable demo exiting non-zero on failure | Yes |
| Headless verification test | Not applicable (pure Dart package) | `dart run` exiting 0 with `ALL CHECKS PASSED` | Yes |
| Primary API coverage | `0 / 68` primary symbols (`0 / 46` `zuraffa.dart`, `0 / 22` `zuraffa_testing.dart`) | `68 / 68` primary symbols (100%) | Yes |

## 3. Execution & Verification Harness

```bash
cd example
# 1. Resolve local path dependency to working copy
dart pub get

# 2. Optional code generation if example defines a real Zorphy v3 entity for store/sync demos
dart run build_runner build --delete-conflicting-outputs

# 3. Format & static analysis
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos

# 4. Run self-verifying example
dart run
```

- **Exit-code & output contract**: Prints `[PASS] REQ-XX: <title>` for each requirement, `[WORKAROUND arrrrny/<repo>#N]` or `[BLOCKED arrrrny/<repo>#N]` if an issue was filed, and ends with `ALL CHECKS PASSED` (exit 0). Any unexpected assertion failure exits non-zero.
- **Offline determinism strategy**: All filesystem demos (`FileKeyValueStoreProvider`, `PersistedSessionProvider`, `JsonlDurableStorage`, `SqliteDurableStorage`, `FileWalStoreDataSource`, `PersistentStoreDataSource`, `SqliteStoreDataSource`, `FileFlightRecorderArchive`) use an isolated `Directory.systemTemp.createTempSync('zuraffa_example_')` cleaned up in `finally`. `HttpJsonSyncTransport` and `GraphQLSyncTransport` talk to an in-process loopback `HttpServer.bind(InternetAddress.loopbackIPv4, 0)`. `SocketZfaLinkAdapter` binds on `127.0.0.1:0`. Zero external internet or credentials.

## 4. Exhaustive Requirements Matrix

| ID | Package / Barrel | Feature Area | Public Surface | Core Assertions | Status |
| -- | ---------------- | ------------ | -------------- | --------------- | ------ |
| REQ-01 | `zuraffa` / `zuraffa.dart` | Version, Re-exports & DI Bootstrap | `version`, `packageVersion`, `ZfaContainer`, `ZuraffaBootstrap`, `ZfaStartupReport` | Version parity, re-exports resolve, bootstrap + child container + dispose | PASS |
| REQ-02 | `zuraffa` / `zuraffa.dart` | Core Service Providers | `ClockSchedulerProvider`, `SystemClockProvider`, `VirtualClockProvider`, `SeededRandomIdProvider`, `UuidRandomIdProvider`, `Sha256CryptoHashProvider`, `MapI18nProvider`, `InMemorySessionProvider`, `PersistedSessionProvider`, `ProcessIdempotencyOwnerProvider` | Deterministic virtual clock/IDs, SHA-256 vector, i18n lookup, persisted session reload | PASS |
| REQ-03 | `zuraffa` / `zuraffa.dart` | File Rows & Key-Value Providers | `FileRowsReader`, `FileRowsWriter`, `FileKeyValueStoreProvider`, `InMemoryKeyValueStoreProvider` | Rows write/read round-trip, KV persistence across reopen, delete/missing returns null | PASS |
| REQ-04 | `zuraffa` / `zuraffa.dart` | Durable Storage Backends | `JsonlDurableStorage`, `SqliteDurableStorage` | Both backends satisfy journal/idempotency/outbox/task reopen durability | WORKAROUND(#1964) |
| REQ-05 | `zuraffa` / `zuraffa.dart` | Store Data Sources & WAL Recovery | `InMemoryStoreDataSource`, `PersistentStoreRows`, `PersistentStoreDataSource`, `FileWalRows`, `FileWalStoreDataSource`, `WalCorruption`, `SqliteStoreDataSource` | CRUD + reopen persistence, `WalCorruption` raised/reported on corrupt record | PASS |
| REQ-06 | `zuraffa` / `zuraffa.dart` | Cross-Boundary Link Adapters | `InProcessZfaLink`, `IsolateZfaLinkAdapter`, `SocketZfaLinkAdapter` | Ordered delivery across in-process, isolate, and loopback socket; idempotent close | PASS |
| REQ-07 | `zuraffa` / `zuraffa.dart` | Runtime Providers & Compute Pool | `AppVersionGateProvider`, `FeatureFlagProvider`, `ZfaConnectivityProvider`, `ZfaMarketContextProvider`, `IsolateComputePool`, `FileFlightRecorderArchive`, `ZfaFlightRecorderProvider` | Gate/flag/connectivity/market contracts, isolate compute result, flight archive reload | PASS |
| REQ-08 | `zuraffa` / `zuraffa.dart` | Sync Transports & Coordinator | `InMemorySyncTransport`, `HttpJsonSyncTransport`, `GraphQLSyncTransport`, `ZfaSyncRegistration`, `ZfaSyncCoordinator`, `ZfaSyncOutcome`, `ZfaSyncEntityReport`, `ZfaSyncReport` | Push/pull over memory + loopback HTTP/GraphQL, structured entity report & outcome | PASS |
| REQ-09 | `zuraffa` / `zuraffa_testing.dart` | Fault Injectors & Lease Stealer | `FaultInjectingDataSource`, `ZfaIdempotencyStorageOp`, `FaultInjectingIdempotencyStorage`, `ZfaJournalStorageOp`, `FaultInjectingJournalStorage`, `ZfaOutboxStorageOp`, `FaultInjectingOutboxStorage`, `FaultInjectingProvider`, `ZfaTaskStorageOp`, `FaultInjectingTaskStorage`, `LeaseStealer` | Every `*Op` fault consumed once, `LeaseStealer` forces conflict, core testing re-export | PASS |
| REQ-10 | `zuraffa` / `zuraffa_testing.dart` | Proof Builder, Refresh Cycle, Diff Gate & X-Ray | `RefreshCycleProof`, `RefreshCycleScenario`, `RefreshCycleScenarioProof`, `WorldDifferentialGate`, `ZfaProofHarnessBuilder`, `xrayExtensionPrefix`, `isXrayExtension`, `xrayExtensionOf`, `xrayExtensions`, `expectXrayCoherent`, `matchesXrayUiTree` | Refresh cycle proof passes, diff gate matches/flags drift, X-Ray helpers verify tree | PASS |

### REQ-01: Facade Version, Core Re-exports & DI Bootstrap

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `version`, `packageVersion`, `ZfaContainer`, `ZuraffaBootstrap`, `ZfaStartupReport` (+ re-exports from `zuraffa_core/durable.dart`, `zuraffa_core/runtime.dart`, and 18 `zorphy_annotation` symbols)
- **Scenario to Implement**: Assert `version == packageVersion`, verify re-exported core symbols (`Result`, `AppFailure`, `ZfaStore`, `ZorphyEntity`) are directly visible from `package:zuraffa/zuraffa.dart`, boot `ZuraffaBootstrap.run`, inspect `ZfaStartupReport`, fork a child `ZfaContainer`, and dispose cleanly.
- **Assertions Required**:
  - `version` and `packageVersion` match `8.0.0-dev.72`.
  - `ZfaContainer.store` before bootstrap throws `ZfaMisuseError`.
  - Child container shadows overridden binding without mutating parent.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Layer 3 `version` constant lagging `pubspec.yaml` version after a release bump.
  - Missing `show` symbol in `zorphy_annotation` re-export list breaking generated entities.

### REQ-02: Service Providers (Clock, ID, Crypto, i18n, Session, Scheduler & Owner)

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `ClockSchedulerProvider`, `SystemClockProvider`, `VirtualClockProvider`, `SeededRandomIdProvider`, `UuidRandomIdProvider`, `Sha256CryptoHashProvider`, `MapI18nProvider`, `InMemorySessionProvider`, `PersistedSessionProvider`, `ProcessIdempotencyOwnerProvider`
- **Scenario to Implement**: Exercise system vs virtual clock + `ClockSchedulerProvider` task firing on advance, compare deterministic `SeededRandomIdProvider` vs unique `UuidRandomIdProvider`, verify `Sha256CryptoHashProvider` against a known SHA-256 test vector, resolve localized keys with `MapI18nProvider`, persist and reload a session via `PersistedSessionProvider` (and compare with `InMemorySessionProvider`), and read `ProcessIdempotencyOwnerProvider`.
- **Assertions Required**:
  - Two `SeededRandomIdProvider` instances with identical seed yield identical ID sequences.
  - `Sha256CryptoHashProvider` matches standard SHA-256 digest of `'zuraffa'`.
  - `PersistedSessionProvider` survives recreation pointing at the same file/KV store.
- **Battle-Test Probes (Likely Real Gaps)**:
  - `PersistedSessionProvider` returning stale cached state instead of reading persisted mutations.
  - `MapI18nProvider` throwing raw error on missing translation key.

### REQ-03: File Rows & Key-Value Store Providers

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `FileRowsReader`, `FileRowsWriter`, `FileKeyValueStoreProvider`, `InMemoryKeyValueStoreProvider`
- **Scenario to Implement**: Write/read structured rows with `FileRowsWriter`/`FileRowsReader` in a temp dir and run identical put/get/remove/reload checks on both `InMemoryKeyValueStoreProvider` and `FileKeyValueStoreProvider`.
- **Assertions Required**:
  - `FileKeyValueStoreProvider` persists values across fresh instances on the same temp file.
  - Missing keys return `null`; removing an absent key is a safe no-op.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Corrupt JSON file crashing `FileKeyValueStoreProvider` instead of returning a typed `AppFailure`.

### REQ-04: Durable Storage Backends (JSONL & SQLite)

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `JsonlDurableStorage`, `SqliteDurableStorage`
- **Scenario to Implement**: Open both `JsonlDurableStorage` and `SqliteDurableStorage` in a temp directory, exercise journal/idempotency/outbox/task operations, close both, reopen from disk, and confirm committed state survives intact.
- **Assertions Required**:
  - Both backends pass `zuraffa_core/testing.dart` storage conformance suites or equivalent round-trip assertions.
  - Closing twice is idempotent and leaves no locked file handle.
- **Battle-Test Probes (Likely Real Gaps)**:
  - `SqliteDurableStorage` failing to find native sqlite3 library or leaking open DB handles.
  - `JsonlDurableStorage` reordering entries after reopen.

### REQ-05: Store Data Sources & WAL Corruption Handling

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `InMemoryStoreDataSource`, `PersistentStoreRows`, `PersistentStoreDataSource`, `FileWalRows`, `FileWalStoreDataSource`, `WalCorruption`, `SqliteStoreDataSource`
- **Scenario to Implement**: Seed and mutate records across `InMemoryStoreDataSource`, `PersistentStoreDataSource` (using `PersistentStoreRows`), `FileWalStoreDataSource` (using `FileWalRows`), and `SqliteStoreDataSource`. Then intentionally corrupt a WAL line and assert `WalCorruption` is surfaced cleanly rather than silently dropping records.
- **Assertions Required**:
  - All 4 data sources persist upsert/read/delete identically.
  - Reopening `FileWalStoreDataSource` and `SqliteStoreDataSource` retains all committed records.
  - Corrupt WAL input triggers typed `WalCorruption`.
- **Battle-Test Probes (Likely Real Gaps)**:
  - `FileWalRows` silently truncating good records when encountering a malformed tail entry.

### REQ-06: Cross-Boundary Link Adapters

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `InProcessZfaLink`, `IsolateZfaLinkAdapter`, `SocketZfaLinkAdapter`
- **Scenario to Implement**: Exchange ordered patch frames through `InProcessZfaLink`, `IsolateZfaLinkAdapter`, and loopback `SocketZfaLinkAdapter` (`127.0.0.1:0`), verifying delivery order and clean shutdown.
- **Assertions Required**:
  - Every transport delivers frames in FIFO order.
  - Closing twice and sending after close do not throw.
- **Battle-Test Probes (Likely Real Gaps)**:
  - `IsolateZfaLinkAdapter` hanging process exit because a `ReceivePort` is not closed.

### REQ-07: Runtime Providers & Isolate Compute Pool

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `AppVersionGateProvider`, `FeatureFlagProvider`, `ZfaConnectivityProvider`, `ZfaMarketContextProvider`, `IsolateComputePool`, `FileFlightRecorderArchive`, `ZfaFlightRecorderProvider`
- **Scenario to Implement**: Exercise `AppVersionGateProvider`, `FeatureFlagProvider`, `ZfaConnectivityProvider`, and `ZfaMarketContextProvider`, run a pure function across worker isolates via `IsolateComputePool` (and dispose it), and record/reload flight records via `ZfaFlightRecorderProvider` + `FileFlightRecorderArchive` in a temp directory.
- **Assertions Required**:
  - `IsolateComputePool` returns expected values and refuses calls after close with typed `Err`.
  - `FileFlightRecorderArchive` persists and reloads records across instances.
- **Battle-Test Probes (Likely Real Gaps)**:
  - `IsolateComputePool` leaking spawned isolates preventing clean CLI exit.

### REQ-08: Sync Transports & Coordinator

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `InMemorySyncTransport`, `HttpJsonSyncTransport`, `GraphQLSyncTransport`, `ZfaSyncRegistration`, `ZfaSyncCoordinator`, `ZfaSyncOutcome`, `ZfaSyncEntityReport`, `ZfaSyncReport`
- **Scenario to Implement**: Register an entity sync via `ZfaSyncRegistration`, run `ZfaSyncCoordinator` against `InMemorySyncTransport`, then spin up an ephemeral loopback `HttpServer` serving both REST JSON and GraphQL responses to drive `HttpJsonSyncTransport` and `GraphQLSyncTransport`, asserting `ZfaSyncReport`, `ZfaSyncEntityReport`, and `ZfaSyncOutcome`.
- **Assertions Required**:
  - Push/pull succeeds across all 3 transports and drains pending outbox entries.
  - Server `500` / malformed JSON returns a typed `AppFailure` inside `ZfaSyncEntityReport` (never a raw exception).
- **Battle-Test Probes (Likely Real Gaps)**:
  - `HttpJsonSyncTransport` or `GraphQLSyncTransport` failing to close underlying `http.Client` or leaking raw `FormatException`.

### REQ-09: `zuraffa_testing.dart` — Fault Injectors & Lease Stealer

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa_testing.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `FaultInjectingDataSource`, `ZfaIdempotencyStorageOp`, `FaultInjectingIdempotencyStorage`, `ZfaJournalStorageOp`, `FaultInjectingJournalStorage`, `ZfaOutboxStorageOp`, `FaultInjectingOutboxStorage`, `FaultInjectingProvider`, `ZfaTaskStorageOp`, `FaultInjectingTaskStorage`, `LeaseStealer`
- **Scenario to Implement**: Inject single-shot FIFO faults against every fault-injecting wrapper using each `*Op` enum (`ZfaIdempotencyStorageOp`, `ZfaJournalStorageOp`, `ZfaOutboxStorageOp`, `ZfaTaskStorageOp`), exercise `FaultInjectingDataSource` and `FaultInjectingProvider`, and simulate a concurrent worker seizing a lease with `LeaseStealer`.
- **Assertions Required**:
  - Each injected fault fires on the exact targeted operation once and subsequent calls succeed.
  - `LeaseStealer` causes the original holder's renew/commit to observe a conflict/lost-lease outcome.
- **Battle-Test Probes (Likely Real Gaps)**:
  - Fault queue failing to pop on match, causing infinite failure loops.

### REQ-10: `zuraffa_testing.dart` — Proof Harness Builder, Refresh Cycle, Diff Gate & X-Ray

- **Package & Barrel(s)**: `zuraffa` — `package:zuraffa/zuraffa_testing.dart`
- **Target Example File(s)**: `example/bin/zuraffa_example.dart`
- **Public Surface Covered**: `RefreshCycleProof`, `RefreshCycleScenario`, `RefreshCycleScenarioProof`, `WorldDifferentialGate`, `ZfaProofHarnessBuilder`, `xrayExtensionPrefix`, `isXrayExtension`, `xrayExtensionOf`, `xrayExtensions`, `expectXrayCoherent`, `matchesXrayUiTree`
- **Scenario to Implement**: Build a proof harness via `ZfaProofHarnessBuilder`, run `RefreshCycleProof` with a `RefreshCycleScenario` inspecting `RefreshCycleScenarioProof`, run `WorldDifferentialGate` on identical vs diverging worlds, and exercise every X-Ray helper (`xrayExtensionPrefix`, `isXrayExtension`, `xrayExtensionOf`, `xrayExtensions`, `expectXrayCoherent`, `matchesXrayUiTree`).
- **Assertions Required**:
  - `RefreshCycleProof` passes on valid refresh flow and flags stale/double-refresh violations.
  - `xrayExtensionOf` round-trips with `isXrayExtension`; `expectXrayCoherent` and `matchesXrayUiTree` pass on coherent payloads and reject mismatched trees.
- **Battle-Test Probes (Likely Real Gaps)**:
  - `matchesXrayUiTree` ignoring missing child nodes when parent attributes match.

## 5. Public API Coverage Accounting

| Package | Barrel | Total Symbols | Primary Symbols | Zorphy Companions (Parents) | Covered by REQs | Unaccounted |
| ------- | ------ | ------------- | --------------- | --------------------------- | --------------- | ----------- |
| `zuraffa` | `zuraffa.dart` | 46 | 46 | 0 (0) | `REQ-01..REQ-08` | `0` |
| `zuraffa` | `zuraffa_testing.dart` | 22 | 22 | 0 (0) | `REQ-09..REQ-10` | `0` |

External re-exports verified in `REQ-01` (`zuraffa_core/durable.dart`, `zuraffa_core/runtime.dart`, `zorphy_annotation` 18-symbol subset) and `REQ-09` (`zuraffa_core/testing.dart`).

## 6. Gap & Workaround Log

| Req ID | Owning Repo | Misfire Summary | Issue (`/oracle-create-issue`) | Workaround / Status |
| ------ | ----------- | --------------- | ------------------------------ | ------------------- |
| REQ-04 | `arrrrny/zuraffa_codegen` | `_acquireOwner` calls `client.close().ignore()` on accepted owner-probe sockets without draining inbound bytes first, leaving the Dart VM hung forever on exit after a refused concurrent `open()` (`storage.lock_held`) in both `JsonlDurableStorage` and `SqliteDurableStorage` | https://github.com/arrrrny/zuraffa_codegen/issues/1964 | `WORKAROUND(#1964)`: flush streams and call `exit(0)` (or `exit(1)` on failure) at the end of `example/bin/zuraffa_example.dart`; all assertions still execute |
