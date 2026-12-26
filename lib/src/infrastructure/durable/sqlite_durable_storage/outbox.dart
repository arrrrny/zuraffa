part of 'sqlite_durable_storage.dart';

  @override
  Future<void> enqueue(ZfaOutboxEntry entry) async {
    return upsert(entry);
  }

  @override
  Future<void> upsert(ZfaOutboxEntry entry) {
    return _serialized(() async {
      await _append('out', 'upsert', entry.entryId, entry.toWire());
      final previous = _outbox[entry.entryId];
      if (previous != null) {
        _dropOutboxKey(previous);
      }
      _outbox[entry.entryId] = entry;
      _delivered.remove(entry.entryId);
      _indexOutboxEntry(entry);
    });
  }

  @override
  Future<ZfaOutboxEntry?> findByKey(
    String entityType,
    Map<String, Object?> entityKeyWire,
  ) async {
    final entryId =
        _entryIdByKey[entityType]?[zfaPrincipalKeyWireDigest(entityKeyWire)];
    if (entryId == null) return null;
    return _outbox[entryId];
  }

  @override
  Future<List<ZfaOutboxEntry>> readPending() async {
    final pending =
        _outbox.values.where((e) => !_delivered.contains(e.entryId)).toList()
          ..sort((a, b) {
            final byTime = a.createdAtMillis.compareTo(b.createdAtMillis);
            return byTime != 0 ? byTime : a.entryId.compareTo(b.entryId);
          });
    return List<ZfaOutboxEntry>.unmodifiable(pending);
  }

  @override
  Future<List<ZfaOutboxEntry>> readDue(int nowMillis, {int? limit}) async {
    final due =
        _outbox.values.where((e) => !_delivered.contains(e.entryId)).where((e) {
          final retryAt = e.nextRetryAtMillis;
          return retryAt == null || retryAt <= nowMillis;
        }).toList()..sort((a, b) {
          final byTime = a.createdAtMillis.compareTo(b.createdAtMillis);
          return byTime != 0 ? byTime : a.entryId.compareTo(b.entryId);
        });
    return List<ZfaOutboxEntry>.unmodifiable(
      limit == null ? due : due.take(limit),
    );
  }

  @override
  Future<void> markDelivered(String entryId) {
    return _serialized(() async {
      final entry = _outbox[entryId];
      if (entry == null || _delivered.contains(entryId)) return;
      await _append('out', 'deliver', entryId, const <String, Object?>{});
      _delivered.add(entryId);
      _dropOutboxKey(entry);
    });
  }

  @override
  Future<void> stampAttempt(
    Iterable<String> entryIds, {
    required int attemptDelta,
    required int nextRetryAtMillis,
    required String lastError,
  }) {
    return _serialized(() async {
      for (final entryId in entryIds) {
        final entry = _outbox[entryId];
        if (entry == null || _delivered.contains(entryId)) continue;
        final stamped = entry.copyWith(
          attemptCount: entry.attemptCount + attemptDelta,
          nextRetryAtMillis: nextRetryAtMillis,
          lastError: lastError,
        );
        await _append('out', 'upsert', entryId, stamped.toWire());
        _outbox[entryId] = stamped;
      }
    });
  }

  @override
  Future<void> compactDelivered() {
    return _serialized(() async {
      final removed = <String, ZfaOutboxEntry>{
        for (final id in _delivered) id: ?_outbox[id],
      };
      _outbox.removeWhere((id, _) => _delivered.contains(id));
      _delivered.clear();
      try {
        await _rewrite();
      } on Object {
        // The rewrite is the durable half: a failure restores the in-memory entries
        // so RAM never claims a compaction the file does not hold.
        _outbox.addAll(removed);
        _delivered.addAll(removed.keys);
        rethrow;
      }
    });
  }

  void _indexOutboxEntry(ZfaOutboxEntry entry) {
    final byKey = _entryIdByKey[entry.entityType] ??= <String, String>{};
    byKey[zfaPrincipalKeyWireDigest(entry.entityKeyWire)] = entry.entryId;
  }

  void _dropOutboxKey(ZfaOutboxEntry entry) {
    final byKey = _entryIdByKey[entry.entityType];
    if (byKey == null) return;
    final digest = zfaPrincipalKeyWireDigest(entry.entityKeyWire);
    if (byKey[digest] == entry.entryId) {
      byKey.remove(digest);
    }
    if (byKey.isEmpty) {
      _entryIdByKey.remove(entry.entityType);
    }
  }
