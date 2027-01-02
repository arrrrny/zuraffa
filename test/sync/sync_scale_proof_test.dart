import 'dart:async';
import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/workout/workout.dart';
import 'sync_fixtures.dart';

/// Admission gates shared by the spy storages: every drain holds one while its
/// due page is read, so the test observes exactly how many the pool admitted.
final class _Admission {
  final List<Completer<void>> gates = <Completer<void>>[];
  int active = 0;
  int maxActive = 0;

  Future<void> enter() async {
    active++;
    maxActive = math.max(maxActive, active);
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    active--;
  }
}

/// A [ZfaOutboxStorage] that delegates to the kernel in-memory backend and
/// counts every call, so "no whole-queue rewrite" is measured, not assumed.
final class _SpyOutboxStorage implements ZfaOutboxStorage {
  _SpyOutboxStorage(this._inner, this._admission);

  final InMemoryOutboxStorage _inner;
  final _Admission _admission;

  int enqueues = 0;
  int upserts = 0;
  int keyedReads = 0;
  int pendingReads = 0;
  int dueReads = 0;
  int delivered = 0;
  int stamps = 0;

  @override
  Future<void> enqueue(ZfaOutboxEntry entry) {
    enqueues++;
    return _inner.enqueue(entry);
  }

  @override
  Future<void> upsert(ZfaOutboxEntry entry) {
    upserts++;
    return _inner.upsert(entry);
  }

  @override
  Future<ZfaOutboxEntry?> findByKey(
    String entityType,
    Map<String, Object?> entityKeyWire,
  ) {
    keyedReads++;
    return _inner.findByKey(entityType, entityKeyWire);
  }

  @override
  Future<List<ZfaOutboxEntry>> readPending() {
    pendingReads++;
    return _inner.readPending();
  }

  @override
  Future<List<ZfaOutboxEntry>> readDue(int nowMillis, {int? limit}) async {
    dueReads++;
    await _admission.enter();
    return _inner.readDue(nowMillis, limit: limit);
  }

  @override
  Future<void> markDelivered(String entryId) {
    delivered++;
    return _inner.markDelivered(entryId);
  }

  @override
  Future<void> stampAttempt(
    Iterable<String> entryIds, {
    required int attemptDelta,
    required int nextRetryAtMillis,
    required String lastError,
  }) {
    stamps++;
    return _inner.stampAttempt(
      entryIds,
      attemptDelta: attemptDelta,
      nextRetryAtMillis: nextRetryAtMillis,
      lastError: lastError,
    );
  }

  @override
  Future<void> compactDelivered() => _inner.compactDelivered();

  @override
  Future<String?> loadCursor() => _inner.loadCursor();

  @override
  Future<void> saveCursor(String cursor) => _inner.saveCursor(cursor);

  @override
  Future<void> clearCursor() => _inner.clearCursor();
}

void main() {
  test(
    '10^4 queued patches across 3 outboxes drain with bounded concurrency and '
    'no whole-queue rewrites',
    () async {
      const sizes = <int>[4000, 3000, 3000];
      final admission = _Admission();
      final spies = <_SpyOutboxStorage>[];
      final outboxes = <ZfaSyncOutbox<Workout, String>>[];
      final transports = <InMemorySyncTransport<Workout, String>>[];
      final registrations =
          <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{};
      for (var index = 0; index < sizes.length; index++) {
        final spy = _SpyOutboxStorage(InMemoryOutboxStorage(), admission);
        final outbox = newWorkoutOutbox(storage: spy);
        final transport = InMemorySyncTransport<Workout, String>();
        spies.add(spy);
        outboxes.add(outbox);
        transports.add(transport);
        registrations['Entity$index'] = newWorkoutRegistration(
          outbox: outbox,
          transport: transport,
        );
      }

      for (var index = 0; index < sizes.length; index++) {
        for (var entry = 0; entry < sizes[index]; entry++) {
          await outboxes[index].enqueue(
            'e$entry',
            WorkoutPatch().withId('p$entry'),
            requestId: 'r$entry',
          );
        }
      }

      // Enqueue is keyed: one index read and one single-entry write per patch,
      // never a whole-queue read or rewrite (the kernel C1 contract).
      for (final spy in spies) {
        expect(spy.keyedReads, greaterThan(0));
        expect(spy.pendingReads, 0);
        expect(spy.dueReads, 0);
        expect(spy.stamps, 0);
        expect(spy.upserts, spy.keyedReads);
      }
      expect(spies.fold<int>(0, (total, spy) => total + spy.upserts), 10000);

      final coordinator = ZfaSyncCoordinator(registrations, concurrency: 2);
      final tick = coordinator.tick();
      for (var released = 0; released < sizes.length; released++) {
        while (admission.gates.length <= released) {
          await Future<void>.delayed(Duration.zero);
        }
        admission.gates[released].complete();
        await Future<void>.delayed(Duration.zero);
      }
      final report = await tick;

      expect(admission.maxActive, 2);
      expect(report.delivered, 10000);
      for (var index = 0; index < sizes.length; index++) {
        final spy = spies[index];
        // One due read for the drain, and three pending reads: the empty
        // check, the single retire pass, and the coordinator's before/after
        // key deltas around the tick (the regenerated coordinator coalesces
        // the before/after deltas into one read). No retry was stamped.
        expect(spy.dueReads, 1);
        expect(spy.pendingReads, 3);
        expect(spy.stamps, 0);
        expect(spy.delivered, sizes[index]);
        expect(spy.upserts, sizes[index]);
        expect(await outboxes[index].pendingCount, 0);
        expect(transports[index].pushed.single, hasLength(sizes[index]));
      }
      await coordinator.close();
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
