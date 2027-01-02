// Broad mirrored tests for the sqlite durable storage internals
// (arrrrny/zuraffa#2703): the task_records, sync_outbox and
// wal_and_idempotency part files plus the facade's open/close error paths,
// driven against a real temp SQLite file (WAL, single-owner lock, replay).
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

Future<SqliteDurableStorage> openTemp() async {
  final dir = await Directory.systemTemp.createTemp('sqlite_parts_');
  addTearDown(() => dir.delete(recursive: true));
  final storage = await SqliteDurableStorage.open(File('${dir.path}/d.db'));
  addTearDown(storage.close);
  return storage;
}

ZfaTaskRecord rec(
  String id, {
  required ZfaTaskStatus status,
  required String owner,
  int lease = 60000,
  int attempts = 0,
  int updatedAt = 0,
  int? nextAttemptAtMillis,
}) => ZfaTaskRecord(
  taskId: id,
  taskName: 'job',
  taskVersion: 1,
  status: status,
  initialWireInput: const <String, Object?>{'n': 1},
  ownerId: owner,
  leaseExpiresAtMillis: lease,
  attemptCount: attempts,
  updatedAtMillis: updatedAt,
  nextAttemptAtMillis: nextAttemptAtMillis,
);

void main() {
  group('facade: injected connection + lock + database getter', () {
    test(
      'opens with a matching injected connection and exposes .database',
      () async {
        final dir = await Directory.systemTemp.createTemp('sqlite_inj_');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/d.db');
        final host = sqlite3.open(file.path);
        addTearDown(host.close);
        final storage = await SqliteDurableStorage.open(file, database: host);
        addTearDown(storage.close);
        await storage.upsertTask(
          rec('t1', status: ZfaTaskStatus.waiting, owner: 'o'),
        );
        expect(
          host.select('SELECT COUNT(*) c FROM durable_tasks').first['c'],
          1,
        );
        expect(storage.database, same(host));
      },
    );

    test(
      'refuses an injected connection that backs a different file',
      () async {
        final dir = await Directory.systemTemp.createTemp('sqlite_mm_');
        addTearDown(() => dir.delete(recursive: true));
        final target = File('${dir.path}/target.db');
        final other = File('${dir.path}/other.db');
        final host = sqlite3.open(other.path);
        addTearDown(host.close);
        await expectLater(
          SqliteDurableStorage.open(target, database: host),
          throwsA(
            isA<AppFailure>().having(
              (f) => f.code,
              'code',
              'storage.database_path_mismatch',
            ),
          ),
        );
      },
    );

    test(
      'a second open while the lock is held is refused with lock_held',
      () async {
        final dir = await Directory.systemTemp.createTemp('sqlite_lock_');
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/d.db');
        final first = await SqliteDurableStorage.open(file);
        addTearDown(first.close);
        await expectLater(
          SqliteDurableStorage.open(file),
          throwsA(
            isA<AppFailure>().having(
              (f) => f.code,
              'code',
              'storage.lock_held',
            ),
          ),
        );
      },
    );

    test('close is idempotent', () async {
      final dir = await Directory.systemTemp.createTemp('sqlite_cls_');
      addTearDown(() => dir.delete(recursive: true));
      final storage = await SqliteDurableStorage.open(File('${dir.path}/d.db'));
      await storage.close();
      await storage.close();
    });

    test('fsync() on a host connection held in a transaction is refused with '
        'storage.host_transaction, not a raw sqlite error', () async {
      final dir = await Directory.systemTemp.createTemp('sqlite_txn_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/d.db');
      final host = sqlite3.open(file.path);
      addTearDown(host.close);
      final storage = await SqliteDurableStorage.open(file, database: host);
      addTearDown(storage.close);
      host.execute('BEGIN');
      addTearDown(() {
        host.execute('ROLLBACK');
      });
      await expectLater(
        storage.fsync(),
        throwsA(
          isA<AppFailure>().having(
            (f) => f.code,
            'code',
            'storage.host_transaction',
          ),
        ),
        reason:
            'the fsync autocommit guard must refuse the in-transaction '
            'host connection with a typed failure before issuing the '
            'checkpoint PRAGMA (#2763 #6)',
      );
    });
  });

  group('task records: claim/renew/status/attempt/checkpoint/list/compact', () {
    test('tryAcquire claims, renews, and rejects a stale owner', () async {
      final storage = await openTemp();
      const now = 1000;
      await storage.upsertTask(
        rec('t1', status: ZfaTaskStatus.waiting, owner: 'a', lease: 500),
      );
      expect(
        await storage.tryAcquire(
          rec('t1', status: ZfaTaskStatus.running, owner: 'b', lease: 2000),
          nowMillis: now,
        ),
        isTrue,
      );
      expect(
        await storage.tryAcquire(
          rec('t1', status: ZfaTaskStatus.running, owner: 'b', lease: 3000),
          nowMillis: now,
        ),
        isTrue,
      );
      expect(
        await storage.tryAcquire(
          rec('t1', status: ZfaTaskStatus.running, owner: 'c', lease: 4000),
          nowMillis: now,
        ),
        isFalse,
      );
      expect(
        await storage.renewLease(
          taskId: 't1',
          ownerId: 'b',
          newLeaseExpiresAtMillis: 5000,
        ),
        isTrue,
      );
      expect(
        await storage.renewLease(
          taskId: 't1',
          ownerId: 'zzz',
          newLeaseExpiresAtMillis: 6000,
        ),
        isFalse,
      );
    });

    test('updateTaskStatus transitions and rejects a wrong owner', () async {
      final storage = await openTemp();
      await storage.upsertTask(
        rec('t1', status: ZfaTaskStatus.running, owner: 'b', lease: 9000),
      );
      expect(
        await storage.updateTaskStatus(
          't1',
          ZfaTaskStatus.completed,
          ownerId: 'b',
        ),
        isTrue,
      );
      expect((await storage.loadTask('t1'))!.status, ZfaTaskStatus.completed);
      await storage.upsertTask(
        rec('t2', status: ZfaTaskStatus.running, owner: 'b', lease: 9000),
      );
      expect(
        await storage.updateTaskStatus(
          't2',
          ZfaTaskStatus.completed,
          ownerId: 'nope',
        ),
        isFalse,
      );
    });

    test('recordAttempt records a failure and reschedules', () async {
      final storage = await openTemp();
      const now = 3000;
      await storage.upsertTask(
        rec(
          't1',
          status: ZfaTaskStatus.running,
          owner: 'b',
          lease: 9000,
          attempts: 1,
        ),
      );
      final ok = await storage.recordAttempt(
        taskId: 't1',
        ownerId: 'b',
        attemptCount: 2,
        nextAttemptAtMillis: now + 60000,
        lastFailure: {'type': 'boom'},
        updatedAtMillis: now,
      );
      expect(ok, isTrue);
      final record = await storage.loadTask('t1');
      expect(record!.attemptCount, 2);
      expect(record.lastFailure, {'type': 'boom'});
      expect(
        await storage.recordAttempt(
          taskId: 't1',
          ownerId: 'nope',
          attemptCount: 3,
          nextAttemptAtMillis: now,
          lastFailure: const <String, Object?>{},
          updatedAtMillis: now,
        ),
        isFalse,
      );
    });

    test('saveCheckpoint/loadCheckpoints round-trip per owner', () async {
      final storage = await openTemp();
      await storage.upsertTask(
        rec('t1', status: ZfaTaskStatus.running, owner: 'b', lease: 9000),
      );
      final checkpoint = ZfaTaskCheckpoint(
        taskId: 't1',
        taskName: 'job',
        taskVersion: 1,
        phaseName: 'commit',
        phaseIndex: 1,
        status: ZfaCheckpointStatus.committed,
        wireInput: const <String, Object?>{'n': 1},
        wireOutput: const <String, Object?>{'n': 2},
      );
      expect(await storage.saveCheckpoint(checkpoint, ownerId: 'b'), isTrue);
      expect(
        await storage.saveCheckpoint(checkpoint, ownerId: 'nope'),
        isFalse,
      );
      final loaded = await storage.loadCheckpoints('t1');
      expect(loaded, hasLength(1));
      expect(loaded.single.phaseIndex, 1);
      expect(loaded.single.wireOutput, const <String, Object?>{'n': 2});
    });

    test('listDueTasks/listIncompleteTasks', () async {
      final storage = await openTemp();
      const now = 4000;
      await storage.upsertTask(
        rec(
          'stuck',
          status: ZfaTaskStatus.waiting,
          owner: 'a',
          lease: now - 100,
          nextAttemptAtMillis: now - 100,
        ),
      );
      await storage.upsertTask(
        rec(
          'later',
          status: ZfaTaskStatus.waiting,
          owner: 'a',
          lease: now + 100000,
          nextAttemptAtMillis: now + 100000,
        ),
      );
      await storage.upsertTask(
        rec(
          'running2',
          status: ZfaTaskStatus.running,
          owner: 'a',
          lease: now + 100000,
        ),
      );
      final due = await storage.listDueTasks(now);
      expect(due.map((r) => r.taskId), contains('stuck'));
      expect(due.map((r) => r.taskId), isNot(contains('later')));
      final incomplete = await storage.listIncompleteTasks();
      expect(
        incomplete.map((r) => r.taskId),
        containsAll(<String>{'stuck', 'later', 'running2'}),
      );
    });

    test('compactCompletedBefore retains only N completed', () async {
      final storage = await openTemp();
      for (final id in <String>['t1', 't2', 't3']) {
        await storage.upsertTask(
          rec(id, status: ZfaTaskStatus.running, owner: 'a', lease: 90000),
        );
        await storage.updateTaskStatus(
          id,
          ZfaTaskStatus.completed,
          ownerId: 'a',
        );
      }
      await storage.compactCompletedBefore(1);
      final survivors = <String>[];
      for (final id in <String>['t1', 't2', 't3']) {
        if (await storage.loadTask(id) != null) survivors.add(id);
      }
      expect(survivors, hasLength(1));
    });
  });

  group('sync outbox: enqueue/read/deliver/cursor/compact', () {
    test(
      'enqueue/readPending/readDue/markDelivered/stampAttempt/cursor',
      () async {
        final storage = await openTemp();
        const now = 5000;
        await storage.enqueue(
          ZfaOutboxEntry(
            entryId: 'e1',
            entityType: 'order',
            entityKeyWire: const <String, Object?>{'id': 'o1'},
            requestId: 'r1',
            patchWire: const <String, Object?>{'status': 'paid'},
            createdAtMillis: now,
          ),
        );
        expect(
          await storage.findByKey('order', const <String, Object?>{'id': 'o1'}),
          isNotNull,
        );
        expect(await storage.readPending(), hasLength(1));
        // a future-retry entry is not due yet; the null-retry one is
        await storage.enqueue(
          ZfaOutboxEntry(
            entryId: 'e2',
            entityType: 'order',
            entityKeyWire: const <String, Object?>{'id': 'o2'},
            requestId: 'r2',
            patchWire: const <String, Object?>{},
            createdAtMillis: now,
            nextRetryAtMillis: now + 100000,
          ),
        );
        final idsNow = (await storage.readDue(now))
            .map((e) => e.entryId)
            .toList();
        // exact: the future-retry entry e2 must not appear; a broken retry
        // filter that returns it fails this assertion
        expect(idsNow, <String>['e1']);
        final idsLater = (await storage.readDue(now + 200000))
            .map((e) => e.entryId)
            .toList();
        expect(idsLater, containsAll(<String>['e1', 'e2']));
        expect(await storage.loadCursor(), isNull);
        await storage.saveCursor('cur-1');
        expect(await storage.loadCursor(), 'cur-1');
        await storage.clearCursor();
        expect(await storage.loadCursor(), isNull);
        await storage.stampAttempt(
          <String>['e1'],
          attemptDelta: 1,
          nextRetryAtMillis: now + 5000,
          lastError: 'flaky',
        );
        final pending = (await storage.readPending()).firstWhere(
          (e) => e.entryId == 'e1',
        );
        expect(pending.attemptCount, 1);
        expect(pending.lastError, 'flaky');
        await storage.markDelivered('e1');
        await storage.markDelivered('e2');
        expect(await storage.readPending(), isEmpty);
        await storage.compactDelivered();
      },
    );

    test('upsert replaces an entry and readDue honours limit', () async {
      final storage = await openTemp();
      const now = 6000;
      await storage.upsert(
        ZfaOutboxEntry(
          entryId: 'e1',
          entityType: 'order',
          entityKeyWire: const <String, Object?>{'id': 'o1'},
          requestId: 'r1',
          patchWire: const <String, Object?>{},
          createdAtMillis: now,
        ),
      );
      await storage.upsert(
        ZfaOutboxEntry(
          entryId: 'e2',
          entityType: 'order',
          entityKeyWire: const <String, Object?>{'id': 'o2'},
          requestId: 'r2',
          patchWire: const <String, Object?>{},
          createdAtMillis: now,
        ),
      );
      expect(await storage.readDue(now, limit: 1), hasLength(1));
    });
  });

  group('wal: append/markCommitted/readAll/readUncommitted/maxSequence/compactThrough', () {
    test('wal lifecycle', () async {
      final storage = await openTemp();
      await storage.append(
        ZfaWalRecord(
          sequence: 1,
          intentName: 'OrderPlaced',
          intentDigest: 'd1',
          status: ZfaWalStatus.pending,
        ),
      );
      await storage.append(
        ZfaWalRecord(
          sequence: 2,
          intentName: 'OrderPlaced',
          intentDigest: 'd2',
          status: ZfaWalStatus.pending,
        ),
      );
      expect(await storage.maxSequence(), 2);
      expect(await storage.readUncommitted(), hasLength(2));
      await storage.markCommitted('wal-1-d1');
      final uncommitted = await storage.readUncommitted();
      expect(uncommitted.map((r) => r.sequence), [2]);
      expect(await storage.readAll(), hasLength(2));
      await storage.compactThrough(1);
      final all = await storage.readAll();
      expect(all, hasLength(1));
      expect(all.single.sequence, 2);
    });
  });

  group('idempotency: commit/load/renew/release/compactExpired', () {
    test('commit then load/renew/release/compactExpired', () async {
      final storage = await openTemp();
      const now = 7000;
      ZfaIdempotencyRecord rec(
        String id,
        String owner,
        int lease,
        ZfaIdempotencyStatus status,
      ) => ZfaIdempotencyRecord.fromTrusted(
        requestId: id,
        ownerId: owner,
        leaseExpiresAtMillis: lease,
        status: status,
        replayPolicy: ZfaReplayPolicy.safe,
      );

      expect(
        await storage.tryAcquire(
          rec('req1', 'o1', now + 60000, ZfaIdempotencyStatus.inFlight),
          nowMillis: now,
        ),
        isTrue,
      );
      expect(
        await storage.tryAcquire(
          rec('req2', 'o1', now - 1000, ZfaIdempotencyStatus.inFlight),
          nowMillis: now,
        ),
        isTrue,
      );
      expect(await storage.load('req1'), isNotNull);
      expect(await storage.load('missing'), isNull);
      // renew by the owner extends the lease, and the stored record shows it
      expect(
        await storage.renew(
          requestId: 'req1',
          ownerId: 'o1',
          newLeaseExpiresAtMillis: now + 120000,
        ),
        isTrue,
      );
      final renewed = await storage.load('req1');
      expect(renewed, isNotNull);
      expect(renewed!.leaseExpiresAtMillis, now + 120000);
      // compactExpired sweeps committed records older than the cutoff and
      // keeps every in-flight record — an expired lease does not make one
      // eligible (req2's lease is long past; it is still inFlight)
      await storage.commit(
        rec(
          'old-committed',
          'o1',
          now + 60000,
          ZfaIdempotencyStatus.committed,
        ).copyWith(completedAtMillis: now - 5000),
      );
      final removed = await storage.compactExpired(beforeMillis: now);
      expect(removed, 1);
      expect(await storage.load('old-committed'), isNull);
      expect(await storage.load('req1'), isNotNull); // renewed inFlight, kept
      expect(
        await storage.load('req2'),
        isNotNull,
      ); // expired-lease inFlight, kept
      // release drops the in-flight record
      await storage.release('req1', ownerId: 'o1');
      expect(await storage.load('req1'), isNull);
    });
  });
}
