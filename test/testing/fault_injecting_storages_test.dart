// The shipped test doubles are measured like any other shipped code.
//
// `lib/src/testing/**` is exported from `lib/zuraffa_testing.dart`, so a
// consumer imports it as `package:zuraffa/zuraffa_testing.dart` — it is not
// test-only code that merely happens to live under `lib/`, it is published
// surface with a public name. The fleet's rule is that shipped surface is
// measured (the only exemption anywhere is zorphy's non-executing
// `$`-archetype bodies, zuraffa_core#94), so these doubles belong in the
// denominator and therefore need their own tests. Before this suite the four
// fault-injecting storages sat at roughly one covered line each: a decorator
// could stop forwarding an operation, or stop throwing the fault it was armed
// with, and nothing in the repository would notice.
//
// Each double is exercised the same way — every operation it decorates, in all
// three of its branches (`delegate`, armed `failure`, `tornWrite`), against
// `zuraffa_core`'s in-memory implementation — plus `delay`, `hangUntil`, the
// queue accessors, and the argument guard. The call maps below are asserted to
// cover the doubled enum exactly, so a newly emitted operation cannot slip past
// this suite unexercised.
import 'dart:async';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

ZfaTaskRecord _task({
  String taskId = 'task-1',
  String ownerId = 'owner-1',
  ZfaTaskStatus status = ZfaTaskStatus.running,
}) => ZfaTaskRecord.fromTrusted(
  taskId: taskId,
  taskName: 'demo',
  taskVersion: 1,
  status: status,
  initialWireInput: const <String, Object?>{'seed': 1},
  ownerId: ownerId,
  leaseExpiresAtMillis: 1000,
);

ZfaTaskCheckpoint _checkpoint({String taskId = 'task-1'}) =>
    ZfaTaskCheckpoint.fromTrusted(
      taskId: taskId,
      taskName: 'demo',
      taskVersion: 1,
      phaseName: 'reserve',
      phaseIndex: 0,
      status: ZfaCheckpointStatus.pending,
      wireInput: const <String, Object?>{},
    );

ZfaIdempotencyRecord _idempotency({String requestId = 'req-1'}) =>
    ZfaIdempotencyRecord.fromTrusted(
      requestId: requestId,
      ownerId: 'owner-1',
      leaseExpiresAtMillis: 1000,
      status: ZfaIdempotencyStatus.inFlight,
      replayPolicy: ZfaReplayPolicy.safe,
    );

ZfaWalRecord _wal(int sequence) => ZfaWalRecord(
  sequence: sequence,
  intentName: 'CreateProduct',
  intentDigest: 'digest-$sequence',
  status: ZfaWalStatus.pending,
);

ZfaOutboxEntry _outbox({String entryId = 'entry-1'}) => ZfaOutboxEntry(
  entryId: entryId,
  entityType: 'Product',
  entityKeyWire: const <String, Object?>{'id': 'p1'},
  requestId: 'req-1',
  patchWire: const <String, Object?>{'title': 'x'},
  createdAtMillis: 10,
);

final AppFailure _boom = AppFailure.storage(
  message: 'injected by the fault-injecting double',
  code: 'injected',
);

