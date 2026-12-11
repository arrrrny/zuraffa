import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

import 'support/durable_worlds.dart';

/// The lease-steal and refresh-cycle proofs (arrrrny/zuraffa#2373) against the
/// committed durable runtime, over both persistent worlds.
void main() {
  group('lease steal mid-phase', () {
    for (final world in DurableWorld.values) {
      test('${world.name}: a steal mid-phase fences the stale owner', () async {
        final temp = await Directory.systemTemp.createTemp('lease_steal_');
        addTearDown(() {
          if (temp.existsSync()) temp.deleteSync(recursive: true);
        });

        final storage = await openDurableWorld(
          world,
          File('${temp.path}/world.db'),
        );
        addTearDown(() => closeDurableWorld(world, storage));
        final outbox = storage as ZfaOutboxStorage;
        final clock = ZfaVirtualClock(0);
        final executed = <String>[];

        // Owner A starts the task and commits its first phase, then dies
        // before the second phase commits.
        final task = _task(outbox, executed);
        await expectLater(
          ZfaTaskRunner(
            storage: KillBeforeStorage(storage, phase: 'commit'),
            registry: _registry(outbox, executed),
            ownerId: 'owner-a',
          ).runOrResume(task, ZfaContext.root(clock: clock)),
          throwsA(isA<StateError>()),
        );
        expect(executed, <String>['reserve']);

        // Owner B steals the lease mid-task; the superseded owner's next
        // checkpoint write is owner-fenced and rejected.
        final stealer = LeaseStealer(storage, clock);
        expect(await stealer.acquire(task.taskId, 'owner-b'), isTrue);

        final reserved = (await storage.loadCheckpoints(task.taskId)).single;
        final stale = await storage.saveCheckpoint(
          reserved.copyWith(
            phaseName: 'commit',
            phaseIndex: 1,
            status: ZfaCheckpointStatus.pending,
          ),
          ownerId: 'owner-a',
        );
        expect(stale, isFalse, reason: 'the stale owner cannot write');

        final fresh = await storage.saveCheckpoint(
          reserved.copyWith(
            phaseName: 'commit',
            phaseIndex: 1,
            status: ZfaCheckpointStatus.pending,
          ),
          ownerId: 'owner-b',
        );
        expect(fresh, isTrue, reason: 'the new owner completes');
      });
    }
  });

  group('refresh cycle', () {
    test(
      'a kill mid-publish resumes without duplicate fetches or publishes',
      () async {
        final listings = <String>[for (var i = 0; i < 12; i++) 'acme/sku-$i'];
        final idempotency = InMemoryIdempotencyStorage();
        final clock = ZfaVirtualClock(0);
        final published = <String, int>{};
        var killed = false;

        Future<void> publish(String listing) async {
          final requestId = 'publish:$listing';
          final existing = await idempotency.load(requestId);
          if (existing?.status == ZfaIdempotencyStatus.committed) return;
          final record = ZfaIdempotencyRecord.fromTrusted(
            requestId: requestId,
            ownerId: 'owner',
            leaseExpiresAtMillis: clock.nowMillis + 60000,
            status: ZfaIdempotencyStatus.inFlight,
            replayPolicy: ZfaReplayPolicy.safe,
          );
          if (!await idempotency.tryAcquire(
            record,
            nowMillis: clock.nowMillis,
          )) {
            return;
          }
          if (!killed && listing == 'acme/sku-4') {
            killed = true;
            // The process dies AFTER the lease is taken and BEFORE the
            // commit, so the restart meets a recoverable in-flight record.
            throw StateError('simulated process kill mid-publish');
          }
          published[listing] = (published[listing] ?? 0) + 1;
          await idempotency.commit(
            record.copyWith(
              status: ZfaIdempotencyStatus.committed,
              completedAtMillis: clock.nowMillis,
            ),
          );
        }

        final scenario = RefreshCycleScenario(
          loadListings: () async => listings,
          listingKey: (listing) => '$listing',
          publish: (listing) => publish('$listing'),
          sellers: 3,
          targetsPerSeller: 4,
        );

        await expectLater(
          scenario.run(clock),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('simulated process kill mid-publish'),
            ),
          ),
        );

        final inFlight = await idempotency.load('publish:acme/sku-4');
        expect(
          inFlight?.status,
          ZfaIdempotencyStatus.inFlight,
          reason: 'the kill landed mid-publish, leaving a recoverable record',
        );
        expect(
          await idempotency.tryAcquire(inFlight!, nowMillis: clock.nowMillis),
          isFalse,
          reason: 'a live lease still fences the retry',
        );

        // The restart only recovers the record once the 60 s lease lapses.
        clock.advance(const Duration(seconds: 61));
        final proof = await scenario.run(clock);

        expect(proof.fetchCount(seller: 1), 4, reason: 'memoized fetch');
        expect(
          proof.publishCount(listing: 'acme/sku-4'),
          1,
          reason: 'idempotent publish',
        );
        expect(published, hasLength(12), reason: 'every listing is published');
        expect(
          published.values.every((count) => count == 1),
          isTrue,
          reason: 'no listing is published twice across the restart',
        );
        expect(
          (await idempotency.load('publish:acme/sku-4'))?.status,
          ZfaIdempotencyStatus.committed,
          reason: 'the recovered record is sealed exactly once',
        );
      },
    );
  });
}

ZfaTaskRegistry _registry(ZfaOutboxStorage outbox, List<String> executed) =>
    ZfaTaskRegistry()..register<Object?, Object?>(
      taskName: 'lease_task',
      decodeInitialInput: (wire) => wire['n'],
      buildTask: (input) => _task(outbox, executed),
    );

ZfaTask<Object?, Object?> _task(
  ZfaOutboxStorage outbox,
  List<String> executed,
) => ZfaTask<Object?, Object?>(
  name: 'lease_task',
  version: 1,
  input: 3,
  extractIdentity: (value) => <String, Object?>{'n': value},
  encodeInitialInput: (value) => <String, Object?>{'n': value},
  decodeFinalOutput: (wire) => wire['n'],
  phases: <ZfaTaskPhase<Object?, Object?>>[
    ZfaTaskPhase<Object?, Object?>(
      name: 'reserve',
      decodeInput: (wire) => wire['n'],
      encodeInput: (value) => <String, Object?>{'n': value},
      decodeOutput: (wire) => wire['n'],
      encodeOutput: (value) => <String, Object?>{'n': value},
      execute: (value, runtime) async {
        executed.add('reserve');
        return Result<Object?, AppFailure>.ok((value! as int) + 1);
      },
    ),
    ZfaTaskPhase<Object?, Object?>(
      name: 'commit',
      decodeInput: (wire) => wire['n'],
      encodeInput: (value) => <String, Object?>{'n': value},
      decodeOutput: (wire) => wire['n'],
      encodeOutput: (value) => <String, Object?>{'n': value},
      execute: (value, runtime) async {
        executed.add('commit');
        return Result<Object?, AppFailure>.ok((value! as int) * 2);
      },
    ),
  ],
);
