part of 'sqlite_durable_storage.dart';

  Future<void> _append(
    String kind,
    String op,
    String id,
    Map<String, Object?> wire,
  ) async {
    _requireOpen();
    _requireAutocommit();
    final encoded = jsonEncode(wire);
    switch (kind) {
      case 'task':
        if (op == 'evict') {
          _db.execute('DELETE FROM durable_tasks WHERE id = ?', <Object?>[id]);
          // The task's checkpoint rows are keyed `$id|<phaseIndex>` and `_apply`
          // drops them too: leaving them in the table would replay them back into
          // _checkpoints on the next open and grow the table without bound.
          // substr, not LIKE: task ids may contain `%` or `_`.
          _db.execute(
            'DELETE FROM durable_checkpoints WHERE substr(id, 1, ?) = ?',
            <Object?>[id.length + 1, '$id|'],
          );
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO durable_tasks (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'cp':
        _db.execute(
          'INSERT OR REPLACE INTO durable_checkpoints (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'idem':
        if (op == 'delete') {
          _db.execute('DELETE FROM durable_idempotency WHERE id = ?', <Object?>[
            id,
          ]);
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO durable_idempotency (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'wal':
        _db.execute(
          'INSERT OR REPLACE INTO durable_journal (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
      case 'out':
        if (op == 'deliver') {
          _db.execute(
            'UPDATE durable_outbox SET delivered = 1 WHERE id = ?',
            <Object?>[id],
          );
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO durable_outbox (id, wire, delivered) '
          'VALUES (?, ?, 0)',
          <Object?>[id, encoded],
        );
      case 'cursor':
        // A cleared cursor is a row DELETED, not a row holding `null`: the next
        // open must replay "no committed base", and an empty wire map cannot spell
        // that without a second sentinel this engine would have to decode.
        if (op == 'clear') {
          _db.execute('DELETE FROM durable_cursor WHERE id = ?', <Object?>[id]);
          return;
        }
        _db.execute(
          'INSERT OR REPLACE INTO durable_cursor (id, wire) VALUES (?, ?)',
          <Object?>[id, encoded],
        );
    }
  }

  Future<void> _replay() async {
    final skipped = <String>[];
    for (final row in _db.select(
      'SELECT id, wire FROM durable_tasks ORDER BY rowid',
    )) {
      try {
        _apply(
          'task',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('durable_tasks ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM durable_checkpoints ORDER BY rowid',
    )) {
      try {
        _apply(
          'cp',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('durable_checkpoints ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM durable_idempotency ORDER BY rowid',
    )) {
      try {
        _apply(
          'idem',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('durable_idempotency ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM durable_journal ORDER BY rowid',
    )) {
      try {
        _apply(
          'wal',
          'upsert',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('durable_journal ${row['id']}: $error');
      }
    }
    for (final row in _db.select(
      'SELECT id, wire, delivered FROM durable_outbox ORDER BY rowid',
    )) {
      final id = row['id']! as String;
      try {
        _apply('out', 'upsert', id, _decodeWire(row['wire']! as String));
      } on Object catch (error) {
        skipped.add('durable_outbox $id: $error');
        continue;
      }
      if ((row['delivered']! as int) != 0) {
        _apply('out', 'deliver', id, const <String, Object?>{});
      }
    }
    for (final row in _db.select(
      'SELECT id, wire FROM durable_cursor ORDER BY rowid',
    )) {
      try {
        _apply(
          'cursor',
          'save',
          row['id']! as String,
          _decodeWire(row['wire']! as String),
        );
      } on Object catch (error) {
        skipped.add('durable_cursor ${row['id']}: $error');
      }
    }
    if (skipped.isNotEmpty) {
      throw AppFailure.storage(
        message:
            'Replay skipped ${skipped.length} undecodable durable row(s): '
            '${skipped.join(', ')}',
        code: 'storage.corrupt_record',
      );
    }
    _walMaxSequence = _journal.values.fold<int>(
      0,
      (max, r) => r.sequence > max ? r.sequence : max,
    );
  }

  void _createTables() {
    _db.execute(
      'CREATE TABLE IF NOT EXISTS durable_tasks ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS durable_checkpoints ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS durable_idempotency ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS durable_journal ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS durable_outbox ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL, '
      'delivered INTEGER NOT NULL DEFAULT 0)',
    );
    _db.execute(
      'CREATE TABLE IF NOT EXISTS durable_cursor ('
      'id TEXT PRIMARY KEY NOT NULL, wire TEXT NOT NULL)',
    );
  }

  void _migrate() {
    _db.execute(
      'CREATE TABLE IF NOT EXISTS durable_meta ('
      'key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)',
    );
    final stamp = _db.select(
      "SELECT value FROM durable_meta WHERE key = 'schema_version'",
    );
    final current = stamp.isEmpty
        ? 0
        : int.parse(stamp.first.columnAt(0) as String);
    if (current > _schemaVersion) {
      throw AppFailure.storage(
        message:
            'SqliteDurableStorage.open refused: the durable schema is newer '
            '(${current.toString()}) than this build (${_schemaVersion.toString()}) '
            '--> fix: upgrade the application; never downgrade the durable tables.',
        code: 'storage.schema_newer',
      );
    }
    if (current < _schemaVersion) {
      _createTables();
      // The copy and the stamp are ONE unit: a crash between them would leave
      // the store stamped as migrated while rows still lived only in the legacy
      // tables, and every later open would skip them forever.
      _db.execute('SAVEPOINT durable_migrate');
      try {
        if (current == 0) {
          _migrateLegacyTables();
        }
        _db.execute(
          "INSERT OR REPLACE INTO durable_meta (key, value) VALUES ('schema_version', ?)",
          <Object?>[_schemaVersion.toString()],
        );
        _db.execute('RELEASE durable_migrate');
      } on Object {
        try {
          _db.execute('ROLLBACK TO durable_migrate');
          _db.execute('RELEASE durable_migrate');
        } on Object {
          // SQLite already released the savepoint with the failed transaction
          // (SQLITE_FULL rolls the whole transaction back); the original
          // failure below is the one worth reporting.
        }
        rethrow;
      }
    }
  }

  void _migrateLegacyTables() {
    if (_hasLegacyShape('tasks', const <String>['id', 'wire'])) {
      _db.execute(
        'INSERT OR REPLACE INTO durable_tasks (id, wire) '
        'SELECT id, wire FROM tasks',
      );
    }
    if (_hasLegacyShape('checkpoints', const <String>['id', 'wire'])) {
      _db.execute(
        'INSERT OR REPLACE INTO durable_checkpoints (id, wire) '
        'SELECT id, wire FROM checkpoints',
      );
    }
    if (_hasLegacyShape('idempotency', const <String>['id', 'wire'])) {
      _db.execute(
        'INSERT OR REPLACE INTO durable_idempotency (id, wire) '
        'SELECT id, wire FROM idempotency',
      );
    }
    if (_hasLegacyShape('journal', const <String>['id', 'wire'])) {
      _db.execute(
        'INSERT OR REPLACE INTO durable_journal (id, wire) '
        'SELECT id, wire FROM journal',
      );
    }
    if (_hasLegacyShape('outbox', const <String>['id', 'wire', 'delivered'])) {
      _db.execute(
        'INSERT OR REPLACE INTO durable_outbox (id, wire, delivered) '
        'SELECT id, wire, delivered FROM outbox',
      );
    }
    if (_hasLegacyShape('cursor', const <String>['id', 'wire'])) {
      _db.execute(
        'INSERT OR REPLACE INTO durable_cursor (id, wire) '
        'SELECT id, wire FROM cursor',
      );
    }
  }

  bool _hasLegacyShape(String table, List<String> columns) {
    final info = _db.select('SELECT name FROM pragma_table_info(?)', <Object?>[
      table,
    ]);
    if (info.length != columns.length) return false;
    for (var index = 0; index < columns.length; index++) {
      if (info[index]['name'] != columns[index]) return false;
    }
    return true;
  }

  Map<String, Object?> _decodeWire(String encoded) {
    final decoded = jsonDecode(encoded);
    return Map<String, Object?>.from(decoded as Map<Object?, Object?>);
  }

  void _apply(String kind, String op, String id, Map<String, Object?> wire) {
    switch (kind) {
      case 'task':
        if (op == 'evict') {
          _tasks.remove(id);
          _terminalOrder.remove(id);
          _checkpoints.removeWhere((key, _) => key.startsWith('$id|'));
          return;
        }
        if (op == 'status') {
          final existing = _tasks[id];
          if (existing != null) {
            final status = ZfaTaskStatus.values.byName(
              wire['status']! as String,
            );
            final updated = existing.copyWith(status: status);
            _tasks[id] = updated;
            _noteTerminal(updated);
          }
          return;
        }
        final task = zfaDecodeTaskRecord(wire).getOrThrow();
        _tasks[id] = task;
        _noteTerminal(task);
      case 'cp':
        _checkpoints[id] = ZfaTaskCheckpoint.fromWire(wire).getOrThrow();
      case 'idem':
        if (op == 'delete') {
          _idempotency.remove(id);
          return;
        }
        _idempotency[id] = ZfaIdempotencyRecord.fromWire(wire).getOrThrow();
      case 'wal':
        _journal[id] = ZfaWalRecord.fromWire(wire).getOrThrow();
      case 'out':
        if (op == 'deliver') {
          _delivered.add(id);
          final deliveredEntry = _outbox[id];
          if (deliveredEntry != null) {
            _dropOutboxKey(deliveredEntry);
          }
          return;
        }
        final previousEntry = _outbox[id];
        if (previousEntry != null) {
          _dropOutboxKey(previousEntry);
        }
        final appliedEntry = ZfaOutboxEntry.fromWire(wire).getOrThrow();
        _outbox[id] = appliedEntry;
        _delivered.remove(id);
        _indexOutboxEntry(appliedEntry);
      case 'cursor':
        _cursor = op == 'clear' ? null : wire['cursor']! as String;
    }
  }
