// Shared durable-test fixtures for `test/testing/`.
//
// [KillBeforeStorage] wraps a real [ZfaTaskStorage] and dies at one checkpoint
// write, leaving the journal exactly as a crashed process left it. The kill
// window is a predicate, so a suite can kill on a phase's pending checkpoint
// (the classic crash-before-commit window) or on its committed checkpoint (the
// crash-after-body window).
import 'package:zuraffa_core/durable.dart';

/// A storage that simulates a process kill at the first matching checkpoint
/// write, leaving the journal as the crashed process left it.
final class KillBeforeStorage implements ZfaTaskStorage {
  KillBeforeStorage(this._inner, {required this.kill});

  /// Kills before [phase]'s pending checkpoint lands: the phase body has not
  /// run yet, so resume re-enters it from the start.
  factory KillBeforeStorage.beforePending(ZfaTaskStorage inner, String phase) =>
      KillBeforeStorage(
        inner,
        kill: (checkpoint) =>
            checkpoint.phaseName == phase &&
            checkpoint.status == ZfaCheckpointStatus.pending,
      );

  final ZfaTaskStorage _inner;
  final bool Function(ZfaTaskCheckpoint checkpoint) kill;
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
    if (_armed && kill(checkpoint)) {
      _armed = false;
      throw StateError('simulated process kill before ${checkpoint.phaseName}');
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
