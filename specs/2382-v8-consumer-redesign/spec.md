# Feature Specification: zuraffa v8 Consumer Redesign — Generated Layer 3 Capabilities and the Three Applications

**Template Version**: `zuraffa-1.0`

**Feature Branch**: `feat/issue-2382`

**Created**: 2026-12-15

**Status**: Draft

**Input**: User description: "Epic: generated Layer 3 capabilities `zuraffa` must ship (C1-C7) and the consumer redesign of zik_zak (top priority), dart_web_scraper and forklift on a 100% generated framework. Breaking change on all levels; backward compatibility with v7 is explicitly not a goal. Issue arrrrny/zuraffa#2382."

**Tracking issue**: [arrrrny/zuraffa#2382](https://github.com/arrrrny/zuraffa/issues/2382) (labels: `enhancement`, `dependencies`, `foundational`, `epic`, `spec`, `breaking-change`, `codegen`, `core`, `integration`, `v8.0.0`, `verify`, `layer-3`)

**Companion specifications**: [arrrrny/zuraffa#2379](https://github.com/arrrrny/zuraffa/issues/2379) (`specs/2379-scraper-v8-adapter/spec.md`, the scraper adapter half) and the engine-half architecture spec arrrrny/dart_web_scraper#427. The generator-side conformance epic is #2358; the lockstep release is #2332.

## Context

The v8 line has three lean layers: `zuraffa_core` is the hand-written kernel of seams and
contracts; `zuraffa` (this repository) is the 100% generated Layer 3 facade that implements the
capabilities on those seams; applications contain only archetypes, hand-written widgets/views,
plugin platform code and an app manifest. This epic is the **generated Layer 3 + consumer** half
of that redesign: the seven capabilities the facade must ship, and how the three real
applications consume them.

The epic is a parent tracker. Its ten children (#2372-#2381) are the units of delivery, and each
child closes on its own evidence. This specification is the durable intent layer for the epic:
it records the design, the acceptance criteria, and the delivery status that the GitHub tracker
alone cannot hold.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - The generated framework ships every Layer 3 capability (Priority: P1)

As an application author consuming `zuraffa` v8, every capability my app needs is generated from
the framework instead of hand-wired: application bootstrap, store-bound repositories, the sync
coordinator, declared durable tasks, the refresh scheduler, the extended capability-provider set,
and the testing harness. My app keeps only archetypes, views, plugin code and a manifest.

**Why this priority**: this is Part 1 of the epic (C1-C7) and the substrate every application
depends on; nothing else in the epic can be proved without it.

**Independent Test**: in this facade, each capability resolves from the public barrels
(`package:zuraffa/zuraffa.dart`, `package:zuraffa/zuraffa_testing.dart`) and its proof suite
passes; `zfa self-host verify --strict` is green against the committed tree.

**Acceptance Scenarios**:

1. **Given** a registered set of store adapters, **When** the application bootstrap runs, **Then** it opens storage, recovers the WAL, hydrates every registered adapter into the store, resumes tasks via the pool with per-task contexts, starts sync, applies cache policy and returns a typed startup report.
   **Type**: acceptance
2. **Given** an entity with a composite principal key, **When** its repository is generated, **Then** the repository is bound to the store adapter with watch/query, descriptor registration and outbox enqueue on write, and a lookup missing a principal-key part does not compile.
   **Type**: unit
3. **Given** several registered outboxes, **When** the sync coordinator drains them, **Then** one drain policy applies to all of them, each entity keeps its declared conflict strategy, and the HTTP/GraphQL transports are generated adapters.
   **Type**: unit
4. **Given** a task declared with its phases, identity fields and compensation, **When** code is generated, **Then** the use case, phase wiring, identity extraction, compensation and fan-out are emitted from the declaration.
   **Type**: unit
5. **Given** a refresh policy and a completed run, **When** the completion reaction fires, **Then** the next refresh is scheduled with a `retryKey`, bounded by the context budgets and the pool.
   **Type**: unit
6. **Given** the capability-provider set, **When** a plugin-free application resolves it, **Then** it includes a stable per-process idempotency owner, a key-value store port and a scheduler service on top of clock/random/crypto/i18n/session.
   **Type**: unit
7. **Given** the testing harness, **When** a durable scenario arms it, **Then** it can inject faults into durable storage (kill between phases, torn write, lease steal) and run the refresh-cycle proof scenario.
   **Type**: unit

---

### User Story 2 - zik_zak is a clean-room v8 application (Priority: P1)

As a zik_zak developer, the listing domain is normalized in one store, refreshes are durable
tasks, scheduling is data, and the UI is strictly v8 generated controllers plus hand-written
widgets. The v7 tree is a behavioural reference only; nothing is ported that the new design does
not need.

**Why this priority**: zik_zak is explicitly the top-priority consumer and the largest surface;
it is where the redesign has to be correct.

**Independent Test**: the zik_zak redesign specification (child #2381) is reviewed against the
normalized listing domain, the durable refresh tasks, the scheduling-as-data policy and the
v8-only UI rule; the app's generated manifest emits its composition root and `zfa proof check
--app` passes with the v7 tree as the positive control.

**Acceptance Scenarios**:

8. **Given** the listing domain, **When** it is declared, **Then** `Seller`/`Channel`, `Listing`, `Offer`, `PriceObservation`, `ScrapeRun` and `ScrapeTarget` live in one store as Zorphy entities with composite principal keys such as `(sellerId, sku)` and query selectors, and the v7 fetch-copy-diff pipelines become store reads plus patch diffs.
   **Type**: unit
9. **Given** a lookup by SKU, **When** it is written without a seller, **Then** it is a compile error because the principal key requires the seller named parameter.
   **Type**: unit
10. **Given** a seller's refresh, **When** it runs, **Then** it is a durable task (`RefreshListingsTask`, `PriceCheckTask`, `ScrapeAndParseTask`) whose phases are fetch, parse, normalize, diff-and-patch and idempotent compensated publish, with identity extracted only from seller, listing and config version.
   **Type**: unit
11. **Given** a completed scrape run, **When** the reaction fires, **Then** the next refresh is scheduled from a per-seller/channel `RefreshPolicy`, with budgets from the context and concurrency from the pool.
   **Type**: unit
12. **Given** the UI, **When** a screen is built, **Then** it uses generated dispatch controllers, `AsyncSlice` and pure presenters with hand-written widgets only, `ZfaContainer` is the locator, and platform features stay behind generated service contracts.
   **Type**: widget
13. **Given** offline edits, **When** the app reconnects, **Then** edits drain through the outbox via the generated store adapter and sync coordinator.
   **Type**: unit

---

### User Story 3 - dart_web_scraper splits into an engine core and a v8 adapter (Priority: P2)

As a scraper developer, the engine is a pure library with no zuraffa runtime dependency and the
v8 adapter is generated: a durable scrape-and-parse use case with memoized fetch, context-based
deadline/cancellation, retained artifacts and reaction-bus stage events, plus version-pinned
config.

**Why this priority**: the scraper is the second consumer and the one that proves the durable-task
authoring path end to end.

**Independent Test**: the scraper core resolves with no zuraffa runtime dependency; the adapter's
generated use case memoizes a committed fetch across a resume and publishes typed stage events.

**Acceptance Scenarios**:

14. **Given** the scraper core, **When** its dependency graph is resolved, **Then** it contains the fetchers, parser graph, cleaners, config validation and session registries as pure ports with typed failures and zero zuraffa runtime dependency.
   **Type**: unit
15. **Given** the v8 adapter, **When** a scrape-and-parse intent is submitted, **Then** the durable use case runs fetch, parse, normalize with a memoized fetch (a resume never re-fetches a committed phase), context deadline/cancellation/budget, artifact retention as a phase output and stage events on the reaction bus.
   **Type**: unit
16. **Given** a scraper config keyed by channel, country and page kind, **When** a target pins a config version and the config changes, **Then** the pinned parse is reproducible and the invalidation is explicit.
   **Type**: unit

---

### User Story 4 - forklift is the reference headless durable app (Priority: P2)

As a forklift operator, pool tasks are durable tasks in the store, claims are idempotency leases,
dependency locks are entities whose release is a reaction, lanes are declared tasks with phases
and compensation, and webhook intake is exactly-once through the supervisor and WAL.

**Why this priority**: forklift is the smallest surface and proves the bootstrap and durable-task
capabilities headlessly, without UI or model calls.

**Independent Test**: the forklift redesign (child #2380) retires the bespoke lease/claim/
heartbeat/reconcile modules in favour of the kernel's idempotency store, and the pool keeps
serving its board with the same claim guarantees.

**Acceptance Scenarios**:

17. **Given** a pool task, **When** an agent claims it, **Then** the claim is a lease from the idempotency store with the same execute-once guarantees, replacing the bespoke lease, claim-release, heartbeat-staleness and claim-recovery modules.
   **Type**: unit
18. **Given** a task with declared dependencies, **When** the last dependency is done, **Then** the transition from locked to queued is a reaction over task-dependency entities.
   **Type**: unit
19. **Given** the pool server, **When** lanes and sweeps run, **Then** dispatchers are declared tasks with phases and compensation, the pool is bounded by the task pool, and reconcile sweeps are scheduled durable tasks.
   **Type**: unit
20. **Given** a webhook event, **When** it is ingested, **Then** it is applied exactly once through the supervisor and WAL with the event digest as the intent digest.
   **Type**: unit
21. **Given** any forklift surface, **When** it is reviewed, **Then** it makes no model call and holds no model credential (#269).
   **Type**: unit

---

### User Story 5 - The epic is releasable and honestly tracked (Priority: P3)

As a maintainer, the epic is done only when the facade is byte-locked to its emit, the apps prove
their generated composition roots, the refresh proof passes under fault injection, no app depends
on a 7.x zuraffa package, and the backlog reconciliation is recorded.

**Why this priority**: these are the exit gates of the epic; they decide when the tracker closes,
after the capability and app work.

**Independent Test**: each gate below is run and its command output recorded in the closing
evidence; no gate is declared green from prose.

**Acceptance Scenarios**:

22. **Given** the generated facade, **When** the self-host gate runs, **Then** the committed tree is byte-identical to the emit (the generated header on every emitted file) and the lockstep release (#2332) is published.
   **Type**: acceptance
23. **Given** an application, **When** `zfa app` runs from its manifest, **Then** the composition root is emitted, `dart analyze` is clean, `dart test` is green, and `zfa proof check --app` proves zero hand-written files outside the allowed directories, with the v7 zik_zak tree as the positive control.
   **Type**: acceptance
24. **Given** N sellers and M targets, **When** the refresh proof kills the run between any two phases and resumes, **Then** no fetch is duplicated (memo) and no publish is duplicated (idempotency).
   **Type**: acceptance
25. **Given** the three applications, **When** their dependency graphs are resolved, **Then** no edge reaches a `zuraffa_*` 7.x package and the scraper core has no zuraffa runtime dependency.
   **Type**: acceptance
26. **Given** the backlog, **When** the epic closes, **Then** the reconciliation against #2365 and #2335 (prerequisites of C1) and #2367 (accepted, not worked around) is recorded in the closing evidence.
   **Type**: acceptance

### Edge Cases

- **A child slice merges while its tracker stays open.** The repo convention is `Part of #N` on a
  slice PR (#2375, #2379); the epic's status is derived from the child's own evidence, never from
  a merge alone, and the tracker closes only when its whole scope is delivered.
- **A capability gap lives in another repository.** When an emitter or kernel gap blocks an app
  criterion, it is fixed in the owning package and the consumer declares `Depends on:`; `lib/`
  is never hand-patched (it is generator output).
- **A v7 zik_zak capability has no v8 design home.** It is dropped, not ported: backward
  compatibility with v7 is explicitly not a goal.
- **A kill lands between a commit phase and its publish.** The resume re-executes only the
  uncommitted phase; the publish is compensated/idempotent so the artifact is written once.
- **The store holds a document pinned to an older config version.** The pinned parse stays
  reproducible; the refresh is an explicit invalidation, never a silent re-parse.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The bootstrap MUST return `Future<Result<ZuraffaBootstrap, AppFailure>>` and MUST
  open storage, register registries, recover the WAL, hydrate every registered adapter into the
  store, resume tasks through the pool with per-task contexts, start sync, apply cache policy and
  expose a `ZfaStartupReport`.
- **FR-002**: Generated store-bound repositories MUST sit over the store adapter and provide
  watch/query, descriptor registration and outbox enqueue on write.
- **FR-003**: The sync coordinator MUST coordinate every registered outbox under one drain policy
  with a per-entity conflict strategy, and the HTTP/GraphQL sync transports MUST be generated
  adapters.
- **FR-004**: Durable tasks MUST be declarable (task, phases, identity, compensation, fan-out) and
  their use case, phase wiring and identity extraction MUST be emitted from the declaration.
- **FR-005**: The refresh scheduler MUST be data plus a reaction: a refresh-policy entity drives a
  schedule-next-refresh reaction carrying a `retryKey`, bounded by context budgets and the pool.
- **FR-006**: The capability-provider set MUST include a stable per-process idempotency owner, a
  plugin-free key-value store port and a virtual-clock-driven scheduler service, on top of the
  clock, random-id, crypto-hash, i18n and session providers.
- **FR-007**: The testing package MUST ship fault-injecting durable storage (kill between phases,
  torn write, lease steal) and a refresh-cycle proof scenario (N sellers x M targets, kill/resume,
  no duplicate fetch or publish).
- **FR-008**: zik_zak MUST normalize its listing domain into one store: sellers/channels, listings,
  offers, price observations, scrape runs and scrape targets as Zorphy entities with composite
  principal keys, query selectors, a document per listing, and patch-based diffs replacing the v7
  fetch-copy-diff pipelines.
  traces: Listing, Offer, PriceObservation, ScrapeRun, ScrapeTarget
- **FR-009**: A zik_zak lookup that omits a principal-key part (for example the seller for a SKU)
  MUST be a compile error, not a runtime guard.
  traces: Listing
- **FR-010**: zik_zak refreshes MUST be durable tasks with fetch, parse, normalize, diff-and-patch
  and idempotent compensated publish phases, and identity extracted only from seller, listing and
  config version.
- **FR-011**: zik_zak scheduling MUST be per-seller/channel policy data driving a reaction, with
  budgets from the context and concurrency from the pool.
- **FR-012**: zik_zak UI MUST be strictly `zuraffa_flutter` v8: generated dispatch controllers,
  `AsyncSlice`, pure presenters and hand-written widgets; `ZfaContainer` is the locator (no
  GetIt/provider/ChangeNotifier), and platform features stay behind generated service contracts.
- **FR-013**: zik_zak persistence MUST be a generated store adapter (sqlite/file WAL) plus the sync
  coordinator, with offline edits through the outbox.
- **FR-014**: The `dart_web_scraper` core MUST have zero zuraffa runtime dependency and expose
  fetchers, the parser graph, cleaners, config validation and session/cookie/UA registries as
  pure ports with typed failures.
- **FR-015**: The scraper v8 adapter MUST be a generated durable use case with memoized fetch,
  context deadline/cancellation/budget (no cancel token), artifact retention as a phase output,
  stage events on the reaction bus (no hand-written observer), and generated service/repository
  contracts for transports, artifact sink and config store.
- **FR-016**: `ScraperConfig` MUST be keyed by channel, country and page kind plus a config
  version; a scrape target pins the version it ran under so parses are reproducible and config
  changes invalidate explicitly.
  traces: ScraperConfig
- **FR-017**: The forklift pool task MUST be a store entity whose claim is an idempotency-store
  lease, retiring the bespoke lease, claim/release, heartbeat-staleness and claim-recovery
  modules; dependency locks MUST be entities whose release is a reaction.
  traces: PoolTask
- **FR-018**: Forklift lanes/dispatchers MUST be declared tasks with phases and compensation, the
  pool server MUST be bounded by the task pool, and reconcile sweeps MUST be scheduled durable
  tasks.
- **FR-019**: Forklift webhook intake MUST be exactly-once through the supervisor and WAL, with
  the event digest as the intent digest.
- **FR-020**: Forklift MUST make no LLM call and hold no model credential (#269).
- **FR-021**: The generated facade MUST carry the generated header on emitted files and MUST pass
  `zfa self-host verify --strict`; the lockstep release (#2332) MUST be published.
- **FR-022**: Each application MUST emit its composition root from a manifest with `zfa app`,
  pass `dart analyze` and `dart test`, and prove zero hand-written files outside
  `presentation/` (zik_zak) and plugin adapters with `zfa proof check --app`, using the v7 zik_zak
  tree as the positive control.
- **FR-023**: The refresh proof MUST run N sellers x M targets, kill between any two phases, and
  show no duplicate fetch (memo) and no duplicate publish (idempotency).
- **FR-024**: No application MAY have a dependency edge to a `zuraffa_*` 7.x package, and the
  scraper core MUST have no zuraffa runtime dependency.
- **FR-025**: The epic MUST record its backlog reconciliation: #2365 and #2335 are prerequisites
  of C1, and #2367 (per-axis chain atomicity) is accepted, not worked around.

## Key Entities

| Entity | Fields | Purpose |
| -- | -- | -- |
| `Seller` / `Channel` | `sellerId: String`, `channel: String`, `name: String` | The seller identity and the channel it belongs to |
| `Listing` | `sellerId: String`, `sku: String`, `title: String`, `document: ZfaDocument`, `configVersion: String` | One addressable product of a seller; principal key `(sellerId, sku)` |
| `Offer` | `sellerId: String`, `sku: String`, `price: double`, `currency: String` | The sellable offer of a listing |
| `PriceObservation` | `listingKey: String`, `price: double`, `observedAtMillis: int`, `runId: String` | One observed price, append-only history |
| `ScrapeRun` | `runId: String`, `targetId: String`, `configVersion: String`, `outcome: String`, `requestCount: int` | One attempt ledger, observed reactively |
| `ScrapeTarget` | `targetId: String`, `sellerKey: String`, `documentId: String`, `configVersion: String` | One addressable page pinned to a config version |
| `RefreshPolicy` | `scopeKey: String`, `intervalMillis: int`, `nextAtMillis: int`, `retryKey: String` | Scheduling as data, per seller/channel |
| `ScraperConfig` | `channel: String`, `country: String`, `pageKind: String`, `configVersion: String`, `document: ScraperConfigDocument` | Composite-key config resolved per target |
| `PoolTask` | `taskId: String`, `title: String`, `status: String`, `leaseId: String`, `dependencies: List<String>` | Forklift's durable task in the store |
| `ScrapeAndParseIntent` | `targetId: String`, `configVersion: String`, `request: ScrapeRequest` | The durable intent the generated adapter executes |
| `ZfaDocument` | the kernel's stored document envelope | Field type of `Listing`; exported by `zuraffa_core` |
| `ScraperConfigDocument` | the versioned config document payload | Field type of `ScraperConfig`; owned by the scraper config store |
| `ScrapeRequest` | the scrape intent payload | Field type of `ScrapeAndParseIntent`; its contract is declared in #2379 |

## Lanes

Behavior ids: A1-A7 are User Story 1's scenarios (C1-C7), A8-A13 User Story 2's (zik_zak),
A14-A16 User Story 3's (dart_web_scraper), A17-A21 User Story 4's (forklift), A22-A26 User Story
5's (release and tracking gates); U1-U25 route FR-001..FR-025.

```yaml
Lanes:
  - lane: CORE
    behaviors: [A1-A11, A13-A26, U1-U25]
    flutter_allowed: false
  - lane: SKIN
    behaviors: [A12 (zik_zak UI through zuraffa_flutter v8)]
    flutter_allowed: true
    adaptive_slots: [ios, android, macos]
```

`## Skin Contract` is omitted: the only skin is zik_zak's UI, whose adaptive contract belongs to
the app's own design spec (child #2381), not to this framework epic.

## Delivery Status (2026-12-15)

The framework half is emitted with named gaps: C1 and C3-C7 are emitted and proved in this
repository, while C2 is emitted per application with the remaining emitter gaps named in its row
(tracker #2375 is still open). The app halves are tracked by their child issues and live in their
own repositories.

| Capability | Emitted surface in this repo | Proof |
| -- | -- | -- |
| C1 bootstrap | `lib/src/di/zuraffa_bootstrap.dart`, `lib/src/di/zfa_container.dart` | `test/di/zuraffa_bootstrap_proof_test.dart`, `test/di/zuraffa_bootstrap_identity_test.dart` |
| C2 store-bound repositories | Emitted per application by `zuraffa_codegen` (ZCG-W1) | `test/repository/store_bound_repository_proof_test.dart` (remaining emitter gaps named in PR #2402) |
| C3 sync coordinator | `lib/src/sync/zfa_sync_coordinator.dart`, `zfa_sync_report.dart`, in-memory/HTTP-JSON/GraphQL transports | `test/sync/**` |
| C4 durable task authoring | `@ZfaDurableTask` / `@ZfaPhase` in the kernel, re-exported by `lib/zuraffa.dart`; use cases emitted by codegen | `test/testing/durable_declared_task_contract_test.dart` |
| C5 refresh scheduler | `RefreshPolicy` + `ScheduleNextRefresh` reaction on `ZfaReactionBus` | `test/testing/refresh_scheduler_proof_test.dart` |
| C6 capability providers | `lib/src/data/providers/**` (clock/scheduler, virtual clock, key-value stores, idempotency owner, random id, crypto hash, i18n, session) | `test/data/providers/capability_providers_test.dart` |
| C7 `zuraffa_testing` | `lib/src/testing/**` (fault-injecting storages, lease stealer, refresh-cycle proof, world differential gate, proof harness) | `test/testing/**` |

| Child | Scope | State (2026-12-15) |
| -- | -- | -- |
| #2372 | C6 capability providers | CLOSED (2026-12-10) |
| #2373 | C7 testing: fault injection + refresh proof | CLOSED; merged as #2422 |
| #2374 | C1 bootstrap | CLOSED; merged as #2401 |
| #2375 | C2 store-bound repositories | OPEN tracker; slice merged as #2402 |
| #2376 | C3 sync coordinator | CLOSED (2026-12-11) |
| #2377 | C4 declared durable tasks | CLOSED; merged as #2426 |
| #2378 | C5 refresh scheduler | CLOSED; merged as #2413 |
| #2379 | dart_web_scraper redesign | OPEN tracker; framework-half spec merged as #2456 |
| #2380 | forklift redesign | OPEN |
| #2381 | zik_zak clean-room redesign | OPEN |

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: All seven capabilities (C1-C7) resolve from the facade's public barrels, every emitted file carries the generated header, and `zfa self-host verify --strict` exits 0 on the committed tree.
- **SC-002**: Each of the three applications generates its composition root from a manifest; `dart analyze` and `dart test` are clean, and `zfa proof check --app` reports zero hand-written files outside the allowed directories, with the v7 zik_zak tree as the positive control.
- **SC-003**: The N-seller x M-target refresh proof survives a kill between every pair of adjacent phases with zero duplicate fetches and zero duplicate publishes.
- **SC-004**: Resolving the three applications' dependency graphs yields zero edges to `zuraffa_*` 7.x packages, and the scraper core's graph has zero zuraffa runtime edges.
- **SC-005**: The lockstep release (#2332) is published with the facade version emitted, and the backlog reconciliation for #2365, #2335 and #2367 is recorded in the epic's closing evidence.
- **SC-006**: Every child issue closes only with its own command evidence posted, and the epic closes only when all ten children are closed.

## Assumptions

- Repository visibility is public and the default branch is `master`; the merge gate is the pool's PR chain plus the public check rollup and `scripts/local_ci.sh`.
- `lib/` and `pubspec.yaml` are generator output: at spec time the facade is emitted from `zuraffa_core@8.0.0-dev.38` through `zuraffa_codegen 8.0.0-dev.38`. Nothing in this epic hand-edits them.
- The three applications live in their own repositories (zik_zak, `dart_web_scraper`, forklift); their children in this repository are trackers, and this epic spec does not close them.
- Backward compatibility with v7 is not a goal: v7 capabilities that do not serve the new design are dropped, and the v7 zik_zak tree is used only as a positive control for the proof gate.
- Cross-repository prerequisites are declared with `Depends on:` so the pool locks the consumer until the producer merges; #2365 and #2335 are prerequisites of C1 and #2367 is accepted as-is.
- The epic's `spec` label makes this specification the assessment artifact; no separate `assessment.md` exists for an epic.
- A child's slice PR links `Part of #<child>` and the child tracker stays open until its app half lands; the epic links `Part of #2382` for the same reason and closes when its children do.
