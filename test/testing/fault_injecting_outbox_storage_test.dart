// Direct mirrored unit tests for FaultInjectingOutboxStorage (issue #2658,
// TDD4 pairing). The broader all-operations coverage lives in
// test/testing/fault_injecting_storages_test.dart; these tests pin the
// partial-batch atomicity and the verbatim throw of the named operations.
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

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
  group('FaultInjectingOutboxStorage (#2658)', () {
    late InMemoryOutboxStorage delegate;
    late FaultInjectingOutboxStorage storage;

    setUp(() {
      delegate = InMemoryOutboxStorage();
      storage = FaultInjectingOutboxStorage(delegate);
    });

    test(
      'simulates partial batch failure without corrupting delegate state',
      () async {
        await delegate.enqueue(_outbox(entryId: 'entry-1'));
        await delegate.enqueue(_outbox(entryId: 'entry-2'));

        final before = await delegate.readPending();
        // Snapshot each entry's full stamped wire value, keyed by entryId,
        // so a partial stamp (attemptCount unchanged but nextRetryAtMillis
        // or lastError moved) cannot pass the unchanged-state check.
        final stampsBefore = <String, (int, int?, String?)>{
          for (final e in before)
            e.entryId: (e.attemptCount, e.nextRetryAtMillis, e.lastError),
        };

        // Arm a failure on the batch op: a batch stamp is atomic, so a failed
        // batch must leave the delegate completely un-modified.
        storage.fail(ZfaOutboxStorageOp.stampAttempt, failure: _boom);
        await expectLater(
          storage.stampAttempt(
            <String>['entry-1', 'entry-2'],
            attemptDelta: 1,
            nextRetryAtMillis: 999,
            lastError: 'boom',
          ),
          throwsA(same(_boom)),
        );

        final after = await delegate.readPending();
        expect(after, hasLength(2), reason: 'the failed batch dropped entries');
        expect(
          after.map((e) => e.entryId).toSet(),
          stampsBefore.keys.toSet(),
          reason: 'the failed batch changed the entry set',
        );
        for (final entry in after) {
          final stamped = stampsBefore[entry.entryId]!;
          expect(
            entry.attemptCount,
            stamped.$1,
            reason:
                '${entry.entryId} attemptCount was partially stamped by the '
                'failed batch',
          );
          expect(
            entry.nextRetryAtMillis,
            stamped.$2,
            reason:
                '${entry.entryId} nextRetryAtMillis was partially stamped by '
                'the failed batch',
          );
          expect(
            entry.lastError,
            stamped.$3,
            reason:
                '${entry.entryId} lastError was partially stamped by the '
                'failed batch',
          );
        }
      },
    );

    test('throws configured exception type verbatim', () async {
      storage.fail(ZfaOutboxStorageOp.enqueue, failure: _boom);
      // verbatim: the exact configured instance, not a re-wrapped copy.
      await expectLater(storage.enqueue(_outbox()), throwsA(same(_boom)));
      // The fault was consumed, so the next call passes through to the
      // delegate and lands there.
      await storage.enqueue(_outbox(entryId: 'entry-2'));
      final pending = await delegate.readPending();
      expect(pending, hasLength(1));
      expect(pending.single.entryId, 'entry-2');
    });
  });
}
