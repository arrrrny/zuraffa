import 'dart:async';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/listing/listing.dart';
import '../repository/fixtures/domain/entities/workout/workout.dart';
import 'sync_fixtures.dart';

/// A transport whose pulls hold the drain open on a gate, so a test can
/// observe exactly how many drains the pool admitted at once.
final class _GatedTransport<T extends ZorphyEntityBase<K>, K>
    implements ZfaSyncTransport<T, K> {
  final List<Completer<void>> gates = <Completer<void>>[];
  int active = 0;
  int maxActive = 0;

  @override
  Future<Result<ZfaSyncPull<T, K>, AppFailure>> remotePatches({
    String? cursor,
  }) async {
    active++;
    if (active > maxActive) maxActive = active;
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    active--;
    return Ok<ZfaSyncPull<T, K>, AppFailure>(
      ZfaSyncPull<T, K>(patches: <K, ZorphyPatch<T>>{}, cursor: cursor ?? 'v0'),
    );
  }

  @override
  Future<Result<void, AppFailure>> push(
    Map<K, ZorphyPatch<T>> patches, {
    required String idempotencyKey,
  }) async {
    return const Ok<void, AppFailure>(null);
  }
}

Map<String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>
_registrations(
  Map<String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>
  registrations,
) => registrations;

/// A storage whose pending read throws on demand: `pendingKeys` decodes the
/// queue through it, so this is the seam that makes the read fail.
final class _FlakyStorage implements ZfaOutboxStorage {
  _FlakyStorage(this._inner);

  final ZfaOutboxStorage _inner;
  bool failPending = false;

  @override
  Future<List<ZfaOutboxEntry>> readPending() {
    if (failPending) throw StateError('pendingKeys boom');
    return _inner.readPending();
  }

  @override
  Future<void> enqueue(ZfaOutboxEntry entry) => _inner.enqueue(entry);

  @override
  Future<void> upsert(ZfaOutboxEntry entry) => _inner.upsert(entry);

  @override
  Future<ZfaOutboxEntry?> findByKey(
    String entityType,
    Map<String, Object?> entityKeyWire,
  ) => _inner.findByKey(entityType, entityKeyWire);

  @override
  Future<List<ZfaOutboxEntry>> readDue(int nowMillis, {int? limit}) =>
      _inner.readDue(nowMillis, limit: limit);

  @override
  Future<void> markDelivered(String entryId) => _inner.markDelivered(entryId);

