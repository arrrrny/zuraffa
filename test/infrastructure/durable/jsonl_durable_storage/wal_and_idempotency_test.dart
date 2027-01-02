// Mirrored unit tests for
// `lib/src/infrastructure/durable/jsonl_durable_storage/wal_and_idempotency.dart`
// (arrrrny/zuraffa#2790 / #2766, TDD: the status-preserving commit()).
//
// Drives the real `JsonlDurableStorage` over a real temp JSONL file: the
// idempotency commit() path must PRESERVE the record's status instead of
// rewriting it to committed — the #2766 fix, in the JSONL backend.

import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

Future<JsonlDurableStorage> openTempStorage(File file) async {
  final storage = await JsonlDurableStorage.open(file);
  addTearDown(storage.close);
  return storage;
}

void main() {
  group('JsonlDurableStorage WAL and idempotency', () {
    test('commit() preserves a non-committed input status instead of forcing committed (#2766)', () async {
      final dir = await Directory.systemTemp.createTemp(
        'wal_idem_jsonl_status_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final storage = await openTempStorage(File('${dir.path}/durable.jsonl'));
      const now = 5000;

      // Commit a record whose status is inFlight (not committed). The fixed
      // commit() upserts the record as-is; the pre-#2766 commit() rewrote it
      // with status:committed. Discriminating regression: fails on the old
      // facade, passes on the fixed one.
      await storage.commit(
        ZfaIdempotencyRecord.fromTrusted(
          requestId: 'r-status',
          ownerId: 'owner-a',
          leaseExpiresAtMillis: now + 30000,
          status: ZfaIdempotencyStatus.inFlight,
          replayPolicy: ZfaReplayPolicy.safe,
        ),
      );

      final loaded = await storage.load('r-status');
      expect(loaded, isNotNull);
      expect(
        loaded!.status,
        ZfaIdempotencyStatus.inFlight,
        reason: 'commit() must preserve the input status (#2766), not force committed',
      );
    });

    test(
      'commit() leaves an explicitly committed record committed (control)',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'wal_idem_jsonl_ctrl_',
        );
        addTearDown(() => dir.delete(recursive: true));
        final storage = await openTempStorage(
          File('${dir.path}/durable.jsonl'),
        );
        const now = 5000;

        await storage.commit(
          ZfaIdempotencyRecord.fromTrusted(
            requestId: 'r-committed',
            ownerId: 'owner-a',
            leaseExpiresAtMillis: now + 30000,
            status: ZfaIdempotencyStatus.committed,
            replayPolicy: ZfaReplayPolicy.safe,
            wireOutput: <String, Object?>{'result': 'value'},
            completedAtMillis: now,
          ),
        );

        final loaded = await storage.load('r-committed');
        expect(loaded, isNotNull);
        expect(loaded!.status, ZfaIdempotencyStatus.committed);
        expect(loaded.wireOutput, <String, Object?>{'result': 'value'});
      },
    );
  });
}
