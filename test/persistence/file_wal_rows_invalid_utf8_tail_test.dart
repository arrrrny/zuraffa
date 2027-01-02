/// Regression tests for the invalid-UTF-8 tail crash raised in the review of
/// PR #2739 (zuraffa-review[bot], inline on persistent_rows.dart:500-522):
///
/// The new tail block in `_walkBackwards` decodes the final pending line with
/// `utf8.decode(..., allowMalformed: false)` and no try/catch, so an
/// invalid-UTF-8 newline-less line (or a whole file that is newline-less and
/// invalid) makes `erase()` throw an uncaught `FormatException` instead of
/// skipping the line — contradicting the block's "skip so _append repairs
/// (#403)" comment and the #192/#418 leniency, and regressing the pre-change
/// lenient tail.
///
/// Each test fails on the PR head (throws `FormatException`) and passes after
/// the tail block treats an undecodable final line as incomplete and skips it.
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

Directory _tmp() => Directory.systemTemp.createTempSync('fwrows_utf8_');

Future<void> _write(Directory dir, String collection, List<int> bytes) async {
  final file = File('${dir.path}/${Uri.encodeComponent(collection)}.wal');
  await file.writeAsBytes(bytes);
}

void main() {
  test('erase does not throw on a newline-less invalid-UTF-8 tail', () async {
    final dir = _tmp();
    addTearDown(() => dir.deleteSync(recursive: true));
    // A complete row, then a newline-less invalid-UTF-8 tail. The tail block
    // strict-decodes the final pending line; it must skip it instead of
    // throwing, and still report the absent key as not live.
    await _write(dir, 'c', [
      ...utf8.encode('{"key":"a","row":{"v":1}}\n'),
      0xFF,
      0xFE,
      0xFD,
    ]);
    final rows = FileWalRows(directoryPath: dir.path);
    expect(
      await rows.erase('c', 'absent'),
      isFalse,
      reason: 'erase must skip the invalid tail and return false, not throw',
    );
  });

  test(
    'erase does not throw when the whole file is newline-less invalid UTF-8',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      await _write(dir, 'c', [0xFF, 0xFE, 0xFD]);
      final rows = FileWalRows(directoryPath: dir.path);
      expect(
        await rows.erase('c', 'absent'),
        isFalse,
        reason: 'a newline-less invalid whole file must be skipped, not thrown',
      );
    },
  );

  test(
    'erase does not throw when an invalid-UTF-8 line precedes a valid tail',
    () async {
      final dir = _tmp();
      addTearDown(() => dir.deleteSync(recursive: true));
      // Invalid first line (terminated), then a valid row. The invalid line is
      // visited leniently; the valid tail is complete. erase must not throw and
      // must still see the valid row as erasable by key.
      await _write(dir, 'c', [
        0xFF,
        0xFE,
        ...utf8.encode('\n{"key":"a","row":{"v":1}}\n'),
      ]);
      final rows = FileWalRows(directoryPath: dir.path);
      expect(
        await rows.erase('c', 'absent'),
        isFalse,
        reason: 'erase must skip the invalid line and not throw',
      );
    },
  );
}
