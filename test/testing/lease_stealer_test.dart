// Tests for lib/src/testing/lease_stealer.dart — the LeaseStealer's expire and
// reown paths (the existing durable_lease_and_refresh_test only exercises
// acquire, leaving expire/reown unexercised). Real JsonlDurableStorage + a
// virtual clock; a seeded leased task record, not a fake of the stealer.
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

Future<void> main() async {
  final temp = await Directory.systemTemp.createTemp('lease_stealer_test_');
  late JsonlDurableStorage storage;
  final clock = ZfaVirtualClock(0);
  late LeaseStealer stealer;

  setUpAll(() async {
    storage = await JsonlDurableStorage.open(File('${temp.path}/w.jsonl'));
    stealer = LeaseStealer(storage, clock);
  });

  tearDownAll(() async {
    await storage.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ZfaTaskRecord leasedRecord(String owner, int leaseMillis) => ZfaTaskRecord(
    taskId: 't1',
    taskName: 'lease_task',
    taskVersion: 1,
    status: ZfaTaskStatus.running,
    initialWireInput: <String, Object?>{'n': 1},
    ownerId: owner,
    leaseExpiresAtMillis: clock.nowMillis + leaseMillis,
  );

  group('LeaseStealer.expire', () {
    test('lapses an active lease and reports true', () async {
      await storage.upsertTask(leasedRecord('owner-a', 60000));
      expect(await stealer.expire('t1'), isTrue);
      final record = await storage.loadTask('t1');
      expect(record, isNotNull);
      expect(record!.leaseExpiresAtMillis, clock.nowMillis);
    });

    test('returns false for an unknown task', () async {
      expect(await stealer.expire('missing'), isFalse);
    });
  });

  group('LeaseStealer.reown', () {
    test('transfers ownership and reports true', () async {
      await storage.upsertTask(leasedRecord('owner-a', 60000));
      expect(await stealer.reown('t1', newOwnerId: 'owner-b'), isTrue);
      final record = await storage.loadTask('t1');
      expect(record, isNotNull);
      expect(record!.ownerId, 'owner-b');
      expect(record.status, ZfaTaskStatus.running);
      expect(record.leaseExpiresAtMillis, greaterThan(clock.nowMillis));
    });

    test('returns false for an unknown task', () async {
      expect(await stealer.reown('missing', newOwnerId: 'owner-b'), isFalse);
    });

    test('a custom lease duration is honoured on the new lease', () async {
      await storage.upsertTask(leasedRecord('owner-a', 60000));
      expect(
        await stealer.reown(
          't1',
          newOwnerId: 'owner-b',
          leaseDuration: const Duration(seconds: 30),
        ),
        isTrue,
      );
      final record = await storage.loadTask('t1');
      expect(
        record!.leaseExpiresAtMillis,
        clock.nowMillis + const Duration(seconds: 30).inMilliseconds,
      );
    });
  });
}
