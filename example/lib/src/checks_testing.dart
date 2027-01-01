import 'dart:async';

import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

import 'example_harness.dart';

ZfaTaskRecord _sampleTask({String taskId = 'task-1', String ownerId = 'o1'}) =>
    ZfaTaskRecord.fromTrusted(
      taskId: taskId,
      taskName: 'demo',
      taskVersion: 1,
      status: ZfaTaskStatus.running,
      initialWireInput: const <String, Object?>{'n': 1},
      ownerId: ownerId,
      leaseExpiresAtMillis: 1000,
    );

ZfaTaskCheckpoint _sampleCheckpoint({String taskId = 'task-1'}) =>
    ZfaTaskCheckpoint.fromTrusted(
      taskId: taskId,
      taskName: 'demo',
      taskVersion: 1,
      phaseName: 'reserve',
      phaseIndex: 0,
      status: ZfaCheckpointStatus.pending,
      wireInput: const <String, Object?>{},
    );

ZfaIdempotencyRecord _sampleIdempotency({String requestId = 'req-1'}) =>
    ZfaIdempotencyRecord.fromTrusted(
      requestId: requestId,
      ownerId: 'o1',
      leaseExpiresAtMillis: 1000,
      status: ZfaIdempotencyStatus.inFlight,
      replayPolicy: ZfaReplayPolicy.safe,
    );

ZfaWalRecord _sampleWal(int seq) => ZfaWalRecord(
  sequence: seq,
  intentName: 'CreateTask',
  intentDigest: 'd-$seq',
  status: ZfaWalStatus.pending,
);

ZfaOutboxEntry _sampleOutbox({String entryId = 'out-1'}) => ZfaOutboxEntry(
  entryId: entryId,
  entityType: 'TaskItem',
  entityKeyWire: const <String, Object?>{'id': 't1'},
  requestId: 'req-1',
  patchWire: const <String, Object?>{'title': 'x'},
  createdAtMillis: 10,
);

final AppFailure _faultFailure = AppFailure.storage(
  message: 'injected fault',
  code: 'example.injected',
);

