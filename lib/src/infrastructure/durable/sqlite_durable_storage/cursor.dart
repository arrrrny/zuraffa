part of 'sqlite_durable_storage.dart';

  /// The base the last committed pull advanced to, or `null` when no pull has committed one.
  @override
  Future<String?> loadCursor() async {
    return _cursor;
  }

  /// Commits [cursor] as the base the next pull advances from, ahead of the call returning.
  @override
  Future<void> saveCursor(String cursor) {
    return _serialized(() async {
      await _append('cursor', 'save', _cursorRecordId, <String, Object?>{
        'cursor': cursor,
      });
      _cursor = cursor;
    });
  }

  /// Clears the stored cursor, so the next pull asks for the whole remote state.
  @override
  Future<void> clearCursor() {
    return _serialized(() async {
      await _append(
        'cursor',
        'clear',
        _cursorRecordId,
        const <String, Object?>{},
      );
      _cursor = null;
    });
  }
