// Direct mirrored unit tests for FaultInjectingTaskStorage (issue #2658,
// TDD4 pairing). The broader all-operations coverage lives in
// test/testing/fault_injecting_storages_test.dart; these tests pin the exact
// call-count trigger and the reset contract of the named operations.
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

ZfaTaskRecord _task({String taskId = 'task-1'}) => ZfaTaskRecord.fromTrusted(
  taskId: taskId,
  taskName: 'demo',
  taskVersion: 1,
  status: ZfaTaskStatus.running,
  initialWireInput: const <String, Object?>{'seed': 1},
  ownerId: 'owner-1',
  leaseExpiresAtMillis: 1000,
);

final AppFailure _boom = AppFailure.storage(
  message: 'injected by the fault-injecting double',
  code: 'injected',
);

void main() {
  group('FaultInjectingTaskStorage (#2658)', () {
    late InMemoryTaskStorage delegate;
    late FaultInjectingTaskStorage storage;

    setUp(() {
      delegate = InMemoryTaskStorage();
      storage = FaultInjectingTaskStorage(delegate);
    });

    test('injects configured fault on exact Nth call and passes through cleanly on subsequent calls', () async {
      // Seed the delegate directly (not through the double) so the call
      // count below starts clean and a pass-through returns the real record.
      await delegate.upsertTask(_task());

      // Arm exactly two failures on loadTask: they fire on the next two
      // calls and nothing else.
      storage.fail(ZfaTaskStorageOp.loadTask, times: 2, failure: _boom);
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 2);

      // The 1st call fires the first armed failure.
      await expectLater(storage.loadTask('task-1'), throwsA(same(_boom)));
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 1);
      // The 2nd call fires the second armed failure.
      await expectLater(storage.loadTask('task-1'), throwsA(same(_boom)));
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 0);
      // The 3rd call passes through cleanly to the delegate with its value.
      final record = await storage.loadTask('task-1');
      expect(record, isNotNull);
      expect(record!.taskId, 'task-1');
      // The exact call sequence: three loadTask calls, nothing else.
      expect(storage.calls, <ZfaTaskStorageOp>[
        ZfaTaskStorageOp.loadTask,
        ZfaTaskStorageOp.loadTask,
        ZfaTaskStorageOp.loadTask,
      ]);
      expect(storage.faultLog, <String>['loadTask:fail', 'loadTask:fail']);
    });

    test('resetFaults clears pending triggers and counters', () async {
      await storage.upsertTask(_task()); // seed, unfaulted

      storage.fail(ZfaTaskStorageOp.loadTask, times: 3, failure: _boom);
      storage.fail(ZfaTaskStorageOp.upsertTask, failure: _boom);
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 3);
      expect(storage.queuedFaults(ZfaTaskStorageOp.upsertTask), 1);
      expect(storage.calls, <ZfaTaskStorageOp>[ZfaTaskStorageOp.upsertTask]);

      // Fire ONE queued failure before resetting so [faultLog] is populated:
      // a reset that failed to clear the log would otherwise be invisible,
      // because the log is still empty when the reset is asserted.
      await expectLater(storage.loadTask('task-1'), throwsA(same(_boom)));
      expect(storage.faultLog, <String>['loadTask:fail']);
      // One of the three armed loadTask faults fired and was consumed; the
      // other two (and the upsertTask fault) stay queued.
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 2);
      expect(storage.queuedFaults(ZfaTaskStorageOp.upsertTask), 1);

      storage.resetFaults();

      // The queue cleared: the armed faults are gone, so a later load cannot
      // fire a stale one.
      expect(storage.queuedFaults(ZfaTaskStorageOp.loadTask), 0);
      expect(storage.queuedFaults(ZfaTaskStorageOp.upsertTask), 0);
      // Both histories cleared: the counters were reset, so only the fresh
      // call shows and nothing stale fires or is logged after the reset.
      final record = await storage.loadTask('task-1');
      expect(record, isNotNull);
      expect(storage.calls, <ZfaTaskStorageOp>[ZfaTaskStorageOp.loadTask]);
      expect(storage.faultLog, isEmpty);
    });
  });
}
