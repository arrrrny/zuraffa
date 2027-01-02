/// Regression tests for the FileWalRows segment-repair / fold-validation /
/// decoding findings raised in the review of PR #2667 (CodeRabbit):
///
///  - a valid unterminated row or explicit tombstone must survive a following
///    `put()` (`_append` truncated the newline-less tail away);
///  - a malformed record (non-Map `row`, or a missing `key`) must raise
///    [WalCorruption] instead of silently deleting or creating rows (`_fold`
///    skipped schema validation);
///  - invalid UTF-8 inside a content line must raise [WalCorruption] instead
///    of silently replacing the bytes with U+FFFD (lenient decoding).
///
/// Each test fails on the emitted facade before the fix and passes after
/// re-emitting with the fixed generator.
library;

// The row helpers below keep their base snake_case names — the camelCase
// rename was out of scope for this coverage tranche (PR #2709 review) — and
// this file-level ignore keeps `dart analyze --fatal-infos` green.
// ignore_for_file: non_constant_identifier_names

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

Directory _tmp() => Directory.systemTemp.createTempSync('fwrows_');

/// A custom key whose `toJson` emits keys in a deliberately non-sorted order
/// (`b` before `a`): the store must canonicalize the slot so `erase` finds it.
class _UnorderedKey {
  Map<String, Object?> toJson() => {'b': 2, 'a': 1};
}

Future<void> rowsPut(Directory dir, Object key, Map<String, Object?> row) =>
    FileWalRows(directoryPath: dir.path).put('c', key, row);

Future<List<Map<String, Object?>>> rowsRows(Directory dir) =>
    FileWalRows(directoryPath: dir.path).rows('c');

Future<bool> rowsErase(Directory dir, Object key) =>
    FileWalRows(directoryPath: dir.path).erase('c', key);

Future<File> _write(Directory dir, String collection, List<int> bytes) async {
  final file = File('${dir.path}/${Uri.encodeComponent(collection)}.wal');
  await file.writeAsBytes(bytes);
  return file;
}