/// REQ-09: `zuraffa_testing.dart` — Fault injectors and `LeaseStealer`.
Future<void> checkReq09FaultInjectorsAndLeaseStealer() async {
  // FaultInjectingDataSource & FaultInjectingProvider expose full ZfaStoreOp.
  const fiDataSource = FaultInjectingDataSource();
  const fiProvider = FaultInjectingProvider();
  checkEquals(
    fiDataSource.faultableOps.join(','),
    ZfaStoreOp.values.join(','),
    'FaultInjectingDataSource.faultableOps',
  );
  checkEquals(
    fiProvider.faultableOps.join(','),
    ZfaStoreOp.values.join(','),
    'FaultInjectingProvider.faultableOps',
  );

  // FaultInjectingIdempotencyStorage — every ZfaIdempotencyStorageOp fires once.
  final idemStorage = FaultInjectingIdempotencyStorage(
    InMemoryIdempotencyStorage(),
  );
  final idemOps = <ZfaIdempotencyStorageOp, Future<Object?> Function()>{
    ZfaIdempotencyStorageOp.load: () => idemStorage.load('req-1'),
    ZfaIdempotencyStorageOp.tryAcquire: () =>
        idemStorage.tryAcquire(_sampleIdempotency(), nowMillis: 0),
    ZfaIdempotencyStorageOp.renew: () => idemStorage.renew(
      requestId: 'req-1',
      ownerId: 'o1',
      newLeaseExpiresAtMillis: 2000,
    ),
    ZfaIdempotencyStorageOp.commit: () =>
        idemStorage.commit(_sampleIdempotency()),
    ZfaIdempotencyStorageOp.release: () =>
        idemStorage.release('req-1', ownerId: 'o1'),
    ZfaIdempotencyStorageOp.compactExpired: () =>
        idemStorage.compactExpired(beforeMillis: 10),
  };
  for (final op in ZfaIdempotencyStorageOp.values) {
    final call = idemOps[op]!;
    idemStorage.fail(op, times: 1, failure: _faultFailure);
    await checkThrowsAsync<AppFailure>(call, 'Idempotency $op single-shot');
    checkEquals(idemStorage.queuedFaults(op), 0, 'Idempotency $op drained');
    await call();
  }

  // FaultInjectingJournalStorage — every ZfaJournalStorageOp fires once.
  final journalStorage = FaultInjectingJournalStorage(InMemoryJournalStorage());
  final journalOps = <ZfaJournalStorageOp, Future<Object?> Function()>{
    ZfaJournalStorageOp.append: () => journalStorage.append(_sampleWal(1)),
    ZfaJournalStorageOp.markCommitted: () =>
        journalStorage.markCommitted('wal-1-d-1'),
    ZfaJournalStorageOp.readUncommitted: () => journalStorage.readUncommitted(),
    ZfaJournalStorageOp.readAll: () => journalStorage.readAll(),
    ZfaJournalStorageOp.compactThrough: () => journalStorage.compactThrough(0),
    ZfaJournalStorageOp.maxSequence: () => journalStorage.maxSequence(),
  };
  for (final op in ZfaJournalStorageOp.values) {
    final call = journalOps[op]!;
    journalStorage.inject(op, _faultFailure);
    await checkThrowsAsync<AppFailure>(call, 'Journal $op single-shot');
    checkEquals(journalStorage.queuedFaults(op), 0, 'Journal $op drained');
    await call();
  }

  // FaultInjectingOutboxStorage — every ZfaOutboxStorageOp fires once.
  final outboxStorage = FaultInjectingOutboxStorage(InMemoryOutboxStorage());
  final outboxOps = <ZfaOutboxStorageOp, Future<Object?> Function()>{
    ZfaOutboxStorageOp.enqueue: () => outboxStorage.enqueue(_sampleOutbox()),
    ZfaOutboxStorageOp.upsert: () => outboxStorage.upsert(_sampleOutbox()),
    ZfaOutboxStorageOp.findByKey: () => outboxStorage.findByKey(
      'TaskItem',
      const <String, Object?>{'id': 't1'},
    ),
    ZfaOutboxStorageOp.readPending: () => outboxStorage.readPending(),
    ZfaOutboxStorageOp.readDue: () => outboxStorage.readDue(100),
    ZfaOutboxStorageOp.markDelivered: () =>
        outboxStorage.markDelivered('out-1'),
    ZfaOutboxStorageOp.stampAttempt: () => outboxStorage.stampAttempt(
      const <String>['out-1'],
      attemptDelta: 1,
      nextRetryAtMillis: 200,
      lastError: 'err',
    ),
    ZfaOutboxStorageOp.compactDelivered: () => outboxStorage.compactDelivered(),
    ZfaOutboxStorageOp.loadCursor: () => outboxStorage.loadCursor(),
    ZfaOutboxStorageOp.saveCursor: () => outboxStorage.saveCursor('c1'),
    ZfaOutboxStorageOp.clearCursor: () => outboxStorage.clearCursor(),
  };
  for (final op in ZfaOutboxStorageOp.values) {
    final call = outboxOps[op]!;
    outboxStorage.inject(op, _faultFailure);
    await checkThrowsAsync<AppFailure>(call, 'Outbox $op single-shot');
    checkEquals(outboxStorage.queuedFaults(op), 0, 'Outbox $op drained');
    await call();
  }

  // FaultInjectingTaskStorage — every ZfaTaskStorageOp fires once + tornWrite.
  final taskStorage = FaultInjectingTaskStorage(InMemoryTaskStorage());
  final taskOps = <ZfaTaskStorageOp, Future<Object?> Function()>{
    ZfaTaskStorageOp.upsertTask: () => taskStorage.upsertTask(_sampleTask()),
    ZfaTaskStorageOp.loadTask: () => taskStorage.loadTask('task-1'),
    ZfaTaskStorageOp.tryAcquire: () =>
        taskStorage.tryAcquire(_sampleTask(), nowMillis: 0),
    ZfaTaskStorageOp.renewLease: () => taskStorage.renewLease(
      taskId: 'task-1',
      ownerId: 'o1',
      newLeaseExpiresAtMillis: 2000,
    ),
    ZfaTaskStorageOp.updateTaskStatus: () => taskStorage.updateTaskStatus(
      'task-1',
      ZfaTaskStatus.running,
      ownerId: 'o1',
    ),
    ZfaTaskStorageOp.listIncompleteTasks: () =>
        taskStorage.listIncompleteTasks(),
    ZfaTaskStorageOp.listDueTasks: () => taskStorage.listDueTasks(0),
    ZfaTaskStorageOp.recordAttempt: () => taskStorage.recordAttempt(
      taskId: 'task-1',
      ownerId: 'o1',
      attemptCount: 1,
      nextAttemptAtMillis: null,
      lastFailure: const <String, Object?>{},
      updatedAtMillis: 10,
    ),
    ZfaTaskStorageOp.saveCheckpoint: () =>
        taskStorage.saveCheckpoint(_sampleCheckpoint(), ownerId: 'o1'),
    ZfaTaskStorageOp.loadCheckpoints: () =>
        taskStorage.loadCheckpoints('task-1'),
    ZfaTaskStorageOp.compactCompletedBefore: () =>
        taskStorage.compactCompletedBefore(10),
  };
  for (final op in ZfaTaskStorageOp.values) {
    final call = taskOps[op]!;
    taskStorage.inject(op, _faultFailure);
    await checkThrowsAsync<AppFailure>(call, 'Task $op single-shot');
    checkEquals(taskStorage.queuedFaults(op), 0, 'Task $op drained');
    await call();
  }
  taskStorage.tornWrite(ZfaTaskStorageOp.upsertTask);
  await checkThrowsAsync<AppFailure>(
    () => taskStorage.upsertTask(_sampleTask(taskId: 'torn-1')),
    'Task tornWrite throws storage.torn_write',
  );
  check(
    await taskStorage.loadTask('torn-1') != null,
    'tornWrite forwarded write before failing',
  );

  // LeaseStealer fences stale owner on renewLease and saveCheckpoint.
  final leaseTasks = InMemoryTaskStorage();
  final clock = ZfaVirtualClock(0);
  await leaseTasks.upsertTask(_sampleTask(taskId: 'lease-1', ownerId: 'a'));
  final stealer = LeaseStealer(leaseTasks, clock);
  check(
    await stealer.acquire('lease-1', 'b'),
    'LeaseStealer.acquire succeeds for owner b',
  );
  check(
    !await leaseTasks.renewLease(
      taskId: 'lease-1',
      ownerId: 'a',
      newLeaseExpiresAtMillis: 5000,
    ),
    'stale owner a renewLease rejected after steal',
  );
  check(
    !await leaseTasks.saveCheckpoint(
      _sampleCheckpoint(taskId: 'lease-1'),
      ownerId: 'a',
    ),
    'stale owner a checkpoint rejected after steal',
  );
  check(
    await leaseTasks.saveCheckpoint(
      _sampleCheckpoint(taskId: 'lease-1'),
      ownerId: 'b',
    ),
    'new owner b checkpoint accepted after steal',
  );
}