  @override
  Future<void> stampAttempt(
    Iterable<String> entryIds, {
    required int attemptDelta,
    required int nextRetryAtMillis,
    required String lastError,
  }) => _inner.stampAttempt(
    entryIds,
    attemptDelta: attemptDelta,
    nextRetryAtMillis: nextRetryAtMillis,
    lastError: lastError,
  );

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
  group('ZfaSyncCoordinator', () {
    test(
      'two entity types with different conflict strategies drain in one tick',
      () async {
        final listingOutbox = newListingOutbox();
        final listingTransport = InMemorySyncTransport<Listing, Object>(
          remote: <Object, ZorphyPatch<Listing>>{
            (sellerId: 's1', sku: 'a'): ListingPatch().withTitle('remote'),
          },
        );
        final workoutOutbox = newWorkoutOutbox();
        final workoutTransport = InMemorySyncTransport<Workout, String>(
          remote: <String, ZorphyPatch<Workout>>{
            'w1': WorkoutPatch().withId('w1-remote'),
          },
        );
        await listingOutbox.enqueue(
          listingKey('s1', 'a'),
          ListingPatch().withTitle('local'),
          requestId: 'r1',
        );
        await workoutOutbox.enqueue(
          'w1',
          WorkoutPatch().withId('w1-local'),
          requestId: 'r2',
        );
        final listingWorker = newListingRegistration(
          outbox: listingOutbox,
          transport: listingTransport,
        );
        final conflicts = <ZfaSyncEntityReport>[];
        final coordinator = ZfaSyncCoordinator(
          _registrations(
            <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
              listingEntity: listingWorker,
              workoutEntity: newWorkoutRegistration(
                outbox: workoutOutbox,
                transport: workoutTransport,
              ),
            },
          ),
          onConflict: conflicts.add,
        );

        final report = await coordinator.tick();

        expect(
          report.entries[listingEntity]!.outcome,
          ZfaSyncOutcome.conflicted,
        );
        expect(report.entries[workoutEntity]!.outcome, ZfaSyncOutcome.flushed);
        expect(report.entries[workoutEntity]!.delivered, 1);
        // failOnConflict keeps the queue; remoteWins merges and retires it.
        expect(await listingOutbox.pendingCount, 1);
        expect(await workoutOutbox.pendingCount, 0);
        expect(listingTransport.pushed, isEmpty);
        expect(
          workoutTransport.pushed.single['w1']!
              .apply(const Workout.fromTrusted(id: 'w1'))
              .id,
          'w1-remote',
        );
        expect(report.ok, isTrue);
        expect(conflicts.single.entityType, listingEntity);
        expect(conflicts.single.failure, isNull);
        await coordinator.close();
      },
    );

    test('a failOnConflict conflict publishes its typed reaction', () async {
      final outbox = newListingOutbox();
      final transport = InMemorySyncTransport<Listing, Object>(
        remote: <Object, ZorphyPatch<Listing>>{
          (sellerId: 's1', sku: 'a'): ListingPatch().withTitle('remote'),
        },
      );
      await outbox.enqueue(
        listingKey('s1', 'a'),
        ListingPatch().withTitle('local'),
        requestId: 'r1',
      );
      final registration = newListingRegistration(
        outbox: outbox,
        transport: transport,
      );
      final reactions = <ZfaSyncConflict<Listing, Object>>[];
      registration.worker.onConflict(reactions.add);
      final coordinator = ZfaSyncCoordinator(
        _registrations(
          <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
            listingEntity: registration,
          },
        ),
      );

      await coordinator.tick();

      final reaction = reactions.single;
      expect(reaction.key, (sellerId: 's1', sku: 'a'));
      expect(
        reaction.local
            .apply(
              const Listing.fromTrusted(
                sellerId: 's1',
                sku: 'a',
                title: 'other',
                price: 1,
              ),
            )
            .title,
        'local',
      );
      expect(
        reaction.remote
            .apply(
              const Listing.fromTrusted(
                sellerId: 's1',
                sku: 'a',
                title: 'other',
                price: 1,
              ),
            )
            .title,
        'remote',
      );
      expect(reaction.conflictingPaths, <String>['/title']);
      await coordinator.close();
    });