void main() {
  test('valid unterminated row survives a following put()', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // One complete row, then a second valid row with NO trailing newline.
    await _write(dir, 'c', utf8.encode('{"key":"a","row":{"v":1}}'));
    final rows = FileWalRows(directoryPath: dir.path);
    await rows.put('c', 'b', {'v': 2});
    final live = await rows.rows('c');
    expect(
      live.map((r) => r['v']),
      containsAll([1, 2]),
      reason: 'the unterminated row for "a" must not be truncated away',
    );
  });

  test('valid unterminated tombstone keeps its key erased after a put()', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // A live row for "a", then an explicit tombstone with NO trailing newline.
    await _write(
      dir,
      'c',
      utf8.encode('{"key":"a","row":{"v":1}}\n{"key":"a","erased":true}'),
    );
    final rows = FileWalRows(directoryPath: dir.path);
    await rows.put('c', 'b', {'v': 2});
    final live = await rows.rows('c');
    expect(
      live.map((r) => r['v']),
      isNot(contains(1)),
      reason: 'the unterminated tombstone for "a" must not be truncated away',
    );
    expect(live.map((r) => r['v']), contains(2));
  });

  test('malformed record with a non-Map row raises WalCorruption', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // Live row for "a", then a record whose row is null (not a Map, not a
    // tombstone): the fixed fold must reject it instead of deleting "a".
    await _write(
      dir,
      'c',
      utf8.encode('{"key":"a","row":{"v":1}}\n{"key":"a","row":null}\n'),
    );
    final rows = FileWalRows(directoryPath: dir.path);
    await expectLater(rows.rows('c'), throwsA(isA<WalCorruption>()));
  });

  test(
    'record without a key raises WalCorruption instead of a null slot',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      await _write(dir, 'c', utf8.encode('{"row":{"v":1}}\n'));
      final rows = FileWalRows(directoryPath: dir.path);
      await expectLater(rows.rows('c'), throwsA(isA<WalCorruption>()));
    },
  );

  test('invalid UTF-8 in a content line raises WalCorruption', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // Raw invalid UTF-8 (0xFF 0xFE) inside a JSON string value, on a
    // newline-terminated line that is not the tail. The fixed reader must
    // raise WalCorruption instead of decoding it leniently to U+FFFD.
    final bytes = <int>[
      ...utf8.encode('{"key":"a","row":{"v":1}}\n'),
      ...utf8.encode('{"key":"b","row":{"v":"'),
      0xFF,
      0xFE,
      ...utf8.encode('"}}\n{"key":"c","row":{"v":3}}\n'),
    ];
    await _write(dir, 'c', bytes);
    final rows = FileWalRows(directoryPath: dir.path);
    await expectLater(rows.rows('c'), throwsA(isA<WalCorruption>()));
  });

  test(
    'multibyte characters split across chunk boundaries still decode',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      // The emoji's UTF-8 bytes must straddle the 4096-byte read chunk so the
      // incremental decoder reassembles the character across the boundary.
      // Pad so the emoji starts exactly at offset 4095 (bytes 4095-4098 cross
      // the 4096 boundary). The old padding (5000) left the emoji at ~5042,
      // entirely past the boundary, so the test never exercised reassembly.
      const prefix = '{"key":"a","row":{"v":1,"pad":"';
      final padLen = 4095 - prefix.length;
      final pad = List.filled(padLen, 'x').join();
      await _write(
        dir,
        'c',
        utf8.encode(
          '$prefix$pad","emoji":"\ud83d\ude00"}}\n'
          '{"key":"b","row":{"v":2}}\n',
        ),
      );
      final rows = FileWalRows(directoryPath: dir.path);
      final live = await rows.rows('c');
      expect(live.map((r) => r['v']), containsAll([1, 2]));
      final withEmoji = live.firstWhere((r) => r['v'] == 1);
      expect(withEmoji['emoji'], '\ud83d\ude00');
    },
  );

  test(
    'custom key with an unordered toJson persists and erases by canonical slot',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      // A custom key whose toJson emits keys in a non-sorted order; the store
      // must canonicalize the slot so a later erase() finds the live row.
      final key = _UnorderedKey();
      await rowsPut(dir, key, {'v': 1});
      final live = await rowsRows(dir);
      expect(live.map((r) => r['v']), contains(1));
      await rowsErase(dir, key);
      expect(
        (await rowsRows(dir)).map((r) => r['v']),
        isNot(contains(1)),
        reason: 'erase() must resolve the canonical slot of a custom key',
      );
    },
  );

  test('erase skips a torn multibyte tail instead of throwing Utf8Error (F1 #2744)', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // One complete row, then a trailing fragment that is a valid-record
    // prefix truncated mid-multibyte-character (no trailing newline, invalid
    // UTF-8). erase() must skip the torn tail and repair via _append instead
    // of throwing Utf8Error out of the erase path.
    final bytes = <int>[
      ...utf8.encode('{"key":"a","row":{"v":1}}\n'),
      ...utf8.encode('{"key":"b","row":{"v":"'),
      0xF0,
      0x9F, // start of an emoji, truncated mid-sequence -> invalid UTF-8 tail
    ];
    await _write(dir, 'c', bytes);
    final rows = FileWalRows(directoryPath: dir.path);
    await expectLater(
      rows.erase('c', 'a'),
      completes,
      reason: 'erase() must not throw Utf8Error on a torn multibyte tail',
    );
    final live = await rows.rows('c');
    expect(
      live.map((r) => r['v']),
      isNot(contains(1)),
      reason: 'erase("a") must find and erase the live row past the torn tail',
    );
    expect(
      live.map((r) => r['v']),
      isNot(contains(2)),
      reason: 'the torn tail must be repaired/truncated, not read as row b',
    );
  });

  test('erase skips an invalid fragment at the walk boundary instead of throwing (F1 trailing block #2744)', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // An invalid-UTF-8 fragment at offset 0 (the _walkBackwards trailing-block
    // fragment) followed by a valid row. Erasing a key that is not present
    // forces the walker to the walk boundary, where the old unguarded strict
    // decode threw Utf8Error; it must now skip the invalid fragment and
    // report not-found instead.
    final bytes = <int>[
      0xF0,
      0x9F, // truncated multibyte sequence -> invalid UTF-8 at offset 0
      ...utf8.encode('\n{"key":"a","row":{"v":1}}\n'),
    ];
    await _write(dir, 'c', bytes);
    final rows = FileWalRows(directoryPath: dir.path);
    expect(
      await rows.erase('c', 'missing'),
      isFalse,
      reason: 'erase must skip the invalid fragment and report not-found, not throw',
    );
  });

  test('erase visits a valid complete trailing record with no newline (no regression)', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    await _write(
      dir,
      'c',
      utf8.encode('{"key":"a","row":{"v":1}}\n{"key":"b","row":{"v":2}}'),
    );
    final rows = FileWalRows(directoryPath: dir.path);
    expect(
      await rows.erase('c', 'b'),
      isTrue,
      reason: 'a valid complete trailing record without a newline must still be visited',
    );
    final live = await rows.rows('c');
    expect(live.map((r) => r['v']), isNot(contains(2)));
    expect(live.map((r) => r['v']), contains(1));
  });

  test(
    'rows() recovers from a torn multibyte tail by truncating it (F1 #2763)',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      // One complete row, then a valid-record prefix truncated mid-multibyte-
      // character (no trailing newline, invalid UTF-8). The fold must treat the
      // undecodable final line as a crash-torn tail: truncate it and replay the
      // complete records instead of raising WalCorruption (F1 #2763 #9).
      final bytes = <int>[
        ...utf8.encode('{"key":"a","row":{"v":1}}\n'),
        ...utf8.encode('{"key":"b","row":{"v":"'),
        0xF0,
        0x9F,
      ];
      await _write(dir, 'c', bytes);
      final rows = FileWalRows(directoryPath: dir.path);
      final live = await rows.rows('c');
      expect(
        live.map((r) => r['v']),
        contains(1),
        reason: 'the complete row before the torn tail must survive the fold',
      );
      expect(
        live.map((r) => r['v']),
        isNot(contains(2)),
        reason: 'the torn tail must be truncated, not read as row b',
      );
    },
  );

  test('rows() raises WalCorruption on a valid-JSON but shape-invalid final line (F1 #2763)', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // One complete row, then a final line that is valid JSON and decodes but
    // has no 'key' and no trailing newline. It is a complete record that is
    // corrupt in shape, not a torn tail: the fold must raise WalCorruption
    // rather than truncate it away and report a clean log (F1 #2763 #10).
    final bytes = <int>[
      ...utf8.encode('{"key":"a","row":{"v":1}}\n'),
      ...utf8.encode('{"row":{"v":9}}'),
    ];
    await _write(dir, 'c', bytes);
    final rows = FileWalRows(directoryPath: dir.path);
    await expectLater(rows.rows('c'), throwsA(isA<WalCorruption>()));
  });
}