/// REQ-10: `zuraffa_testing.dart` — Proof harness builder, refresh cycle,
/// differential gate, and X-Ray helpers.
Future<void> checkReq10ProofRefreshDiffAndXray() async {
  // 1. ZfaProofHarnessBuilder (+ re-export ZfaProofFlow from core testing).
  const harness = ZfaProofHarnessBuilder();
  check(harness.injectFakes, 'ZfaProofHarnessBuilder.injectFakes default');
  check(
    harness.deterministicClock,
    'ZfaProofHarnessBuilder.deterministicClock default',
  );
  final suiteReport = harness.certify(<ZfaProofFlow>[]);
  check(
    suiteReport.survivingIds.isEmpty && suiteReport.emptyFlows.isEmpty,
    'empty proof suite report has no surviving mutants or empty flows',
  );

  // 2. RefreshCycleProof. Pinned to the Unix epoch so the fired instants are
  // the literal interval boundaries (ZfaVirtualClock(0) seeds from
  // 2026-01-01T00:00:00Z per ZFC-016, not epoch 0).
  final cycleClock = ZfaVirtualClock.atEpoch(DateTime.utc(1970));
  final cycleProof = RefreshCycleProof(
    clock: cycleClock,
    interval: const Duration(minutes: 15),
  );
  final firedTimes = <int>[];
  await cycleProof.run(3, (clock) async {
    firedTimes.add(clock.nowMillis);
  });
  cycleProof.expectFired(3);
  checkListEquals(firedTimes, <int>[
    900000,
    1800000,
    2700000,
  ], 'RefreshCycleProof fires on each interval boundary');
  checkThrows<ZfaMisuseError>(
    () => cycleProof.expectFired(2),
    'RefreshCycleProof.expectFired detects wrong count',
  );

  // 3. RefreshCycleScenario & RefreshCycleScenarioProof.
  final listings = <String>['s1/a', 's1/b', 's2/a', 's2/b'];
  final published = <String, int>{};
  final idempotency = InMemoryIdempotencyStorage();
  final scenario =
      RefreshCycleScenario(
          loadListings: () async => listings,
          listingKey: (item) => '$item',
          publish: (item) async {
            final key = '$item';
            final record = _sampleIdempotency(requestId: 'pub:$key');
            if (!await idempotency.tryAcquire(record, nowMillis: 0)) return;
            published[key] = (published[key] ?? 0) + 1;
            await idempotency.commit(
              record.copyWith(
                status: ZfaIdempotencyStatus.committed,
                completedAtMillis: 1,
              ),
            );
          },
          sellers: 2,
          targetsPerSeller: 2,
        )
        ..killBefore(phase: 'publish', seller: 1)
        ..restart();
  final RefreshCycleScenarioProof scenarioProof = await scenario.run(
    ZfaVirtualClock(0),
  );
  checkEquals(scenarioProof.fetchCount(seller: 1), 2, 'memoized fetch count');
  checkEquals(
    scenarioProof.publishCount(listing: 's2/a'),
    1,
    'idempotent publish count',
  );
  check(
    published.length == 4 && published.values.every((c) => c == 1),
    'RefreshCycleScenario published every listing once',
  );

  // 4. WorldDifferentialGate — parity and drift detection.
  const gate = WorldDifferentialGate();
  final same = gate.run(<String, Object? Function()>{
    for (final world in WorldDifferentialGate.worlds)
      world: () => <String, Object?>{
        'items': <int>[1, 2],
      },
  });
  check(
    gate.isParity(same),
    'WorldDifferentialGate parity on identical worlds',
  );
  final drifting = gate.run(<String, Object? Function()>{
    for (final world in WorldDifferentialGate.worlds)
      world: () => <String, Object?>{
        'items': world == 'SQLite' ? <int>[1, 3] : <int>[1, 2],
      },
  });
  check(
    !gate.isParity(drifting),
    'WorldDifferentialGate flags diverging world',
  );
  final durableParity = await gate.runDurable(
    tasks: <String, ZfaTaskStorage>{
      'InMemory': InMemoryTaskStorage(),
      'FileWal': InMemoryTaskStorage(),
    },
    outboxes: <String, ZfaOutboxStorage>{
      'InMemory': InMemoryOutboxStorage(),
      'FileWal': InMemoryOutboxStorage(),
    },
    program: (_, tasks, outbox) async {
      await tasks.upsertTask(_sampleTask());
      await outbox.enqueue(_sampleOutbox());
    },
  );
  check(durableParity, 'WorldDifferentialGate.runDurable parity');

  // 5. X-Ray helpers.
  checkEquals(xrayExtensionPrefix, 'ext.zuraffa.', 'xrayExtensionPrefix');
  check(isXrayExtension('ext.zuraffa.describe'), 'isXrayExtension true');
  check(!isXrayExtension('ext.other.describe'), 'isXrayExtension false');
  checkEquals(
    xrayExtensionOf('describe', const <String, String>{'describe': 'describe'}),
    'ext.zuraffa.describe',
    'xrayExtensionOf hit',
  );
  checkEquals(
    xrayExtensionOf('missing', const <String, String>{}),
    null,
    'xrayExtensionOf miss',
  );
  checkEquals(
    xrayExtensions(const <String>[
      'ext.other.x',
      'ext.zuraffa.tree',
      'ext.zuraffa.describe',
      'ext.zuraffa.tree',
    ]).join(','),
    'ext.zuraffa.describe,ext.zuraffa.tree',
    'xrayExtensions sorted unique',
  );

  final validDescribe = <String, Object?>{
    'route': '/tasks',
    'path': '/tasks/1',
    'storeTypes': <String>['TaskItem'],
    'intents': <String>['CreateTask'],
    'streams': <String>['tasks'],
    'ui': true,
  };
  final validTree = <String, Object?>{
    'tree': <String, Object?>{
      'type': 'Scaffold',
      'children': <Map<String, Object?>>[
        <String, Object?>{'type': 'Text', 'label': 'Tasks'},
      ],
    },
  };
  expectXrayCoherent(validDescribe, tree: validTree);
  checkThrows<AppFailure>(
    () => expectXrayCoherent(<String, Object?>{
      ...validDescribe,
      'route': 'relative/path',
    }),
    'expectXrayCoherent rejects relative route',
  );
  checkThrows<AppFailure>(
    () => expectXrayCoherent(<String, Object?>{
      ...validDescribe,
      'ui': false,
    }, tree: validTree),
    'expectXrayCoherent rejects tree when ui is false',
  );
  check(
    matchesXrayUiTree(validTree['tree'], <String, Object?>{
      'type': 'Scaffold',
      'children': <Map<String, Object?>>[
        <String, Object?>{'type': 'Text'},
      ],
    }),
    'matchesXrayUiTree matches subset',
  );
  check(
    !matchesXrayUiTree(
      <String, Object?>{'type': 'Scaffold', 'children': <Object>[]},
      <String, Object?>{
        'type': 'Scaffold',
        'children': <Map<String, Object?>>[
          <String, Object?>{'type': 'Text'},
        ],
      },
    ),
    'matchesXrayUiTree rejects missing child',
  );
}