void main() {
  group('FaultInjectingTaskStorage', () {
    late InMemoryTaskStorage delegate;
    late FaultInjectingTaskStorage storage;

    setUp(() {
      delegate = InMemoryTaskStorage();
      storage = FaultInjectingTaskStorage(delegate);
    });

    final Map<ZfaTaskStorageOp, Future<void> Function()> operations =
        <ZfaTaskStorageOp, Future<void> Function()>{
          ZfaTaskStorageOp.upsertTask: () => storage.upsertTask(_task()),
          ZfaTaskStorageOp.loadTask: () => storage.loadTask('task-1'),
          ZfaTaskStorageOp.tryAcquire: () =>
              storage.tryAcquire(_task(), nowMillis: 0),
          ZfaTaskStorageOp.renewLease: () => storage.renewLease(
            taskId: 'task-1',
            ownerId: 'owner-1',
            newLeaseExpiresAtMillis: 2000,
          ),
          ZfaTaskStorageOp.updateTaskStatus: () => storage.updateTaskStatus(
            'task-1',
            ZfaTaskStatus.completed,
            ownerId: 'owner-1',
          ),
          ZfaTaskStorageOp.listIncompleteTasks: () =>
              storage.listIncompleteTasks(),
          ZfaTaskStorageOp.listDueTasks: () => storage.listDueTasks(0),
          ZfaTaskStorageOp.recordAttempt: () => storage.recordAttempt(
            taskId: 'task-1',
            ownerId: 'owner-1',
            attemptCount: 1,
            nextAttemptAtMillis: null,
            lastFailure: const <String, Object?>{},
            updatedAtMillis: 5,
          ),
          ZfaTaskStorageOp.saveCheckpoint: () =>
              storage.saveCheckpoint(_checkpoint(), ownerId: 'owner-1'),
          ZfaTaskStorageOp.loadCheckpoints: () =>
              storage.loadCheckpoints('task-1'),
          ZfaTaskStorageOp.compactCompletedBefore: () =>
              storage.compactCompletedBefore(1),
        };

    test('the operation map covers every doubled operation', () {
      expect(
        operations.keys.toSet(),
        ZfaTaskStorageOp.values.toSet(),
        reason:
            'a newly emitted operation that is not in this map is exercised '
            'nowhere, which is how these doubles reached one covered line each',
      );
    });

    test('every operation reaches the delegate and is recorded', () async {
      for (final entry in operations.entries) {
        await entry.value();
        expect(
          storage.calls.last,
          entry.key,
          reason: '${entry.key.name} did not reach the delegate unfaulted',
        );
        expect(storage.faultLog, isEmpty);
        // `calls` is appended in `_take` BEFORE the delegate runs, so the log
        // alone would still pass if the double stopped forwarding. Probe the
        // delegate right after each write that must have landed.
        if (entry.key == ZfaTaskStorageOp.upsertTask) {
          expect(
            await delegate.loadTask('task-1'),
            isNotNull,
            reason: 'upsertTask was recorded but never forwarded',
          );
        }
        if (entry.key == ZfaTaskStorageOp.saveCheckpoint) {
          expect(
            await delegate.loadCheckpoints('task-1'),
            isNotEmpty,
            reason: 'saveCheckpoint was recorded but never forwarded',
          );
        }
      }
    });

    test('an armed failure is thrown instead, and logged', () async {
      for (final entry in operations.entries) {
        storage.fail(entry.key, failure: _boom);
        expect(storage.queuedFaults(entry.key), 1);
        await expectLater(
          entry.value(),
          throwsA(
            isA<AppFailure>().having(
              (failure) => failure.message,
              'message',
              _boom.message,
            ),
          ),
          reason: '${entry.key.name} swallowed the failure it was armed with',
        );
        expect(storage.faultLog.last, '${entry.key.name}:fail');
        expect(storage.queuedFaults(entry.key), 0);
      }
    });

    test('a torn write forwards the call and then fails it', () async {
      for (final entry in operations.entries) {
        storage.tornWrite(entry.key);
        await expectLater(
          entry.value(),
          throwsA(
            isA<AppFailure>().having(
              (failure) => failure.message,
              'message',
              contains('torn write on ${entry.key.name}'),
            ),
          ),
          reason: '${entry.key.name} must land the write and still report it',
        );
        expect(storage.faultLog.last, '${entry.key.name}:tornWrite');
        // The throw alone does not prove the write landed: a torn write is
        // forwarded FIRST. Probe the delegate right after it.
        if (entry.key == ZfaTaskStorageOp.upsertTask) {
          expect(
            await delegate.loadTask('task-1'),
            isNotNull,
            reason: 'the torn write was reported but never forwarded',
          );
        }
      }
    });

    test('a delay holds the call and does not fail it', () async {
      storage.delay(
        ZfaTaskStorageOp.loadTask,
        const Duration(milliseconds: 20),
      );
      final watch = Stopwatch()..start();
      await storage.loadTask('task-1');
      watch.stop();
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(15));
      expect(storage.faultLog.last, 'loadTask:delay');
    });

    test('hangUntil parks the call until the signal completes', () async {
      final signal = Completer<void>();
      storage.hangUntil(ZfaTaskStorageOp.listDueTasks, signal.future);
      var reached = false;
      final pending = storage.listDueTasks(0).then((_) => reached = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reached, isFalse, reason: 'the call must wait for the signal');
      signal.complete();
      await pending;
      expect(reached, isTrue);
      expect(storage.faultLog.last, 'listDueTasks:hang');
    });

    test(
      'resetFaults clears queued faults, the call log and the fault log',
      () async {
        storage.fail(ZfaTaskStorageOp.loadTask, failure: _boom);
        storage.fail(
          ZfaTaskStorageOp.recordAttempt,
          failure: _boom,
        ); // still queued
        await expectLater(
          storage.loadTask('task-1'),
          throwsA(isA<AppFailure>()),
        );
        expect(storage.calls, isNotEmpty);
        expect(storage.faultLog, isNotEmpty);
        expect(
          storage.queuedFaults(ZfaTaskStorageOp.recordAttempt),
          1,
          reason: 'the second failure is still queued',
        );

        storage.resetFaults();

        expect(
          storage.calls,
          isEmpty,
          reason: 'resetFaults clears the recorded calls',
        );
        expect(
          storage.faultLog,
          isEmpty,
          reason: 'resetFaults clears the fault log',
        );
        expect(
          storage.queuedFaults(ZfaTaskStorageOp.recordAttempt),
          0,
          reason: 'resetFaults clears the queued faults',
        );
      },
    );

    test('a non-positive count is an argument error, not a silent no-op', () {
      expect(
        () => storage.fail(ZfaTaskStorageOp.loadTask, times: 0, failure: _boom),
        throwsA(isA<ArgumentError>()),
      );
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 0);
    });

    test('a repeated failure is consumed once per call', () async {
      storage.fail(ZfaTaskStorageOp.loadTask, times: 2, failure: _boom);
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 2);
      for (var i = 0; i < 2; i++) {
        await expectLater(
          storage.loadTask('task-1'),
          throwsA(isA<AppFailure>()),
        );
      }
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 0);
      await storage.loadTask('task-1');
      expect(storage.calls.length, 3);
    });

    test('the recorded call list is a read-only snapshot', () async {
      await storage.loadTask('task-1');
      expect(storage.calls, <ZfaTaskStorageOp>[ZfaTaskStorageOp.loadTask]);
      expect(storage.calls.clear, throwsUnsupportedError);
      expect(storage.faultLog.clear, throwsUnsupportedError);
    });

    test(
      'resetFaults clears the queued faults, the call list and the fault log',
      () async {
        storage.fail(ZfaTaskStorageOp.loadTask, failure: _boom);
        await expectLater(
          storage.loadTask('task-1'),
          throwsA(isA<AppFailure>()),
        ); // consumes it; records the call and the log entry
        expect(storage.faultLog, isNotEmpty);
        expect(storage.calls, isNotEmpty);
        storage.resetFaults();
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
        storage.fail(
          ZfaTaskStorageOp.loadTask,
          failure: _boom,
        ); // queued, never consumed
        expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 1);
        storage.resetFaults();
        expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 0);
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
      },
    );
  });

  group('FaultInjectingIdempotencyStorage', () {
    late InMemoryIdempotencyStorage delegate;
    late FaultInjectingIdempotencyStorage storage;

    setUp(() {
      delegate = InMemoryIdempotencyStorage();
      storage = FaultInjectingIdempotencyStorage(delegate);
    });

    final Map<ZfaIdempotencyStorageOp, Future<void> Function()> operations =
        <ZfaIdempotencyStorageOp, Future<void> Function()>{
          ZfaIdempotencyStorageOp.load: () => storage.load('req-1'),
          ZfaIdempotencyStorageOp.tryAcquire: () =>
              storage.tryAcquire(_idempotency(), nowMillis: 0),
          ZfaIdempotencyStorageOp.renew: () => storage.renew(
            requestId: 'req-1',
            ownerId: 'owner-1',
            newLeaseExpiresAtMillis: 2000,
          ),
          ZfaIdempotencyStorageOp.commit: () => storage.commit(_idempotency()),
          ZfaIdempotencyStorageOp.release: () =>
              storage.release('req-1', ownerId: 'owner-1'),
          ZfaIdempotencyStorageOp.compactExpired: () =>
              storage.compactExpired(beforeMillis: 10),
        };

    test('the operation map covers every doubled operation', () {
      expect(operations.keys.toSet(), ZfaIdempotencyStorageOp.values.toSet());
    });

    test('every operation reaches the delegate and is recorded', () async {
      for (final entry in operations.entries) {
        await entry.value();
        expect(storage.calls.last, entry.key);
        // `calls` is appended before the delegate runs: probe the delegate
        // right after the write that must have landed.
        if (entry.key == ZfaIdempotencyStorageOp.tryAcquire) {
          expect(
            await delegate.load('req-1'),
            isNotNull,
            reason: 'tryAcquire was recorded but never forwarded',
          );
        }
      }
      expect(storage.faultLog, isEmpty);
    });

    test('an armed failure is thrown instead, and logged', () async {
      for (final entry in operations.entries) {
        storage.fail(entry.key, failure: _boom);
        await expectLater(
          entry.value(),
          throwsA(isA<AppFailure>()),
          reason: '${entry.key.name} swallowed the failure it was armed with',
        );
        expect(storage.faultLog.last, '${entry.key.name}:fail');
      }
    });

    test('a torn write forwards the call and then fails it', () async {
      for (final entry in operations.entries) {
        storage.tornWrite(entry.key);
        await expectLater(
          entry.value(),
          throwsA(
            isA<AppFailure>().having(
              (failure) => failure.message,
              'message',
              contains('torn write on ${entry.key.name}'),
            ),
          ),
        );
        expect(storage.faultLog.last, '${entry.key.name}:tornWrite');
        if (entry.key == ZfaIdempotencyStorageOp.tryAcquire) {
          expect(
            await delegate.load('req-1'),
            isNotNull,
            reason: 'the torn tryAcquire was reported but never forwarded',
          );
        }
      }
    });

    test('a delay and a hang behave like the task double', () async {
      storage.delay(
        ZfaIdempotencyStorageOp.load,
        const Duration(milliseconds: 15),
      );
      final watch = Stopwatch()..start();
      await storage.load('req-1');
      watch.stop();
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(10));

      final signal = Completer<void>();
      storage.hangUntil(ZfaIdempotencyStorageOp.load, signal.future);
      var reached = false;
      final pending = storage.load('req-1').then((_) => reached = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reached, isFalse);
      signal.complete();
      await pending;
      expect(reached, isTrue);
      expect(storage.faultLog.last, 'load:hang');
    });

    test(
      'resetFaults clears queued faults, the call log and the fault log',
      () async {
        storage.fail(ZfaIdempotencyStorageOp.load, failure: _boom);
        storage.fail(
          ZfaIdempotencyStorageOp.commit,
          failure: _boom,
        ); // still queued
        await expectLater(storage.load('req-1'), throwsA(isA<AppFailure>()));
        expect(storage.calls, isNotEmpty);
        expect(storage.faultLog, isNotEmpty);
        expect(
          storage.queuedFaults(ZfaIdempotencyStorageOp.commit),
          1,
          reason: 'the second failure is still queued',
        );

        storage.resetFaults();

        expect(
          storage.calls,
          isEmpty,
          reason: 'resetFaults clears the recorded calls',
        );
        expect(
          storage.faultLog,
          isEmpty,
          reason: 'resetFaults clears the fault log',
        );
        expect(
          storage.queuedFaults(ZfaIdempotencyStorageOp.commit),
          0,
          reason: 'resetFaults clears the queued faults',
        );
      },
    );

    test('a non-positive count is an argument error', () {
      expect(
        () => storage.fail(
          ZfaIdempotencyStorageOp.load,
          times: 0,
          failure: _boom,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'resetFaults clears the queued faults, the call list and the fault log',
      () async {
        storage.fail(ZfaIdempotencyStorageOp.load, failure: _boom);
        await expectLater(
          storage.load('req-1'),
          throwsA(isA<AppFailure>()),
        ); // consumes it; records the call and the log entry
        expect(storage.faultLog, isNotEmpty);
        expect(storage.calls, isNotEmpty);
        storage.resetFaults();
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
        storage.fail(
          ZfaIdempotencyStorageOp.load,
          failure: _boom,
        ); // queued, never consumed
        expect(storage.queuedFaults(ZfaIdempotencyStorageOp.load), 1);
        storage.resetFaults();
        expect(storage.queuedFaults(ZfaIdempotencyStorageOp.load), 0);
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
      },
    );
  });

  group('FaultInjectingJournalStorage', () {
    late InMemoryJournalStorage delegate;
    late FaultInjectingJournalStorage storage;

    setUp(() {
      delegate = InMemoryJournalStorage();
      storage = FaultInjectingJournalStorage(delegate);
    });

    final Map<ZfaJournalStorageOp, Future<void> Function()> operations =
        <ZfaJournalStorageOp, Future<void> Function()>{
          ZfaJournalStorageOp.append: () => storage.append(_wal(1)),
          ZfaJournalStorageOp.markCommitted: () => storage.markCommitted(
            'wal-1',
            commitMetadata: <String, Object?>{},
          ),
          ZfaJournalStorageOp.readUncommitted: () => storage.readUncommitted(),
          ZfaJournalStorageOp.readAll: () => storage.readAll(),
          ZfaJournalStorageOp.compactThrough: () => storage.compactThrough(1),
          ZfaJournalStorageOp.maxSequence: () => storage.maxSequence(),
        };

    test('the operation map covers every doubled operation', () {
      expect(operations.keys.toSet(), ZfaJournalStorageOp.values.toSet());
    });

    test('every operation reaches the delegate and is recorded', () async {
      for (final entry in operations.entries) {
        await entry.value();
        expect(storage.calls.last, entry.key);
        // `calls` is appended before the delegate runs: probe the delegate
        // right after the write that must have landed.
        if (entry.key == ZfaJournalStorageOp.append) {
          expect(
            await delegate.readAll(),
            isNotEmpty,
            reason: 'append was recorded but never forwarded',
          );
        }
      }
      expect(storage.faultLog, isEmpty);
    });

    test('an armed failure is thrown instead, and logged', () async {
      for (final entry in operations.entries) {
        storage.fail(entry.key, failure: _boom);
        await expectLater(
          entry.value(),
          throwsA(isA<AppFailure>()),
          reason: '${entry.key.name} swallowed the failure it was armed with',
        );
        expect(storage.faultLog.last, '${entry.key.name}:fail');
      }
    });

    test('a torn write forwards the call and then fails it', () async {
      for (final entry in operations.entries) {
        storage.tornWrite(entry.key);
        await expectLater(
          entry.value(),
          throwsA(isA<AppFailure>()),
          reason: '${entry.key.name} must land the write and still report it',
        );
        expect(storage.faultLog.last, '${entry.key.name}:tornWrite');
        if (entry.key == ZfaJournalStorageOp.append) {
          expect(
            await delegate.readAll(),
            isNotEmpty,
            reason: 'the torn append was reported but never forwarded',
          );
        }
      }
    });

    test('a delay and a hang behave like the other doubles', () async {
      storage.delay(
        ZfaJournalStorageOp.readAll,
        const Duration(milliseconds: 15),
      );
      final watch = Stopwatch()..start();
      await storage.readAll();
      watch.stop();
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(10));

      final signal = Completer<void>();
      storage.hangUntil(ZfaJournalStorageOp.readAll, signal.future);
      var reached = false;
      final pending = storage.readAll().then((_) => reached = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reached, isFalse);
      signal.complete();
      await pending;
      expect(storage.faultLog.last, 'readAll:hang');
    });

    test(
      'resetFaults clears queued faults, the call log and the fault log',
      () async {
        storage.fail(ZfaJournalStorageOp.readAll, failure: _boom);
        storage.fail(
          ZfaJournalStorageOp.append,
          failure: _boom,
        ); // still queued
        await expectLater(storage.readAll(), throwsA(isA<AppFailure>()));
        expect(storage.calls, isNotEmpty);
        expect(storage.faultLog, isNotEmpty);
        expect(
          storage.queuedFaults(ZfaJournalStorageOp.append),
          1,
          reason: 'the second failure is still queued',
        );

        storage.resetFaults();

        expect(
          storage.calls,
          isEmpty,
          reason: 'resetFaults clears the recorded calls',
        );
        expect(
          storage.faultLog,
          isEmpty,
          reason: 'resetFaults clears the fault log',
        );
        expect(
          storage.queuedFaults(ZfaJournalStorageOp.append),
          0,
          reason: 'resetFaults clears the queued faults',
        );
      },
    );

    test('a non-positive count is an argument error', () {
      expect(
        () =>
            storage.fail(ZfaJournalStorageOp.append, times: 0, failure: _boom),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'resetFaults clears the queued faults, the call list and the fault log',
      () async {
        storage.fail(ZfaJournalStorageOp.append, failure: _boom);
        await expectLater(
          storage.append(_wal(1)),
          throwsA(isA<AppFailure>()),
        ); // consumes it; records the call and the log entry
        expect(storage.faultLog, isNotEmpty);
        expect(storage.calls, isNotEmpty);
        storage.resetFaults();
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
        storage.fail(
          ZfaJournalStorageOp.append,
          failure: _boom,
        ); // queued, never consumed
        expect(storage.queuedFaults(ZfaJournalStorageOp.append), 1);
        storage.resetFaults();
        expect(storage.queuedFaults(ZfaJournalStorageOp.append), 0);
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
      },
    );
  });

  group('FaultInjectingOutboxStorage', () {
    late InMemoryOutboxStorage delegate;
    late FaultInjectingOutboxStorage storage;

    setUp(() {
      delegate = InMemoryOutboxStorage();
      storage = FaultInjectingOutboxStorage(delegate);
    });

    final Map<ZfaOutboxStorageOp, Future<void> Function()> operations =
        <ZfaOutboxStorageOp, Future<void> Function()>{
          ZfaOutboxStorageOp.enqueue: () => storage.enqueue(_outbox()),
          ZfaOutboxStorageOp.upsert: () => storage.upsert(_outbox()),
          ZfaOutboxStorageOp.findByKey: () =>
              storage.findByKey('Product', const <String, Object?>{'id': 'p1'}),
          ZfaOutboxStorageOp.readPending: () => storage.readPending(),
          ZfaOutboxStorageOp.readDue: () => storage.readDue(10, limit: 5),
          ZfaOutboxStorageOp.markDelivered: () =>
              storage.markDelivered('entry-1'),
          ZfaOutboxStorageOp.stampAttempt: () => storage.stampAttempt(
            <String>['entry-1'],
            attemptDelta: 1,
            nextRetryAtMillis: 20,
            lastError: 'boom',
          ),
          ZfaOutboxStorageOp.compactDelivered: () => storage.compactDelivered(),
          ZfaOutboxStorageOp.loadCursor: () => storage.loadCursor(),
          ZfaOutboxStorageOp.saveCursor: () => storage.saveCursor('cursor-1'),
          ZfaOutboxStorageOp.clearCursor: () => storage.clearCursor(),
        };

    test('the operation map covers every doubled operation', () {
      expect(operations.keys.toSet(), ZfaOutboxStorageOp.values.toSet());
    });

    test('every operation reaches the delegate and is recorded', () async {
      for (final entry in operations.entries) {
        await entry.value();
        expect(storage.calls.last, entry.key);
        // `calls` is appended before the delegate runs: probe the delegate
        // right after the write that must have landed.
        if (entry.key == ZfaOutboxStorageOp.enqueue) {
          expect(
            await delegate.findByKey('Product', const <String, Object?>{
              'id': 'p1',
            }),
            isNotNull,
            reason: 'enqueue was recorded but never forwarded',
          );
        }
        if (entry.key == ZfaOutboxStorageOp.saveCursor) {
          expect(
            await delegate.loadCursor(),
            'cursor-1',
            reason: 'saveCursor was recorded but never forwarded',
          );
        }
        if (entry.key == ZfaOutboxStorageOp.clearCursor) {
          expect(
            await delegate.loadCursor(),
            isNull,
            reason: 'clearCursor was recorded but never forwarded',
          );
        }
      }
      expect(storage.faultLog, isEmpty);
    });

    test('an armed failure is thrown instead, and logged', () async {
      for (final entry in operations.entries) {
        storage.fail(entry.key, failure: _boom);
        await expectLater(
          entry.value(),
          throwsA(isA<AppFailure>()),
          reason: '${entry.key.name} swallowed the failure it was armed with',
        );
        expect(storage.faultLog.last, '${entry.key.name}:fail');
      }
    });

    test('a torn write forwards the call and then fails it', () async {
      for (final entry in operations.entries) {
        storage.tornWrite(entry.key);
        await expectLater(
          entry.value(),
          throwsA(isA<AppFailure>()),
          reason: '${entry.key.name} must land the write and still report it',
        );
        expect(storage.faultLog.last, '${entry.key.name}:tornWrite');
        if (entry.key == ZfaOutboxStorageOp.enqueue) {
          expect(
            await delegate.findByKey('Product', const <String, Object?>{
              'id': 'p1',
            }),
            isNotNull,
            reason: 'the torn enqueue was reported but never forwarded',
          );
        }
        if (entry.key == ZfaOutboxStorageOp.saveCursor) {
          expect(
            await delegate.loadCursor(),
            'cursor-1',
            reason: 'the torn saveCursor was reported but never forwarded',
          );
        }
        if (entry.key == ZfaOutboxStorageOp.clearCursor) {
          expect(
            await delegate.loadCursor(),
            isNull,
            reason: 'the torn clearCursor was reported but never forwarded',
          );
        }
      }
    });

    test('a delay and a hang behave like the other doubles', () async {
      storage.delay(
        ZfaOutboxStorageOp.readPending,
        const Duration(milliseconds: 15),
      );
      final watch = Stopwatch()..start();
      await storage.readPending();
      watch.stop();
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(10));

      final signal = Completer<void>();
      storage.hangUntil(ZfaOutboxStorageOp.readPending, signal.future);
      var reached = false;
      final pending = storage.readPending().then((_) => reached = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reached, isFalse);
      signal.complete();
      await pending;
      expect(storage.faultLog.last, 'readPending:hang');
    });

    test(
      'resetFaults clears queued faults, the call log and the fault log',
      () async {
        storage.fail(ZfaOutboxStorageOp.readPending, failure: _boom);
        storage.fail(
          ZfaOutboxStorageOp.enqueue,
          failure: _boom,
        ); // still queued
        await expectLater(storage.readPending(), throwsA(isA<AppFailure>()));
        expect(storage.calls, isNotEmpty);
        expect(storage.faultLog, isNotEmpty);
        expect(
          storage.queuedFaults(ZfaOutboxStorageOp.enqueue),
          1,
          reason: 'the second failure is still queued',
        );

        storage.resetFaults();

        expect(
          storage.calls,
          isEmpty,
          reason: 'resetFaults clears the recorded calls',
        );
        expect(
          storage.faultLog,
          isEmpty,
          reason: 'resetFaults clears the fault log',
        );
        expect(
          storage.queuedFaults(ZfaOutboxStorageOp.enqueue),
          0,
          reason: 'resetFaults clears the queued faults',
        );
      },
    );

    test('a non-positive count is an argument error', () {
      expect(
        () =>
            storage.fail(ZfaOutboxStorageOp.enqueue, times: 0, failure: _boom),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'resetFaults clears the queued faults, the call list and the fault log',
      () async {
        storage.fail(ZfaOutboxStorageOp.enqueue, failure: _boom);
        await expectLater(
          storage.enqueue(_outbox()),
          throwsA(isA<AppFailure>()),
        ); // consumes it; records the call and the log entry
        expect(storage.faultLog, isNotEmpty);
        expect(storage.calls, isNotEmpty);
        storage.resetFaults();
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
        storage.fail(
          ZfaOutboxStorageOp.enqueue,
          failure: _boom,
        ); // queued, never consumed
        expect(storage.queuedFaults(ZfaOutboxStorageOp.enqueue), 1);
        storage.resetFaults();
        expect(storage.queuedFaults(ZfaOutboxStorageOp.enqueue), 0);
        expect(storage.faultLog, isEmpty);
        expect(storage.calls, isEmpty);
      },
    );
  });
}