    test(
      'a transport failure stamps retry state on the failing outbox only',
      () async {
        final failingStorage = InMemoryOutboxStorage();
        final healthyStorage = InMemoryOutboxStorage();
        final failingOutbox = newWorkoutOutbox(storage: failingStorage);
        final healthyOutbox = newWorkoutOutbox(storage: healthyStorage);
        await failingOutbox.enqueue(
          'w1',
          WorkoutPatch().withId('local'),
          requestId: 'r1',
        );
        await healthyOutbox.enqueue(
          'w2',
          WorkoutPatch().withId('local'),
          requestId: 'r2',
        );
        const policy = ZfaSyncDrainPolicy.interval(
          Duration(seconds: 30),
          retryBackoff: Duration(seconds: 10),
        );
        final coordinator = ZfaSyncCoordinator(
          _registrations(
            <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
              'Failing': newWorkoutRegistration(
                outbox: failingOutbox,
                transport: InMemorySyncTransport<Workout, String>(
                  failWith: AppFailure.network(
                    message: 'down',
                    code: 'test.down',
                  ),
                ),
                policy: policy,
              ),
              'Healthy': newWorkoutRegistration(
                outbox: healthyOutbox,
                transport: InMemorySyncTransport<Workout, String>(),
                policy: policy,
              ),
            },
          ),
        );

        final report = await coordinator.tick();

        expect(report.entries['Failing']!.outcome, ZfaSyncOutcome.deferred);
        expect(report.entries['Failing']!.failure!.message, 'down');
        expect(report.entries['Healthy']!.outcome, ZfaSyncOutcome.flushed);
        expect(report.ok, isFalse);
        final stamped = (await failingStorage.readPending()).single;
        expect(stamped.attemptCount, 1);
        expect(stamped.nextRetryAtMillis, syncNowMillis + 10000);
        expect(stamped.lastError, 'down');
        expect(await healthyStorage.readPending(), isEmpty);
        await coordinator.close();
      },
    );

    test(
      'a non-retryable failure is surfaced without stamping a backoff',
      () async {
        final storage = InMemoryOutboxStorage();
        final outbox = newWorkoutOutbox(storage: storage);
        await outbox.enqueue(
          'w1',
          WorkoutPatch().withId('local'),
          requestId: 'r1',
        );
        final coordinator = ZfaSyncCoordinator(
          _registrations(
            <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
              workoutEntity: newWorkoutRegistration(
                outbox: outbox,
                transport: InMemorySyncTransport<Workout, String>(
                  failWith: AppFailure.boundaryViolation(
                    message: 'bad',
                    violations: const <FieldViolation>[],
                    code: 'test.bad',
                  ),
                ),
                policy: const ZfaSyncDrainPolicy.interval(
                  Duration(seconds: 30),
                  retryBackoff: Duration(seconds: 10),
                ),
              ),
            },
          ),
        );

        final report = await coordinator.tick();

        final surfaced = report.entries[workoutEntity]!;
        expect(surfaced.outcome, ZfaSyncOutcome.deferred);
        expect(surfaced.failure!.code, 'test.bad');
        final entry = (await storage.readPending()).single;
        expect(entry.attemptCount, 0);
        expect(entry.nextRetryAtMillis, isNull);
        await coordinator.close();
      },
    );

    test('an outbox with nothing due is reported empty and pushes nothing', () async {
      final storage = InMemoryOutboxStorage();
      final outbox = newWorkoutOutbox(storage: storage);
      await outbox.enqueue(
        'w1',
        WorkoutPatch().withId('local'),
        requestId: 'r1',
      );
      await storage.stampAttempt(
        <String>[(await storage.readPending()).single.entryId],
        attemptDelta: 1,
        nextRetryAtMillis: syncNowMillis + 1000,
        lastError: 'earlier failure',
      );
      final transport = InMemorySyncTransport<Workout, String>();
      final coordinator = ZfaSyncCoordinator(
        _registrations(
          <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
            workoutEntity: newWorkoutRegistration(
              outbox: outbox,
              transport: transport,
            ),
          },
        ),
      );

      final report = await coordinator.tick();

      expect(report.entries[workoutEntity]!.outcome, ZfaSyncOutcome.empty);
      expect(report.entries[workoutEntity]!.delivered, 0);
      // The kernel reads the remote before it pages the due queue, so the pull
      // happens exactly once; nothing resolved is pushed.
      expect(transport.pullCount, 1);
      expect(transport.pushed, isEmpty);
      await coordinator.close();
    });

    test('a tick never admits more drains than the pool width', () async {
      final transports = <_GatedTransport<Workout, String>>[];
      final registrations =
          <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{};
      for (var index = 0; index < 3; index++) {
        final outbox = newWorkoutOutbox();
        await outbox.enqueue(
          'w$index',
          WorkoutPatch().withId('local'),
          requestId: 'r$index',
        );
        final transport = _GatedTransport<Workout, String>();
        transports.add(transport);
        registrations['Entity$index'] = newWorkoutRegistration(
          outbox: outbox,
          transport: transport,
        );
      }
      final coordinator = ZfaSyncCoordinator(
        _registrations(registrations),
        concurrency: 2,
      );
      final gates = <Completer<void>>[];
      var maxInFlight = 0;
      // The transports record admission; the coordinator's pool is what bounds
      // it. Collect every gate as it appears and release one at a time,
      // sampling the in-flight drains from the transports themselves.
      final tick = coordinator.tick();
      for (var released = 0; released < 3; released++) {
        while (gates.length <= released) {
          await Future<void>.delayed(Duration.zero);
          for (final transport in transports) {
            for (final gate in transport.gates) {
              if (!gates.contains(gate)) gates.add(gate);
            }
          }
          final inFlight = transports
              .where((transport) => transport.active > 0)
              .length;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
        }
        gates[released].complete();
        await Future<void>.delayed(Duration.zero);
      }
      final report = await tick;

      expect(maxInFlight, 2);
      expect(report.entries.length, 3);
      await coordinator.close();
    });

    test('a tick on a closed coordinator defers every outbox', () async {
      final coordinator = ZfaSyncCoordinator(
        _registrations(
          <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
            workoutEntity: newWorkoutRegistration(
              outbox: newWorkoutOutbox(),
              transport: InMemorySyncTransport<Workout, String>(),
            ),
          },
        ),
      );
      await coordinator.close();

      final report = await coordinator.tick();

      expect(report.entries[workoutEntity]!.outcome, ZfaSyncOutcome.deferred);
      expect(report.entries[workoutEntity]!.failure!.code, 'pool.closed');
    });

    test('a concurrency below one is refused at construction', () {
      expect(
        () => ZfaSyncCoordinator(
          _registrations(
            <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{},
          ),
          concurrency: 0,
        ),
        throwsArgumentError,
      );
    });

    // Issue #2518: the caller's map is a boundary, and one misbehaving entry
    // must never take its siblings down with it.
    test(
      'mutating the caller\'s map after construction cannot affect a tick',
      () async {
        final registrations =
            <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
              workoutEntity: newWorkoutRegistration(
                outbox: newWorkoutOutbox(),
                transport: InMemorySyncTransport<Workout, String>(),
              ),
            };
        final coordinator = ZfaSyncCoordinator(registrations);
        registrations
          ..clear()
          ..['Sneaked'] = newWorkoutRegistration(
            outbox: newWorkoutOutbox(),
            transport: InMemorySyncTransport<Workout, String>(),
          );

        final report = await coordinator.tick();

        expect(report.entries.keys, <String>[workoutEntity]);
        await coordinator.close();
      },
    );

    test(
      'a throwing pendingKeys defers its own entity and leaves the sibling',
      () async {
        final storage = _FlakyStorage(InMemoryOutboxStorage());
        final broken = newWorkoutOutbox(storage: storage);
        final healthy = newWorkoutOutbox();
        await healthy.enqueue(
          'w1',
          WorkoutPatch().withId('local'),
          requestId: 'r1',
        );
        final coordinator = ZfaSyncCoordinator(
          _registrations(
            <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
              'Broken': newWorkoutRegistration(
                outbox: broken,
                transport: InMemorySyncTransport<Workout, String>(),
              ),
              'Healthy': newWorkoutRegistration(
                outbox: healthy,
                transport: InMemorySyncTransport<Workout, String>(),
              ),
            },
          ),
        );
        storage.failPending = true;

        final report = await coordinator.tick();

        expect(report.entries['Broken']!.outcome, ZfaSyncOutcome.deferred);
        expect(report.entries['Broken']!.failure, isNotNull);
        expect(report.entries['Healthy']!.outcome, ZfaSyncOutcome.flushed);
        await coordinator.close();
      },
    );

    test('a throwing onConflict listener never aborts the tick', () async {
      final listingOutbox = newListingOutbox();
      await listingOutbox.enqueue(
        listingKey('s1', 'a'),
        ListingPatch().withTitle('local'),
        requestId: 'r1',
      );
      final listingTransport = InMemorySyncTransport<Listing, Object>(
        remote: <Object, ZorphyPatch<Listing>>{
          (sellerId: 's1', sku: 'a'): ListingPatch().withTitle('remote'),
        },
      );
      final workoutOutbox = newWorkoutOutbox();
      await workoutOutbox.enqueue(
        'w1',
        WorkoutPatch().withId('local'),
        requestId: 'r2',
      );
      final coordinator = ZfaSyncCoordinator(
        _registrations(
          <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
            listingEntity: newListingRegistration(
              outbox: listingOutbox,
              transport: listingTransport,
            ),
            workoutEntity: newWorkoutRegistration(
              outbox: workoutOutbox,
              transport: InMemorySyncTransport<Workout, String>(),
            ),
          },
        ),
        onConflict: (_) => throw StateError('listener boom'),
      );
      final errors = <Object>[];
      late ZfaSyncReport report;
      await runZonedGuarded(() async {
        report = await coordinator.tick();
      }, (error, stackTrace) => errors.add(error));

      expect(
        report.entries.keys,
        unorderedEquals(<String>[listingEntity, workoutEntity]),
      );
      expect(report.entries[listingEntity]!.outcome, ZfaSyncOutcome.conflicted);
      expect(report.entries[workoutEntity]!.outcome, ZfaSyncOutcome.flushed);
      expect(errors.single, isA<StateError>());
      await coordinator.close();
    });
  });
}
