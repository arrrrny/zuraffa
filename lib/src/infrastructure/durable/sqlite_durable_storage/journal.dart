part of 'sqlite_durable_storage.dart';

  @override
  Future<void> append(ZfaWalRecord record) {
    return _serialized(() async {
      await _append('wal', 'upsert', record.recordId, record.toWire());
      if (record.sequence > _walMaxSequence) {
        _walMaxSequence = record.sequence;
      }
      _journal[record.recordId] = record;
    });
  }

  @override
  Future<void> markCommitted(
    String recordId, {
    Map<String, Object?>? commitMetadata,
  }) {
    return _serialized(() async {
      final existing = _journal[recordId];
      if (existing == null) return;
      final committed = existing.copyWith(status: ZfaWalStatus.committed);
      await _append('wal', 'upsert', recordId, committed.toWire());
      _journal[recordId] = committed;
    });
  }

  @override
  Future<List<ZfaWalRecord>> readUncommitted() async {
    return _journalOrdered()
        .where((r) => r.status == ZfaWalStatus.pending)
        .toList(growable: false);
  }

  @override
  Future<List<ZfaWalRecord>> readAll() async {
    return List<ZfaWalRecord>.unmodifiable(_journalOrdered());
  }

  @override
  Future<void> compactThrough(int sequenceNumber) {
    return _serialized(() async {
      final doomed = _journal.values
          .where((r) => r.sequence <= sequenceNumber)
          .map((r) => r.recordId)
          .toList();
      final removed = <String, ZfaWalRecord>{};
      for (final recordId in doomed) {
        final record = _journal.remove(recordId);
        if (record != null) {
          removed[recordId] = record;
        }
      }
      try {
        await _rewrite();
      } on Object {
        // The rewrite is the durable half: a failure restores the in-memory entries
        // so RAM never claims a compaction the file does not hold.
        _journal.addAll(removed);
        rethrow;
      }
    });
  }

  @override
  Future<int> maxSequence() async {
    return _walMaxSequence;
  }

  Future<void> _rewrite() async {
    _requireOpen();
    _requireAutocommit();
    _db.execute('SAVEPOINT durable_rewrite');
    try {
      _db.execute('DELETE FROM durable_tasks');
      _db.execute('DELETE FROM durable_checkpoints');
      _db.execute('DELETE FROM durable_idempotency');
      _db.execute('DELETE FROM durable_journal');
      _db.execute('DELETE FROM durable_outbox');
      _db.execute('DELETE FROM durable_cursor');
      for (final e in _tasks.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO durable_tasks (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _checkpoints.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO durable_checkpoints (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _idempotency.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO durable_idempotency (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _journal.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO durable_journal (id, wire) VALUES (?, ?)',
          <Object?>[e.key, jsonEncode(e.value.toWire())],
        );
      }
      for (final e in _outbox.entries) {
        _db.execute(
          'INSERT OR REPLACE INTO durable_outbox (id, wire, delivered) '
          'VALUES (?, ?, ?)',
          <Object?>[
            e.key,
            jsonEncode(e.value.toWire()),
            _delivered.contains(e.key) ? 1 : 0,
          ],
        );
      }
      final cursor = _cursor;
      if (cursor != null) {
        _db.execute(
          'INSERT OR REPLACE INTO durable_cursor (id, wire) VALUES (?, ?)',
          <Object?>[
            _cursorRecordId,
            jsonEncode(<String, Object?>{'cursor': cursor}),
          ],
        );
      }
      _db.execute('RELEASE durable_rewrite');
    } on Object {
      _db.execute('ROLLBACK TO durable_rewrite');
      _db.execute('RELEASE durable_rewrite');
      rethrow;
    }
  }

  List<ZfaWalRecord> _journalOrdered() {
    final records = _journal.values.toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    return records;
  }
