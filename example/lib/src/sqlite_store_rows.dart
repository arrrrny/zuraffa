import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:zuraffa/zuraffa.dart';

/// Minimal `package:sqlite3`-backed [PersistentStoreRows] used by the example
/// to drive [SqliteStoreDataSource] offline against a temp database file.
final class SqliteStoreRows implements PersistentStoreRows {
  SqliteStoreRows._(this._db);

  final Database _db;

  static SqliteStoreRows open(String path) {
    final db = sqlite3.open(path);
    db.execute('''
      CREATE TABLE IF NOT EXISTS zfa_rows (
        collection TEXT NOT NULL,
        key_json TEXT NOT NULL,
        seq INTEGER NOT NULL,
        row_json TEXT NOT NULL,
        PRIMARY KEY (collection, key_json)
      );
    ''');
    return SqliteStoreRows._(db);
  }

  void close() {
    _db.close();
  }

  @override
  Future<List<Map<String, Object?>>> rows(String collection) async {
    final result = _db.select(
      'SELECT row_json FROM zfa_rows WHERE collection = ? ORDER BY seq ASC',
      <Object?>[collection],
    );
    return List<Map<String, Object?>>.unmodifiable(<Map<String, Object?>>[
      for (final row in result)
        Map<String, Object?>.from(jsonDecode(row['row_json'] as String) as Map),
    ]);
  }

  @override
  Future<void> put(
    String collection,
    Object key,
    Map<String, Object?> row,
  ) async {
    final keyJson = jsonEncode(key);
    final rowJson = jsonEncode(row);
    final existing = _db.select(
      'SELECT seq FROM zfa_rows WHERE collection = ? AND key_json = ?',
      <Object?>[collection, keyJson],
    );
    final int seq;
    if (existing.isNotEmpty) {
      seq = existing.first['seq'] as int;
    } else {
      final maxRow = _db.select(
        'SELECT COALESCE(MAX(seq), 0) + 1 AS next_seq '
        'FROM zfa_rows WHERE collection = ?',
        <Object?>[collection],
      );
      seq = maxRow.first['next_seq'] as int;
    }
    _db.execute(
      'INSERT OR REPLACE INTO zfa_rows (collection, key_json, seq, row_json) '
      'VALUES (?, ?, ?, ?)',
      <Object?>[collection, keyJson, seq, rowJson],
    );
  }

  @override
  Future<bool> erase(String collection, Object key) async {
    final keyJson = jsonEncode(key);
    _db.execute(
      'DELETE FROM zfa_rows WHERE collection = ? AND key_json = ?',
      <Object?>[collection, keyJson],
    );
    return _db.updatedRows > 0;
  }
}
