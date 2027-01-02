/// Regression pins for the arrrrny/zuraffa#2774 follow-up findings — the
/// orphaned CodeRabbit findings from the review of PR #2700 (reviewed commit
/// c1c00cf), which landed after the pull request was merged/closed.
///
/// Each test pins one finding's exact scenario against the FileWalRows facade:
///  - finding 1 (major): canonical slot identity for composite Map keys —
///    `erase` with a reordered insertion order, and a reordered composite
///    tombstone, must still resolve and remove the live row;
///  - finding 2 (major): a valid record (row or tombstone) lacking only its
///    final newline must survive a following `put()` (not be truncated away);
///  - finding 3 (major): a record without a `key`, or with a non-Map `row`
///    (e.g. null), must raise WalCorruption instead of silently deleting a
///    row or creating a "null" slot;
///  - finding 4 (major): invalid UTF-8 inside a JSON string must raise
///    WalCorruption on replay instead of being replaced with U+FFFD.
///
/// These scenarios fail on the pre-fix facade (reviewed commit c1c00cf) and
/// pass on the fixed default branch; they guard the follow-up requirements
/// against regression. The pre-existing suite (file_wal_rows_regress_test.dart)
/// covers the same defect classes, but finding 1 was exercised there with a
/// custom key class rather than the review's literal Map key, and the
/// reordered-tombstone case was not covered at all.
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

Directory _tmp() => Directory.systemTemp.createTempSync('fwrows_2774_');

Future<void> _write(Directory dir, String collection, List<int> bytes) async {
  await File('${dir.path}/${Uri.encodeComponent(collection)}.wal')
      .writeAsBytes(bytes);
}

void main() {
  test(
    'F1: literal Map key reordered erase returns true and removes row',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);
      await rows.put('c', {'a': 1, 'b': 2}, {'v': 1});
      // The review's exact scenario: erase with reordered insertion order must
      // resolve the canonical slot and remove the row.
      expect(await rows.erase('c', {'b': 2, 'a': 1}), isTrue);
      expect((await rows.rows('c')), isEmpty);
    },
  );

  test(
    'F1b: tombstone with reordered composite key removes the live row',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);
      await rows.put('c', {'a': 1, 'b': 2}, {'v': 1});
      // A pre-existing tombstone written with a different insertion order must
      // still remove the live row when replayed (finding 1's tombstone clause).
      await _write(
        dir,
        'c',
        utf8.encode(
          '{"key":{"a":1,"b":2},"row":{"v":1}}\n'
          '{"key":{"b":2,"a":1},"erased":true}\n',
        ),
      );
      expect((await rows.rows('c')), isEmpty);
    },
  );

  test('F2: valid unterminated row survives a following put', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    await _write(dir, 'c', utf8.encode('{"key":"a","row":{"v":1}}'));
    final rows = FileWalRows(directoryPath: dir.path);
    await rows.put('c', 'b', {'v': 2});
    expect((await rows.rows('c')).map((r) => r['v']), containsAll([1, 2]));
  });

  test(
    'F2b: valid unterminated tombstone keeps its key erased after a put',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      await _write(
        dir,
        'c',
        utf8.encode('{"key":"a","row":{"v":1}}\n{"key":"a","erased":true}'),
      );
      final rows = FileWalRows(directoryPath: dir.path);
      await rows.put('c', 'b', {'v': 2});
      final live = await rows.rows('c');
      expect(live.map((r) => r['v']), isNot(contains(1)));
      expect(live.map((r) => r['v']), contains(2));
    },
  );

  test(
    'F3: {"key":"a","row":null} raises and does not silently remove "a"',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      await _write(
        dir,
        'c',
        utf8.encode('{"key":"a","row":{"v":1}}\n{"key":"a","row":null}\n'),
      );
      final rows = FileWalRows(directoryPath: dir.path);
      // Must raise WalCorruption (not silently drop "a").
      await expectLater(rows.rows('c'), throwsA(isA<WalCorruption>()));
    },
  );

  test('F3b: record without key does not create a "null" slot', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    await _write(dir, 'c', utf8.encode('{"row":{"v":1}}\n'));
    final rows = FileWalRows(directoryPath: dir.path);
    await expectLater(rows.rows('c'), throwsA(isA<WalCorruption>()));
  });

  test(
    'F4: invalid UTF-8 inside a JSON string raises WalCorruption on replay',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      final bytes = <int>[
        ...utf8.encode('{"key":"a","row":{"v":1}}\n'),
        ...utf8.encode('{"key":"b","row":{"v":"'),
        0xFF,
        0xFE,
        ...utf8.encode('"}}\n'),
      ];
      await _write(dir, 'c', bytes);
      final rows = FileWalRows(directoryPath: dir.path);
      await expectLater(rows.rows('c'), throwsA(isA<WalCorruption>()));
    },
  );
}
