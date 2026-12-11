import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

/// The lease-steal and refresh-cycle proofs (arrrrny/zuraffa#2373) against the
/// committed durable runtime, over both persistent worlds.
void main() {
  group('lease steal mid-phase', () {
    for (final world in _World.values) {
      test('${world.name}: a steal mid-phase fences the stale owner', () async {
        final temp = await Directory.systemTemp.createTemp('lease_steal_');
        addTearDown(() {
          if (temp.existsSync()) temp.deleteSync(recursive: true);
        });

        final storage = await _open(world, File('${temp.path}/world.db'));
        addTearDown(() => _close(world, storage));
        final outbox = storage as ZfaOutboxStorage;
        final clock = ZfaVirtualClock(0);
        final executed = <String>[];

        // Owner A starts the task and commits its first phase, then dies
        // before the second phase commits.
        final task = _task(outbox, executed);
        await expectLater(
          ZfaTaskRunner(
            storage: _KillBeforeStorage(storage, phase: 'commit'),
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
        final published = <String, int>{};

        Future<void> publish(String listing) async {
          final requestId = 'publish:$listing';
          final existing = await idempotency.load(requestId);
          if (existing?.status == ZfaIdempotencyStatus.committed) return;
          final record = ZfaIdempotencyRecord.fromTrusted(
            requestId: requestId,
            ownerId: 'owner',
            leaseExpiresAtMillis: 60000,
            status: ZfaIdempotencyStatus.inFlight,
            replayPolicy: ZfaReplayPolicy.safe,
          );
          if (!await idempotency.tryAcquire(record, nowMillis: 0)) return;
          published[listing] = (published[listing] ?? 0) + 1;
          await idempotency.commit(
            record.copyWith(
              status: ZfaIdempotencyStatus.committed,
              completedAtMillis: 1,
            ),
          );
        }

        final scenario =
            RefreshCycleScenario(
                loadListings: () async => listings,
                listingKey: (listing) => '$listing',
                publish: (listing) => publish('$listing'),
                sellers: 3,
                targetsPerSeller: 4,
              )
              ..killBefore(phase: 'publish', seller: 1)
              ..restart();

        final proof = await scenario.run(ZfaVirtualClock(0));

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
      },
    );
  });
}

enum _World { jsonl, sqlite }

Future<ZfaTaskStorage> _open(_World world, File file) => switch (world) {
  _World.jsonl => JsonlDurableStorage.open(file),
  _World.sqlite => SqliteDurableStorage.open(file),
};

Future<void> _close(_World world, ZfaTaskStorage storage) => switch (world) {
  _World.jsonl => (storage as JsonlDurableStorage).close(),
  _World.sqlite => (storage as SqliteDurableStorage).close(),
};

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

/// A storage that simulates a crash before a phase's pending checkpoint lands.
final class _KillBeforeStorage implements ZfaTaskStorage {
  _KillBeforeStorage(this._inner, {required this.phase});

  final ZfaTaskStorage _inner;
  final String phase;
  bool _armed = true;

  @override
  Future<void> upsertTask(ZfaTaskRecord record) => _inner.upsertTask(record);

  @override
  Future<ZfaTaskRecord?> loadTask(String taskId) => _inner.loadTask(taskId);

  @override
  Future<bool> tryAcquire(ZfaTaskRecord candidate, {required int nowMillis}) =>
      _inner.tryAcquire(candidate, nowMillis: nowMillis);

  @override
  Future<bool> renewLease({
    required String taskId,
    required String ownerId,
    required int newLeaseExpiresAtMillis,
  }) => _inner.renewLease(
    taskId: taskId,
    ownerId: ownerId,
    newLeaseExpiresAtMillis: newLeaseExpiresAtMillis,
  );

  @override
  Future<bool> updateTaskStatus(
    String taskId,
    ZfaTaskStatus status, {
    required String ownerId,
  }) => _inner.updateTaskStatus(taskId, status, ownerId: ownerId);

  @override
  Future<List<ZfaTaskRecord>> listIncompleteTasks() =>
      _inner.listIncompleteTasks();

  @override
  Future<List<ZfaTaskRecord>> listDueTasks(int nowMillis) =>
      _inner.listDueTasks(nowMillis);

  @override
  Future<bool> recordAttempt({
    required String taskId,
    required String ownerId,
    required int attemptCount,
    required int? nextAttemptAtMillis,
    required Map<String, Object?> lastFailure,
    required int updatedAtMillis,
  }) => _inner.recordAttempt(
    taskId: taskId,
    ownerId: ownerId,
    attemptCount: attemptCount,
    nextAttemptAtMillis: nextAttemptAtMillis,
    lastFailure: lastFailure,
    updatedAtMillis: updatedAtMillis,
  );

  @override
  Future<bool> saveCheckpoint(
    ZfaTaskCheckpoint checkpoint, {
    required String ownerId,
  }) async {
    if (_armed &&
        checkpoint.phaseName == phase &&
        checkpoint.status == ZfaCheckpointStatus.pending) {
      _armed = false;
      throw StateError('simulated process kill before phase $phase');
    }
    return _inner.saveCheckpoint(checkpoint, ownerId: ownerId);
  }

  @override
  Future<List<ZfaTaskCheckpoint>> loadCheckpoints(String taskId) =>
      _inner.loadCheckpoints(taskId);

  @override
  Future<void> compactCompletedBefore(int maxRetainedCompleted) =>
      _inner.compactCompletedBefore(maxRetainedCompleted);
}
