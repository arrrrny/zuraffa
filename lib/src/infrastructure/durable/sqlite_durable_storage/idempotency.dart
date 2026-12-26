part of 'sqlite_durable_storage.dart';

  @override
  Future<bool> tryAcquire(Object record, {required int nowMillis}) {
    return _serialized(() async {
      if (record is ZfaTaskRecord) {
        final existing = _tasks[record.taskId];
        if (existing == null) {
          await _append('task', 'upsert', record.taskId, record.toWire());
          _tasks[record.taskId] = record;
          _noteTerminal(record);
          return true;
        }
        if (existing.status == ZfaTaskStatus.completed) return false;
        final sameOwner = existing.ownerId == record.ownerId;
        final leaseExpired = existing.leaseExpiresAtMillis <= nowMillis;
        final parkedForRecovery =
            existing.status == ZfaTaskStatus.compensationFailed;
        if (!sameOwner && !leaseExpired && !parkedForRecovery) return false;
        // The wait is over the moment a runner owns the task again: keeping the
        // instant would leave an acquired task looking parked to listDueTasks.
        // `copyWith` sentinel-defaults this parameter, so omitting it KEEPS the
        // parked instant and the clear is an explicit null. It travels through a
        // local because `avoid_redundant_argument_values` reads a null argument as
        // the default (it cannot see the sentinel), and the proof rules forbid a
        // suppression comment.
        int? clearedInstant;
        final acquired = existing.copyWith(
          ownerId: record.ownerId,
          leaseExpiresAtMillis: record.leaseExpiresAtMillis,
          status: record.status,
          nextAttemptAtMillis: clearedInstant,
        );
        await _append('task', 'upsert', record.taskId, acquired.toWire());
        _tasks[record.taskId] = acquired;
        _noteTerminal(acquired);
        return true;
      }
      if (record is ZfaIdempotencyRecord) {
        final existing = _idempotency[record.requestId];
        if (existing != null &&
            (existing.status == ZfaIdempotencyStatus.committed ||
                existing.replayPolicy == ZfaReplayPolicy.unsafe ||
                existing.leaseExpiresAtMillis > nowMillis)) {
          return false;
        }
        await _append('idem', 'upsert', record.requestId, record.toWire());
        _idempotency[record.requestId] = record;
        return true;
      }
      return false;
    });
  }

  @override
  Future<ZfaIdempotencyRecord?> load(String requestId) async {
    return _idempotency[requestId];
  }

  @override
  Future<bool> renew({
    required String requestId,
    required String ownerId,
    required int newLeaseExpiresAtMillis,
  }) {
    return _serialized(() async {
      final existing = _idempotency[requestId];
      if (existing == null ||
          existing.status != ZfaIdempotencyStatus.inFlight ||
          existing.ownerId != ownerId) {
        return false;
      }
      final renewed = existing.copyWith(
        leaseExpiresAtMillis: newLeaseExpiresAtMillis,
      );
      await _append('idem', 'upsert', requestId, renewed.toWire());
      _idempotency[requestId] = renewed;
      return true;
    });
  }

  @override
  Future<void> commit(ZfaIdempotencyRecord record) {
    return _serialized(() async {
      await _append('idem', 'upsert', record.requestId, record.toWire());
      _idempotency[record.requestId] = record;
    });
  }

  @override
  Future<void> release(String requestId, {required String ownerId}) {
    return _serialized(() async {
      final existing = _idempotency[requestId];
      if (existing == null ||
          existing.status != ZfaIdempotencyStatus.inFlight ||
          existing.ownerId != ownerId) {
        return;
      }
      await _append('idem', 'delete', requestId, const <String, Object?>{});
      _idempotency.remove(requestId);
    });
  }

  @override
  Future<int> compactExpired({required int beforeMillis}) {
    return _serialized(() async {
      final doomed = <String>[];
      for (final entry in _idempotency.entries) {
        final record = entry.value;
        if (record.status == ZfaIdempotencyStatus.committed &&
            record.completedAtMillis != null &&
            record.completedAtMillis! < beforeMillis) {
          doomed.add(entry.key);
        }
      }
      for (final requestId in doomed) {
        await _append('idem', 'delete', requestId, const <String, Object?>{});
        _idempotency.remove(requestId);
      }
      return doomed.length;
    });
  }
