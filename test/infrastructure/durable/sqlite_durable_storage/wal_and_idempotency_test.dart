// Mirrored unit tests for
// `lib/src/infrastructure/durable/sqlite_durable_storage/wal_and_idempotency.dart`
// (arrrrny/zuraffa#2655, TDD1 pillar: pairing).
//
// The tests drive the real `SqliteDurableStorage` over a real temp SQLite file:
// the idempotency commit/replay path and the WAL journal's checkpoint/replay
// recovery run on the genuine engine.

import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

Future<SqliteDurableStorage> openTempStorage(File file) async {
  final storage = await SqliteDurableStorage.open(file);
  addTearDown(storage.close);
  return storage;
}

/// Runs one idempotent operation under [requestId]: the caller acquires the
/// idempotency key, runs the handler once, and commits the result. When the key
/// is already owned/committed it replays the cached result WITHOUT running the
/// handler — the handler's executions list records whether it ran.
Future<String> runIdempotent(
  SqliteDurableStorage storage,
  String requestId,
  String ownerId,
  int now,
  List<String> executions,
) async {
  final acquired = await storage.tryAcquire(
    ZfaIdempotencyRecord.fromTrusted(
      requestId: requestId,
      ownerId: ownerId,
      leaseExpiresAtMillis: now + 30000,
      status: ZfaIdempotencyStatus.inFlight,
      replayPolicy: ZfaReplayPolicy.safe,
    ),
    nowMillis: now,
  );
  if (!acquired) {
    // Replayed: the cached result, and the handler must NOT have run.
    final cached = await storage.load(requestId);
    return (cached!.wireOutput!['result'])! as String;
  }
  executions.add(requestId);
  final result = <String, Object?>{'result': 'value-$requestId'};
  await storage.commit(
    ZfaIdempotencyRecord.fromTrusted(
      requestId: requestId,
      ownerId: ownerId,
      leaseExpiresAtMillis: now + 30000,
      status: ZfaIdempotencyStatus.committed,
      replayPolicy: ZfaReplayPolicy.safe,
      wireOutput: result,
      completedAtMillis: now,
    ),
  );
  return 'value-$requestId';
}

void main() {
  group('SqliteDurableStorage WAL and idempotency', () {
    test('duplicate idempotencyKey returns cached result without re-executing handler', () async {
      final dir = await Directory.systemTemp.createTemp('wal_idem_idem_');
      addTearDown(() => dir.delete(recursive: true));
      final storage = await openTempStorage(File('${dir.path}/durable.db'));
      const now = 5000;
      final executions = <String>[];

      // First execution of the key: the handler runs once and commits.
      expect(
        await runIdempotent(storage, 'r1', 'owner-a', now, executions),
        'value-r1',
      );
      expect(executions, <String>['r1']);

      // Duplicate key from a DIFFERENT owner after commit AND after the first
      // lease expired (the lease ended at now+30000): the claim is rejected
      // by the committed-status condition alone — not by live-lease exclusion
      // — the cached result is returned, and the handler does not re-execute.
      expect(
        await runIdempotent(storage, 'r1', 'owner-b', now + 30001, executions),
        'value-r1',
      );
      expect(executions, <String>[
        'r1',
      ], reason: 'the handler must not re-execute for a committed key');

      // The cached record is committed and carries the wire output.
      final cached = await storage.load('r1');
      expect(cached!.status, ZfaIdempotencyStatus.committed);
      expect(cached.wireOutput, <String, Object?>{'result': 'value-r1'});

      // A fresh key executes and commits (the control — the guard is per key).
      expect(
        await runIdempotent(storage, 'r2', 'owner-a', now, executions),
        'value-r2',
      );
      expect(executions, <String>['r1', 'r2']);
    });

    test('WAL checkpoint recovery replays committed entries and discards truncated tail frame', () async {
      final dir = await Directory.systemTemp.createTemp('wal_idem_wal_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/durable.db');

      final storage = await openTempStorage(file);
      for (var sequence = 1; sequence <= 5; sequence++) {
        await storage.append(
          ZfaWalRecord(
            sequence: sequence,
            intentName: 'intent-$sequence',
            intentDigest: 'digest-$sequence',
            status: sequence <= 4
                ? ZfaWalStatus.committed
                : ZfaWalStatus.pending,
          ),
        );
      }
      // Checkpoint through seq 2: the journal discards the rows up to the
      // checkpoint (their effect is durable in the checkpoints table).
      await storage.compactThrough(2);
      await storage.close(); // crash simulation: drop the handle, keep the file

      // Recovery: reopen replays the journal — committed entries 3..4 replay
      // with their committed status in sequence order, pending 5 stays pending.
      final reopened = await SqliteDurableStorage.open(file);
      addTearDown(reopened.close);
      final all = await reopened.readAll();
      expect(all.map((r) => r.sequence).toList(), <int>[3, 4, 5]);
      expect(
        all
            .where((r) => r.status == ZfaWalStatus.committed)
            .map((r) => r.sequence)
            .toList(),
        <int>[3, 4],
      );
      expect((await reopened.readUncommitted()).single.sequence, 5);
      expect(await reopened.maxSequence(), 5);
      await reopened.close(); // release the lock before seeding and reopening

      // A truncated tail frame: the sqlite journal is table-backed (no
      // append-only frames), so a torn row is seeded directly — a wire cut
      // mid-JSON. Recovery must refuse it with a typed failure rather than
      // replay a corrupt record: the truncation never becomes a valid entry.
      final db = sqlite3.open(file.path);
      db.execute(
        "INSERT INTO durable_journal (id, wire) VALUES "
        "('torn', '{\"sequence\": 6, \"intentName\": ')",
      );
      db.close();

      await expectLater(
        SqliteDurableStorage.open(file),
        throwsA(
          isA<AppFailure>().having(
            (f) => f.code,
            'code',
            'storage.corrupt_record',
          ),
        ),
      );
    });

    test('commit() preserves a non-committed input status instead of forcing committed (#2766)', () async {
      final dir = await Directory.systemTemp.createTemp('wal_idem_status_');
      addTearDown(() => dir.delete(recursive: true));
      final storage = await openTempStorage(File('${dir.path}/durable.db'));
      const now = 5000;

      // Commit a record whose status is inFlight (not committed). The fixed
      // commit() upserts the record as-is; the pre-#2766 commit() rewrote it
      // with status:committed. This is the discriminating regression: it fails
      // on the old facade and passes on the fixed one.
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
  });
}
