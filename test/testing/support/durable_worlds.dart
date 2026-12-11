import 'dart:io';

import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';

/// The durable worlds every kernel proof runs against: the file-backed
/// JSONL store and the SQLite store.
enum DurableWorld { jsonl, sqlite }

/// Opens [world]'s store over [file].
Future<ZfaTaskStorage> openDurableWorld(DurableWorld world, File file) =>
    switch (world) {
      DurableWorld.jsonl => JsonlDurableStorage.open(file),
      DurableWorld.sqlite => SqliteDurableStorage.open(file),
    };

/// Closes [world]'s store.
Future<void> closeDurableWorld(DurableWorld world, ZfaTaskStorage storage) =>
    switch (world) {
      DurableWorld.jsonl => (storage as JsonlDurableStorage).close(),
      DurableWorld.sqlite => (storage as SqliteDurableStorage).close(),
    };

/// A storage that simulates a process kill at a phase's pending checkpoint.
final class KillBeforeStorage implements ZfaTaskStorage {
  KillBeforeStorage(this._inner, {required this.phase});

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
