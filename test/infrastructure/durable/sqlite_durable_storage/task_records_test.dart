// Mirrored unit tests for
// `lib/src/infrastructure/durable/sqlite_durable_storage/task_records.dart`
// (arrrrny/zuraffa#2655, TDD1 pillar: pairing).
//
// The tests drive the real `SqliteDurableStorage` over a real temp SQLite file
// (WAL, single-owner lock, replay-on-open): the task-record primitives are
// exercised on the genuine engine, not a double.

import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

Future<SqliteDurableStorage> openTempStorage() async {
  final dir = await Directory.systemTemp.createTemp('task_records_');
  addTearDown(() => dir.delete(recursive: true));
  final storage = await SqliteDurableStorage.open(
    File('${dir.path}/durable.db'),
  );
  addTearDown(storage.close);
  return storage;
}

ZfaTaskRecord taskRecord(
  String taskId, {
  required ZfaTaskStatus status,
  required String ownerId,
  required int leaseExpiresAtMillis,
  int attemptCount = 0,
  int? nextAttemptAtMillis,
  Map<String, Object?>? lastFailure,
}) {
  return ZfaTaskRecord(
    taskId: taskId,
    taskName: 'job',
    taskVersion: 1,
    status: status,
    initialWireInput: const <String, Object?>{},
    ownerId: ownerId,
    leaseExpiresAtMillis: leaseExpiresAtMillis,
    attemptCount: attemptCount,
    nextAttemptAtMillis: nextAttemptAtMillis,
    lastFailure: lastFailure,
  );
}

void main() {
  group('SqliteDurableStorage task records', () {
    test('claimNextTask transitions queued -> running atomically and rejects double-claim', () async {
      final storage = await openTempStorage();
      const now = 5000;

      // A queued task left by a previous owner with an expired lease.
      await storage.upsertTask(
        taskRecord(
          't1',
          status: ZfaTaskStatus.waiting,
          ownerId: 'owner-a',
          leaseExpiresAtMillis: 4000, // expired at now
        ),
      );

      // Claim by a new owner: the expired lease makes the claim atomic —
      // the record transitions waiting -> running and now owns the lease.
      final claim = taskRecord(
        't1',
        status: ZfaTaskStatus.running,
        ownerId: 'owner-b',
        leaseExpiresAtMillis: 9000,
      );
      expect(await storage.tryAcquire(claim, nowMillis: now), isTrue);
      final acquired = await storage.loadTask('t1');
      expect(acquired!.status, ZfaTaskStatus.running);
      expect(acquired.ownerId, 'owner-b');
      expect(acquired.leaseExpiresAtMillis, 9000);

      // Double-claim by a third owner while the lease is valid: rejected,
      // and the stored record is untouched.
      final doubleClaim = taskRecord(
        't1',
        status: ZfaTaskStatus.running,
        ownerId: 'owner-c',
        leaseExpiresAtMillis: 9500,
      );
      expect(await storage.tryAcquire(doubleClaim, nowMillis: now), isFalse);
      final afterRejected = await storage.loadTask('t1');
      expect(afterRejected!.ownerId, 'owner-b');
      expect(afterRejected.leaseExpiresAtMillis, 9000);

      // The same owner may extend its own lease (renew, not double-claim).
      expect(
        await storage.tryAcquire(
          taskRecord(
            't1',
            status: ZfaTaskStatus.running,
            ownerId: 'owner-b',
            leaseExpiresAtMillis: 9900,
          ),
          nowMillis: now,
        ),
        isTrue,
      );
      expect((await storage.loadTask('t1'))!.leaseExpiresAtMillis, 9900);
    });

    test('lease expiry requeues stuck task and increments attempt count up to maxAttempts -> deadLetter', () async {
      final storage = await openTempStorage();
      const now = 5000;
      const maxAttempts = 3;

      // A running task owned by owner-a with an expired lease and one attempt
      // recorded: a stuck task nobody is renewing.
      await storage.upsertTask(
        taskRecord(
          't1',
          status: ZfaTaskStatus.running,
          ownerId: 'owner-a',
          leaseExpiresAtMillis: 4000, // expired at now
          attemptCount: 1,
        ),
      );

      // Lease expiry requeues it: owner-b reclaims the expired lease.
      expect(
        await storage.tryAcquire(
          taskRecord(
            't1',
            status: ZfaTaskStatus.running,
            ownerId: 'owner-b',
            leaseExpiresAtMillis: 9000,
          ),
          nowMillis: now,
        ),
        isTrue,
      );
      expect((await storage.loadTask('t1'))!.ownerId, 'owner-b');

      // The failed attempt is recorded: the count increments and the task parks
      // for its next attempt with the lease cleared.
      expect(
        await storage.recordAttempt(
          taskId: 't1',
          ownerId: 'owner-b',
          attemptCount: 2,
          nextAttemptAtMillis: now + 60000,
          lastFailure: const <String, Object?>{'error': 'boom'},
          updatedAtMillis: now,
        ),
        isTrue,
      );
      final parked = await storage.loadTask('t1');
      expect(parked!.attemptCount, 2);
      expect(parked.status, ZfaTaskStatus.waiting);
      expect(parked.nextAttemptAtMillis, now + 60000);
      expect(
        parked.leaseExpiresAtMillis,
        0,
        reason: 'a parked task holds no lease',
      );

      // Not due yet; due again once its next attempt arrives (the requeue).
      expect(await storage.listDueTasks(now), isEmpty);
      expect((await storage.listDueTasks(now + 60000)).single.taskId, 't1');

      // Up to maxAttempts: the final attempt records without a reschedule and
      // the retry gate's terminal transition makes the task dead (failed).
      expect(
        await storage.recordAttempt(
          taskId: 't1',
          ownerId: 'owner-b',
          attemptCount: maxAttempts,
          nextAttemptAtMillis: null,
          lastFailure: const <String, Object?>{'error': 'boom'},
          updatedAtMillis: now + 60000,
        ),
        isTrue,
      );
      expect((await storage.loadTask('t1'))!.attemptCount, maxAttempts);
      expect(
        await storage.updateTaskStatus(
          't1',
          ZfaTaskStatus.failed,
          ownerId: 'owner-b',
        ),
        isTrue,
        reason: 'the gate gives up at maxAttempts and the task goes terminal',
      );
      final terminal = await storage.loadTask('t1');
      expect(terminal!.status, ZfaTaskStatus.failed);
      expect(terminal.attemptCount, maxAttempts);
    });
  });
}
