import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

/// The kill-before-a-phase matrix (arrrrny/zuraffa#2373): for each durable
/// world, a process that dies before a phase commits must resume to the same
/// final world as a clean run, without re-running an already committed phase.
void main() {
  for (final world in _World.values) {
    for (final killAt in <String>['reserve', 'commit']) {
      test(
        '${world.name}: kill before $killAt resumes to the clean world',
        () async {
          final temp = await Directory.systemTemp.createTemp('kill_matrix_');
          addTearDown(() {
            if (temp.existsSync()) temp.deleteSync(recursive: true);
          });

          final clean = await _runWorld(
            world: world,
            file: File('${temp.path}/clean.db'),
            killAt: null,
          );
          final faulted = await _runWorld(
            world: world,
            file: File('${temp.path}/faulted.db'),
            killAt: killAt,
          );

          expect(
            faulted.executed.where((e) => e == 'reserve'),
            hasLength(1),
            reason: 'a committed phase is never re-run',
          );
          expect(
            faulted.snapshot,
            clean.snapshot,
            reason: 'the resumed world must converge on the clean one',
          );
          expect(
            (faulted.snapshot['outbox']! as List<String>),
            hasLength(2),
            reason: 'both phases enqueued their outbox entry',
          );
        },
      );
    }
  }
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

Future<_WorldResult> _runWorld({
  required _World world,
  required File file,
  required String? killAt,
}) async {
  final clock = ZfaVirtualClock(0);
  final executed = <String>[];
  final compensated = <String>[];

  // Process one: runs until a phase commits (or dies before [killAt]).
  final first = await _open(world, file);
  final firstOutbox = first as ZfaOutboxStorage;
  final firstStorage = killAt == null
      ? first
      : _KillBeforeStorage(first, phase: killAt);
  try {
    await ZfaTaskRunner(
      storage: firstStorage,
      registry: _registry(firstOutbox, executed, compensated),
      ownerId: 'owner-a',
    ).runOrResume(
      _task(firstOutbox, executed, compensated),
      ZfaContext.root(clock: clock),
    );
  } on Object {
    // The simulated crash: the process is gone, the journal is not.
  } finally {
    await _close(world, first);
  }

  // Process two: waits out the dead owner's lease and recovers the record.
  clock.advance(const Duration(minutes: 1));
  final second = await _open(world, file);
  final secondOutbox = second as ZfaOutboxStorage;
  await ZfaTaskRunner(
    storage: second,
    registry: _registry(secondOutbox, executed, compensated),
    ownerId: 'owner-b',
  ).resumeAll(ZfaContext.root(clock: clock));

  final gate = WorldDifferentialGate();
  final snapshot = <String, Object?>{
    'tasks': await gate.taskSnapshot(second),
    'outbox': await gate.outboxSnapshot(secondOutbox),
  };
  await _close(world, second);
  return _WorldResult(snapshot: snapshot, executed: executed);
}

ZfaTaskRegistry _registry(
  ZfaOutboxStorage outbox,
  List<String> executed,
  List<String> compensated,
) => ZfaTaskRegistry()
  ..register<Object?, Object?>(
    taskName: 'matrix_task',
    decodeInitialInput: (wire) => wire['n'],
    buildTask: (input) => _task(outbox, executed, compensated),
  );

ZfaOutboxEntry _entry(String phase, int id) => ZfaOutboxEntry(
  entryId: 'entry-$phase',
  entityType: 'Listing',
  entityKeyWire: <String, Object?>{'id': id},
  requestId: 'request-$phase',
  patchWire: const <String, Object?>{},
  createdAtMillis: 0,
);

ZfaTask<Object?, Object?> _task(
  ZfaOutboxStorage outbox,
  List<String> executed,
  List<String> compensated,
) {
  ZfaTaskPhase<Object?, Object?> phase(
    String name, {
    required int id,
    required int Function(int input) body,
    bool compensates = false,
  }) => ZfaTaskPhase<Object?, Object?>(
    name: name,
    decodeInput: (wire) => wire['n'],
    encodeInput: (value) => <String, Object?>{'n': value},
    decodeOutput: (wire) => wire['n'],
    encodeOutput: (value) => <String, Object?>{'n': value},
    execute: (value, runtime) async {
      executed.add(name);
      await outbox.enqueue(_entry(name, id));
      return Result<Object?, AppFailure>.ok(body(value! as int));
    },
    compensate: compensates
        ? (value, runtime) async {
            compensated.add(name);
            return const Result<void, AppFailure>.ok(null);
          }
        : null,
  );

  return ZfaTask<Object?, Object?>(
    name: 'matrix_task',
    version: 1,
    input: 3,
    extractIdentity: (value) => <String, Object?>{'n': value},
    encodeInitialInput: (value) => <String, Object?>{'n': value},
    decodeFinalOutput: (wire) => wire['n'],
    phases: <ZfaTaskPhase<Object?, Object?>>[
      phase('reserve', id: 1, body: (input) => input + 1, compensates: true),
      phase('commit', id: 2, body: (input) => input * 2),
    ],
  );
}

/// A storage that simulates a process kill at a phase's pending checkpoint.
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

final class _WorldResult {
  _WorldResult({required this.snapshot, required this.executed});

  final Map<String, Object?> snapshot;
  final List<String> executed;
}
