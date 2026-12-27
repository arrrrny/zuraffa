import 'dart:io';

import 'package:zuraffa/zuraffa.dart';

import 'example_harness.dart';

/// REQ-04: Durable storage backends (`JsonlDurableStorage`,
/// `SqliteDurableStorage`).
Future<void> checkReq04DurableStorage() async {
  await withTempDir((dir) async {
    await _verifyDurableBackend(
      name: 'JsonlDurableStorage',
      file: File('${dir.path}/durable.jsonl'),
      open: (f) => JsonlDurableStorage.open(f),
      close: (s) => (s as JsonlDurableStorage).close(),
    );
    await _verifyDurableBackend(
      name: 'SqliteDurableStorage',
      file: File('${dir.path}/durable.db'),
      open: (f) => SqliteDurableStorage.open(f),
      close: (s) => (s as SqliteDurableStorage).close(),
    );
  });
}

Future<void> _verifyDurableBackend({
  required String name,
  required File file,
  required Future<Object> Function(File file) open,
  required Future<void> Function(Object storage) close,
}) async {
  final storage = await open(file);
  try {
    // Single-owner lock must refuse a concurrent open on the same file.
    var refused = false;
    try {
      final second = await open(file);
      await close(second);
    } on AppFailure catch (failure) {
      refused = failure.code == 'storage.lock_held';
    }
    check(
      refused,
      '$name should refuse concurrent open with storage.lock_held',
    );

    final journal = storage as ZfaJournalStorage;
    final idempotency = storage as ZfaIdempotencyStorage;
    final outbox = storage as ZfaOutboxStorage;
    final tasks = storage as ZfaTaskStorage;

    // Journal round-trip.
    final wal1 = ZfaWalRecord(
      sequence: 1,
      intentName: 'CreateTask',
      intentDigest: 'd1',
      status: ZfaWalStatus.pending,
    );
    final wal2 = ZfaWalRecord(
      sequence: 2,
      intentName: 'UpdateTask',
      intentDigest: 'd2',
      status: ZfaWalStatus.pending,
    );
    await journal.append(wal1);
    await journal.append(wal2);
    checkEquals(await journal.maxSequence(), 2, '$name maxSequence');
    checkEquals(
      (await journal.readUncommitted()).length,
      2,
      '$name readUncommitted',
    );
    await journal.markCommitted(wal1.recordId);
    checkEquals(
      (await journal.readUncommitted()).length,
      1,
      '$name readUncommitted after commit',
    );

    // Idempotency round-trip.
    final idem = ZfaIdempotencyRecord.fromTrusted(
      requestId: 'req-1',
      ownerId: 'owner-1',
      leaseExpiresAtMillis: 5000,
      status: ZfaIdempotencyStatus.inFlight,
      replayPolicy: ZfaReplayPolicy.safe,
    );
    check(
      await idempotency.tryAcquire(idem, nowMillis: 100),
      '$name idempotency tryAcquire',
    );
    check(
      await idempotency.renew(
        requestId: 'req-1',
        ownerId: 'owner-1',
        newLeaseExpiresAtMillis: 9000,
      ),
      '$name idempotency renew',
    );
    await idempotency.commit(
      idem.copyWith(
        status: ZfaIdempotencyStatus.committed,
        completedAtMillis: 200,
      ),
    );

    // Outbox round-trip.
    final entry = ZfaOutboxEntry(
      entryId: 'e1',
      entityType: 'TaskItem',
      entityKeyWire: const <String, Object?>{'id': 't1'},
      requestId: 'req-1',
      patchWire: const <String, Object?>{'title': 'Ship'},
      createdAtMillis: 100,
    );
    await outbox.enqueue(entry);
    await outbox.saveCursor('cursor-1');
    checkEquals(await outbox.loadCursor(), 'cursor-1', '$name loadCursor');

    // Task round-trip.
    final task = ZfaTaskRecord.fromTrusted(
      taskId: 'task-1',
      taskName: 'sync',
      taskVersion: 1,
      status: ZfaTaskStatus.running,
      initialWireInput: const <String, Object?>{'k': 'v'},
      ownerId: 'owner-1',
      leaseExpiresAtMillis: 5000,
    );
    await tasks.upsertTask(task);
    await tasks.saveCheckpoint(
      ZfaTaskCheckpoint.fromTrusted(
        taskId: 'task-1',
        taskName: 'sync',
        taskVersion: 1,
        phaseName: 'step-1',
        phaseIndex: 0,
        status: ZfaCheckpointStatus.committed,
        wireInput: const <String, Object?>{},
      ),
      ownerId: 'owner-1',
    );
  } finally {
    await close(storage);
  }

  // Closing twice must be idempotent.
  await close(storage);

  // Reopen from disk and verify durability and order.
  final reopened = await open(file);
  try {
    final journal = reopened as ZfaJournalStorage;
    final idempotency = reopened as ZfaIdempotencyStorage;
    final outbox = reopened as ZfaOutboxStorage;
    final tasks = reopened as ZfaTaskStorage;

    final replayedJournal = await journal.readAll();
    checkEquals(replayedJournal.length, 2, '$name journal length after reopen');
    checkListEquals(replayedJournal.map((r) => r.sequence).toList(), <int>[
      1,
      2,
    ], '$name journal order after reopen');
    checkEquals(
      replayedJournal.first.status,
      ZfaWalStatus.committed,
      '$name journal committed status after reopen',
    );
    checkEquals(
      (await idempotency.load('req-1'))?.status,
      ZfaIdempotencyStatus.committed,
      '$name idempotency status after reopen',
    );
    checkListEquals(
      (await outbox.readPending()).map((e) => e.entryId).toList(),
      <String>['e1'],
      '$name outbox pending after reopen',
    );
    checkEquals(
      await outbox.loadCursor(),
      'cursor-1',
      '$name cursor after reopen',
    );
    checkEquals(
      (await tasks.loadTask('task-1'))?.taskName,
      'sync',
      '$name task after reopen',
    );
    checkEquals(
      (await tasks.loadCheckpoints('task-1')).length,
      1,
      '$name checkpoint after reopen',
    );
  } finally {
    await close(reopened);
  }
}
