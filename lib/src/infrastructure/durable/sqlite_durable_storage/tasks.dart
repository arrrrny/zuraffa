part of 'sqlite_durable_storage.dart';

  @override
  Future<void> upsertTask(ZfaTaskRecord record) {
    return _serialized(() async {
      await _append('task', 'upsert', record.taskId, record.toWire());
      _tasks[record.taskId] = record;
      _noteTerminal(record);
    });
  }

  @override
  Future<ZfaTaskRecord?> loadTask(String taskId) async {
    return _tasks[taskId];
  }

  @override
  Future<bool> updateTaskStatus(
    String taskId,
    ZfaTaskStatus status, {
    required String ownerId,
  }) {
    return _serialized(() async {
      final existing = _tasks[taskId];
      if (existing == null || existing.ownerId != ownerId) return false;
      final updated = existing.copyWith(status: status);
      await _append('task', 'upsert', taskId, updated.toWire());
      _tasks[taskId] = updated;
      _noteTerminal(updated);
      return true;
    });
  }

  @override
  Future<bool> renewLease({
    required String taskId,
    required String ownerId,
    required int newLeaseExpiresAtMillis,
  }) {
    return _serialized(() async {
      final existing = _tasks[taskId];
      if (existing == null ||
          _isTerminal(existing.status) ||
          existing.ownerId != ownerId) {
        return false;
      }
      final renewed = existing.copyWith(
        leaseExpiresAtMillis: newLeaseExpiresAtMillis,
      );
      await _append('task', 'upsert', taskId, renewed.toWire());
      _tasks[taskId] = renewed;
      return true;
    });
  }

  @override
  Future<List<ZfaTaskCheckpoint>> loadCheckpoints(String taskId) async {
    final hits = _checkpoints.values.where((c) => c.taskId == taskId).toList()
      ..sort((a, b) => a.phaseIndex.compareTo(b.phaseIndex));
    return List<ZfaTaskCheckpoint>.unmodifiable(hits);
  }

  @override
  Future<List<ZfaTaskRecord>> listIncompleteTasks() async {
    final pending = _tasks.values.where((t) => !_isTerminal(t.status)).toList()
      ..sort((a, b) => a.taskId.compareTo(b.taskId));
    return List<ZfaTaskRecord>.unmodifiable(pending);
  }

  @override
  Future<List<ZfaTaskRecord>> listDueTasks(int nowMillis) async {
    final due =
        _tasks.values.where((t) {
          if (t.status != ZfaTaskStatus.waiting) return false;
          final next = t.nextAttemptAtMillis;
          return next != null && next <= nowMillis;
        }).toList()..sort((a, b) {
          final byDue = a.nextAttemptAtMillis!.compareTo(
            b.nextAttemptAtMillis!,
          );
          return byDue != 0 ? byDue : a.taskId.compareTo(b.taskId);
        });
    return List<ZfaTaskRecord>.unmodifiable(due);
  }

  @override
  Future<bool> recordAttempt({
    required String taskId,
    required String ownerId,
    required int attemptCount,
    required int? nextAttemptAtMillis,
    required Map<String, Object?> lastFailure,
    required int updatedAtMillis,
  }) {
    return _serialized(() async {
      final existing = _tasks[taskId];
      if (existing == null || existing.ownerId != ownerId) return false;
      final parked = nextAttemptAtMillis != null;
      final recorded = existing.copyWith(
        attemptCount: attemptCount,
        nextAttemptAtMillis: nextAttemptAtMillis,
        lastFailure: lastFailure,
        updatedAtMillis: updatedAtMillis,
        status: parked ? ZfaTaskStatus.waiting : existing.status,
        leaseExpiresAtMillis: parked ? 0 : existing.leaseExpiresAtMillis,
      );
      await _append('task', 'upsert', taskId, recorded.toWire());
      _tasks[taskId] = recorded;
      return true;
    });
  }

  @override
  Future<bool> saveCheckpoint(
    ZfaTaskCheckpoint checkpoint, {
    required String ownerId,
  }) {
    return _serialized(() async {
      final task = _tasks[checkpoint.taskId];
      if (task == null || task.ownerId != ownerId) return false;
      final key = _checkpointKey(checkpoint.taskId, checkpoint.phaseIndex);
      await _append('cp', 'upsert', key, checkpoint.toWire());
      _checkpoints[key] = checkpoint;
      return true;
    });
  }

  @override
  Future<void> compactCompletedBefore(int maxRetainedCompleted) {
    return _serialized(() async {
      final keepCount = maxRetainedCompleted < 0 ? 0 : maxRetainedCompleted;
      if (_terminalOrder.length <= keepCount) return;
      final evictCount = _terminalOrder.length - keepCount;
      final toEvict = _terminalOrder.sublist(0, evictCount);
      for (final taskId in toEvict) {
        await _append('task', 'evict', taskId, const <String, Object?>{});
        _tasks.remove(taskId);
        _checkpoints.removeWhere((key, _) => key.startsWith('$taskId|'));
      }
      _terminalOrder.removeRange(0, evictCount);
    });
  }

  bool _isTerminal(ZfaTaskStatus status) {
    return status == ZfaTaskStatus.completed ||
        status == ZfaTaskStatus.failed ||
        status == ZfaTaskStatus.aborted;
  }

  void _noteTerminal(ZfaTaskRecord record) {
    final terminal = _isTerminal(record.status);
    _terminalOrder.remove(record.taskId);
    if (terminal) {
      _terminalOrder.add(record.taskId);
    }
  }
  static String _checkpointKey(String taskId, int phaseIndex) {
    return '$taskId|$phaseIndex';
  }
