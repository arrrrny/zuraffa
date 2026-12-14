# Feature Specification: Generated v8 Scraper Adapter and Kernel Alignment

**Template Version**: `zuraffa-1.0`

**Feature Branch**: `feat/issue-2379`

**Created**: 2026-12-14

**Status**: Draft

**Input**: User description: "zuraffa v8 consumer-adapter half of the dart_web_scraper redesign: delete the zuraffa_surface shim and retired-monolith implementation imports from v8_application/v8_testing; generate ScrapeAndParseTaskUseCase from a @ZfaDurableTask declaration (phases fetch memoized -> parse -> normalize, extractIdentity {targetId, configVersion}, ZfaContext instead of CancelToken, artifact retention phase output, ZfaReactionBus stage events) registered in the host bootstrap; BrowserTransport/ArtifactSink ports implemented on-device; ScraperConfig composite-key @ZorphyEntity keyed (channel, country, pageKind) + configVersion. Issue arrrrny/zuraffa#2379."

**Tracking issue**: [arrrrny/zuraffa#2379](https://github.com/arrrrny/zuraffa/issues/2379)

**Companion architecture spec**: [arrrrny/dart_web_scraper#427](https://github.com/arrrrny/dart_web_scraper/issues/427) (`specs/427-engine-redesign/spec.md`) owns the engine half. This specification owns the framework half: the generated consumer adapter and the framework capabilities it consumes.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A scraper durable task is generated from a declaration (Priority: P1)

As a scraper application developer, I declare one durable task with `@ZfaDurableTask` and its phases (`fetch`, `parse`, `normalize`), and the generator emits the use case: phase wiring, identity extraction from declared fields, compensation, and fan-out. I never hand-write the use case, its dispatcher, or its phase plumbing.

**Why this priority**: This is the whole consumer-adapter deliverable. Without it the scraper keeps a hand-built dispatcher and middleware stack over a retired monolith shim.

**Independent Test**: Declare a durable task in a fixture application, run the codegen flow, and assert the generated use case exists with the declared phases in order and no hand-written file in the application's generated surface.

**Acceptance Scenarios**:

1. **Given** a `@ZfaDurableTask` declaration naming phases `fetch`, `parse`, `normalize`, **When** the application is generated, **Then** a use case is emitted whose phase order is exactly `fetch` → `parse` → `normalize` and whose identity is extracted from the declared identity fields.
   **Type**: unit
2. **Given** a durable task whose identity fields are `targetId` and `configVersion`, **When** a command is submitted, **Then** the task identity is exactly the pair `{targetId, configVersion}` and two commands differing in either field are distinct tasks.
   **Type**: unit
3. **Given** a phase marked as the commit phase, **When** the task is killed after that phase's checkpoint and restarted, **Then** the completed phase is not re-executed, later phases run once, and each artifact is written exactly once.
   **Type**: unit
4. **Given** a phase that writes a retained artifact, **When** the phase completes, **Then** the artifact is retained as a declared phase output through the artifact sink and is available to later phases and to the run record.
   **Type**: unit
5. **Given** a phase transition, **When** it occurs, **Then** a typed `ScrapePhaseCompleted` reaction is published on the reaction bus carrying the phase name and run identity, and no hand-written observer is needed to receive it.
   **Type**: unit
6. **Given** a long-running browser render inside a phase, **When** the phase outlives the task lease, **Then** the application can size the lease (or the phase can renew it) so the phase still records its checkpoint, instead of losing it.
   **Type**: unit

---

### User Story 2 - The generated adapter is registered by the host bootstrap (Priority: P1)

As a scraper application developer, the generated bootstrap wires my durable task, its services and its stores. I delete the hand-built dispatcher and middleware stack, and the app runs on the generated registration.

**Why this priority**: A generated use case that is not registered is dead code; the bootstrap is the integration point that makes the adapter real.

**Independent Test**: Generate an application bootstrap from a declaration, start it, submit a scrape command, and observe the generated use case handle it with no hand-written registration.

**Acceptance Scenarios**:

1. **Given** a declared durable task, **When** the host bootstrap is generated, **Then** the task, its ports and its store adapters are registered in the bootstrap and resolvable by the application.
   **Type**: unit
2. **Given** a generated bootstrap, **When** the application starts, **Then** it hydrates its stores and reports a typed startup report, with no hand-written dispatcher or middleware stack in the application.
   **Type**: acceptance
3. **Given** a retryable exchange failure inside a phase, **When** the kernel retry middleware is present, **Then** the scrape use case does not also retry the exchange (one retry owner per layer).
   **Type**: unit

---

### User Story 3 - The scraper talks only to the hosted kernel (Priority: P1)

As a maintainer, I can build the scraper application without importing the retired monolith or a surface shim: the application imports the kernel's public vocabulary (`ZfaUseCase`/`ZfaStreamUseCase`, middleware, `ZfaContext`, `ZfaSupervisor`, `ZfaWalJournal`) through its host library, and a proof check fails the build if hand-written glue reappears.

**Why this priority**: The current application carries an `implementation_imports` path-import of `zuraffa 8.0.0-dev.1` in 15 application files and 9 testing files. That is drift that silently re-couples the scraper to a retired package.

**Independent Test**: Add the shim/path-import back to a fixture application and run `zfa proof check --app`; it must report the violation and fail.

**Acceptance Scenarios**:

1. **Given** an application with no `zuraffa_surface.dart` shim and no path-import of a retired monolith, **When** `zfa proof check --app` runs, **Then** it is clean.
   **Type**: acceptance
2. **Given** an application that reintroduces a path-import of a retired monolith package, **When** the proof check runs, **Then** it reports the offending file and fails.
   **Type**: acceptance
3. **Given** an application that hand-writes glue the generator should emit, **When** the proof check runs, **Then** it reports the hand-written file and fails.
   **Type**: acceptance

---

### User Story 4 - Scraper configuration is a composite-key archetype (Priority: P2)

As a configuration author, I declare a scraper configuration keyed by `(channel, country, pageKind)` with a `configVersion`, and I can look one up by that composite key. The config compiler consumes the compiled plan, and `ScrapeTarget` pins the `configVersion` it was built from.

**Why this priority**: The composite key is the identity the compiler and the target use; without it a config lookup is a stringly-keyed map.

**Independent Test**: Declare the entity, generate it, and assert two documents differing only in `pageKind` are distinct keys while a lookup by the full composite key returns the right document.

**Acceptance Scenarios**:

1. **Given** a `ScraperConfig` declared with principal fields `channel`, `country`, `pageKind`, **When** it is generated, **Then** its key is the composite of exactly those fields and equality distinguishes documents that differ in any one of them.
   **Type**: unit
2. **Given** a `ScraperConfig` carrying `configVersion`, **When** a `ScrapeTarget` is built from it, **Then** the target pins that `configVersion` and a target built from a different version is a different target.
   **Type**: unit
3. **Given** a composite key, **When** a document is stored and read back through the store, **Then** the round-trip preserves the key fields and the `configVersion`.
   **Type**: unit

---

### User Story 5 - On-device transports implement the ports (Priority: P2)

As a Flutter app developer, the WebView/browser transport and the artifact sink are implemented on-device behind the same ports the engine defines, so the engine never imports Flutter and the device never re-implements engine logic.

**Why this priority**: The engine must stay platform-free; the device is where rendering and file storage actually happen.

**Independent Test**: Run the port conformance suite against the on-device implementations with a scripted transport, and assert the engine package has no Flutter import.

**Acceptance Scenarios**:

1. **Given** the `BrowserTransport` port, **When** the on-device implementation is exercised through the conformance suite, **Then** it satisfies the same contract as the scripted test transport.
   **Type**: integration
2. **Given** the `ArtifactSink` port, **When** an artifact is written on-device, **Then** it is written once per handle and readable back by handle.
   **Type**: integration
3. **Given** the engine package, **When** its imports are inspected, **Then** it imports no Flutter and no concrete transport.
   **Type**: unit

---

### Edge Cases

- The process is killed between a phase's side effect (artifact/database write) and its checkpoint: on restart the phase's idempotent commit must make the side effect observable exactly once, never twice.
- Two commands with the same `targetId` but different `configVersion`: they are distinct tasks and both may run; a completed task from an older config version must not be replayed for the newer one.
- A browser render outlives the default task lease: the lease must be sized by the application or renewed by the phase, otherwise the phase cannot record its checkpoint.
- An entity owned by a library package (for example the listing family) is referenced by `di:`/`repository:` steps: those steps must resolve it by import, not by an in-tree path.
- A reaction subscriber throws: the phase outcome is not lost, and the failure is reported as a typed reaction-handler failure.
- The same phase completes twice due to a duplicate event: the artifact sink and the run record are idempotent per `(taskId, phase, attempt)`.
- `configVersion` is missing or malformed in a target: identity extraction refuses the command with a typed failure instead of minting a task with a null identity component.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The generator MUST emit a durable task use case from a `@ZfaDurableTask` declaration, preserving declared phase order and declared identity fields.
  traces: ScrapeAndParseTaskUseCase
- **FR-002**: The generated use case MUST extract identity exactly from the declared identity fields (`targetId`, `configVersion` for the scraper), and MUST refuse a command whose identity component is missing or malformed with a typed failure.
- **FR-003**: A phase marked memoized MUST NOT re-execute after its checkpoint was committed, including across a process kill and restart.
- **FR-004**: A phase output declared as retained MUST be written through the artifact sink exactly once per `(taskId, phase, attempt)` and be readable by later phases.
- **FR-005**: Every phase transition MUST publish a typed reaction on the reaction bus; the scraper MUST NOT need a hand-written observer to receive stage events.
  traces: ScrapePhaseCompleted
- **FR-006**: The generated host bootstrap MUST register the durable task, its ports, its store adapters and its reaction subscriptions, and MUST hydrate stores at startup with a typed startup report.
- **FR-007**: The application MUST be able to size the task lease (or renew it per phase) so a phase longer than the default lease can still record its checkpoint.
- **FR-008**: The scraper application MUST NOT depend on the retired v7 monolith or its surface shim; every framework import MUST resolve to the hosted kernel's public vocabulary.
- **FR-009**: `zfa proof check --app` MUST fail on a hand-written file that replaces glue the generator emits, on a v7 locator/reactivity import, on a `CancelToken`, and on a wall-clock read inside a phase.
- **FR-010**: `ScraperConfig` MUST be a composite-key entity whose principal fields are exactly `channel`, `country`, `pageKind`, and it MUST carry a `configVersion`; the store MUST retain every version for a key and a version-qualified lookup MUST return the pinned document.
  traces: ScraperConfig
- **FR-011**: `ScrapeTarget` MUST pin the `configVersion` of the configuration it was built from, and identity MUST include it.
  traces: ScrapeTarget
- **FR-012**: `ParserOptions` MUST be expressible as a closed union of variants generated from the declared parser kinds, so a parser option set is one type with variants rather than one class per parser type; adding a parser kind regenerates the union.
  traces: ParserOptions
- **FR-013**: The browser transport and artifact sink MUST be ports with on-device implementations that pass the same conformance suite as the scripted test implementations.
  traces: BrowserTransport
- **FR-014**: The engine-facing packages MUST NOT import Flutter; the on-device implementations MUST live in the Flutter-facing packages.
- **FR-015**: `ScrapeRun` records (`startedAtMillis`, `durationMillis`, `requestCount`, `outcome`, `configVersion`, `failureCategory`) MUST be persisted in the host store so a UI can observe runs reactively.
  traces: ScrapeRun

### Non-Functional Requirements

- **NFR-001**: Every generated artifact MUST be reproducible: regenerating from an unchanged declaration produces an identical tree (the self-host verify gate is byte-locked).
- **NFR-002**: A slice that touches `lib/` MUST carry a green TDD verification or an explicit, dated test-after waiver.
- **NFR-003**: The engine core MUST keep zero `zuraffa` runtime dependency beyond the kernel; the adapter consumes `zuraffa_core` natively inside `dart_web_scraper` (no separate adapter wrapper package), across the three-package DAG `dws_contract` (models and ports), `dart_web_scraper` (engine plus `DwsModule extends ZfaModule`) and `dws_testing` (port fakes and the differential gate).

## Layer Contracts

**Function**:
- `ScrapeAndParseTaskUseCase`: `execute(ScrapeCommand, ZfaContext) -> Future<Result<ScrapeRun, AppFailure>>`
- `HttpTransport`: `send(HttpRequestPlan, ZfaContext) -> Future<Result<HttpResponse, AppFailure>>`
- `BrowserTransport`: `render(BrowserRequest, ZfaContext) -> Future<Result<RenderedDocument, AppFailure>>`
- `ArtifactSink`: `write(ArtifactHandle, List<int>) -> Future<Result<ArtifactRef, AppFailure>>`
- `ConfigStore`: `load(ScraperConfigKey, {String? configVersion}) -> Future<Result<ScraperConfig, AppFailure>>`
- `SessionStore`: `snapshot(SessionScope, ZfaContext) -> Future<Result<SessionSnapshot, AppFailure>>`

**Domain**:
- `ScrapeRequest`: `toCommand() -> ScrapeCommand`
- `ParserConfig`: `compile() -> Result<CompiledParsePlan, AppFailure>`
- `ParserDependencyGraph`: `resolve(DocumentId) -> Result<List<DocumentId>, AppFailure>`

**Presentation**:
- `ScrapeRunPresenter`: `watch(ScrapeTarget) -> Stream<ScrapeRun>`

### Key Entities

| Entity | Fields | Purpose |
| -- | -- | -- |
| `ScraperConfig` | `channel: String`, `country: String`, `pageKind: String`, `configVersion: String`, `document: ScraperConfigDocument` | The composite-key configuration a target is resolved against |
| `ParserOptions` | union variants: `html`, `json`, `regex`, `css`, `xpath` (closed set generated from the declared parser kinds, each with its own fields) | One closed union for parser option sets |
| `ScrapeTarget` | `targetId: String`, `sellerKey: SellerKey`, `documentId: String`, `slots: Map<String, String>`, `configVersion: String` | One addressable page pinned to a config version |
| `ScrapeRun` | `startedAtMillis: int`, `durationMillis: int`, `requestCount: int`, `outcome: String`, `configVersion: String`, `failureCategory: String?` | One attempt ledger, observed reactively by the UI |
| `ScrapePhaseCompleted` | `taskId: String`, `targetId: String`, `phase: String`, `attempt: int`, `atMillis: int` | The typed reaction replacing the hand-written observer; `atMillis` is stamped by the kernel/reaction bus, never read inside the phase |

## Lanes

```yaml
Lanes:
  - lane: CORE
    behaviors: [A1-A15, U1-U12, U14-U15]
    flutter_allowed: false
  - lane: SKIN
    behaviors: [A16-A18, U13]
    flutter_allowed: true
```

Behavior-id derivation: A1-A6 are US1's scenarios (generated durable task),
A7-A9 US2's (bootstrap registration), A10-A12 US3's (kernel-only imports),
A13-A15 US4's (composite-key config), A16-A18 US5's (on-device transports);
U1-U12 and U15 route FR-001..FR-012 and FR-015 (engine-side adapter
behaviors), U13 the on-device port implementations (FR-013), and U14 the
no-Flutter boundary that the CORE lane enforces on engine-facing packages
(FR-014). `## Skin Contract` is omitted: this feature designs no UI surface,
only port implementations behind an existing contract.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A fixture application with one durable task declaration generates and runs end to end with zero hand-written use case, dispatcher, or middleware files.
- **SC-002**: Killing the application after the `fetch` commit and restarting produces one `fetch` execution, one `parse` execution, and one artifact write per handle across both processes.
- **SC-003**: A seeded violation in the adapter is rejected before build: each of the four fixtures (hand-written glue, a retired-version import, a cancelled-token read, a wall-clock read in a phase) fails the gate, and the clean adapter passes it.
- **SC-004**: The adapter resolves only the hosted kernel from the framework: no retired framework package and no path-import of a retired monolith appears in its resolved dependency graph.
- **SC-005**: A composite-key lookup distinguishes all documents that differ in `channel`, `country`, or `pageKind`; a version-qualified lookup returns the document pinned to a requested `configVersion`, verified over a generated corpus.
- **SC-006**: The on-device transport implementations pass the same conformance suite as the scripted implementations, with the same pass count.

## Assumptions

- The engine redesign itself (parser plans, listing family, request planning, transports) is owned by the `dart_web_scraper` v8 chain (#370–#384) and its architecture spec #427; this feature consumes its outputs and does not redesign them.
- The public scraper package moves to the `8.0.0-dev.N` line (dart_web_scraper#384), superseding the `6.0.0` figure in the issue text.
- Transports, artifact sink, config store and session store are ports defined in `dws_contract` and consumed by `dart_web_scraper` through `DwsModule extends ZfaModule`; the framework surface is `zuraffa_core` consumed natively, with no separate `dart_web_scraper_zuraffa` wrapper package (amended by the issue's three-package consolidation revision).
- The framework capabilities needed by the adapter (durable task generation, bootstrap registration, proof checks, composite keys) land in zuraffa/zuraffa_codegen/zorphy through their own issues; this feature's dependencies are: arrrrny/dart_web_scraper#374, arrrrny/dart_web_scraper#377, arrrrny/zuraffa#2373, arrrrny/zuraffa#2374, arrrrny/zuraffa#2377, arrrrny/zuraffa_codegen#230, arrrrny/zuraffa_codegen#232, arrrrny/zorphy#843.
- Repository visibility is public, so the GitHub check rollup is a real merge gate in addition to `scripts/local_ci.sh`.
- The default branch is `master`.
