// Paired test for `lib/src/persistence/persistent_rows.dart` (ZFA-003, issue
// #2327): the durable rows seam and its `dart:io` driver.
//
// `FileWalRows` is append-only: every write appends one JSON record to
// `<directory>/<collection>.wal`, a replay folds that log (last record per key
// wins, an `erased` record removes the key), and `compact` rewrites the segment
// as the live rows alone. The key is persisted as its JSON value, so `1` and
// `'1'` are distinct rows — the property `ZfaStore` principal keys depend on.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

void main() {
  late Directory root;
  late FileWalRows rows;

  setUp(() {
    root = Directory.systemTemp.createTempSync('zfa-persistent-rows-');
    rows = FileWalRows(directoryPath: '${root.path}/store');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  File segment(String collection) {
    return File('${root.path}/store/$collection.wal');
  }

  List<String> records(String collection) {
    return segment(
      collection,
    ).readAsLinesSync().where((line) => line.isNotEmpty).toList();
  }

  group('put and rows', () {
    test('answers nothing for a collection that was never written', () async {
      expect(await rows.rows('Product'), isEmpty);
      expect(Directory('${root.path}/store').existsSync(), isFalse);
    });

    test('round-trips a row through the segment', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1', 'n': 1});

      expect(await rows.rows('Product'), <Map<String, Object?>>[
        <String, Object?>{'id': 'p1', 'n': 1},
      ]);
    });

    test('creates the directory on the first write', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});

      expect(Directory('${root.path}/store').existsSync(), isTrue);
      expect(segment('Product').existsSync(), isTrue);
    });

    test('answers an unmodifiable list of rows', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});

      final persisted = await rows.rows('Product');
      expect(
        () => persisted.add(<String, Object?>{'id': 'p2'}),
        throwsUnsupportedError,
      );
    });

    test('keeps one segment per collection', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      await rows.put('Order', 'o1', <String, Object?>{'id': 'o1'});

      expect(segment('Product').existsSync(), isTrue);
      expect(segment('Order').existsSync(), isTrue);
      expect(await rows.rows('Product'), hasLength(1));
      expect(await rows.rows('Order'), hasLength(1));
    });

    test('replays the last record per key', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1', 'n': 1});
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1', 'n': 2});
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1', 'n': 3});

      expect(await rows.rows('Product'), <Map<String, Object?>>[
        <String, Object?>{'id': 'p1', 'n': 3},
      ]);
    });

    test('keeps the keys ZfaStore considers distinct distinct', () async {
      await rows.put('Product', 1, <String, Object?>{'kind': 'int'});
      await rows.put('Product', '1', <String, Object?>{'kind': 'string'});

      expect(await rows.rows('Product'), <Map<String, Object?>>[
        <String, Object?>{'kind': 'int'},
        <String, Object?>{'kind': 'string'},
      ]);

      expect(await rows.erase('Product', 1), isTrue);
      expect(await rows.rows('Product'), <Map<String, Object?>>[
        <String, Object?>{'kind': 'string'},
      ]);
    });

    test('keeps every record on one line, even after a hand-truncated '
        'newline', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      // A segment whose last record lost its newline must not swallow the
      // record that follows it.
      final truncated = segment('Product').readAsStringSync().trimRight();
      segment('Product').writeAsStringSync(truncated);

      await rows.put('Product', 'p2', <String, Object?>{'id': 'p2'});

      expect(await rows.rows('Product'), hasLength(2));
      expect(records('Product'), hasLength(2));
    });

    test('does not open a second record on a segment that ends with a '
        'newline', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      await rows.put('Product', 'p2', <String, Object?>{'id': 'p2'});

      final raw = segment('Product').readAsStringSync();
      expect(raw.endsWith('\n'), isTrue);
      // One record per line: a record appended to a segment that already ends
      // with a newline must not be preceded by a second one, so no blank line
      // ever lands in the log.
      expect(raw.contains('\n\n'), isFalse);
      expect(raw.split('\n').where((line) => line.isEmpty).length, 1);
      expect(records('Product'), hasLength(2));
    });
  });

  group('replay robustness', () {
    test('skips a record that is not JSON', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      segment(
        'Product',
      ).writeAsStringSync('{not-json}\n', mode: FileMode.append);

      expect(await rows.rows('Product'), hasLength(1));
    });

    test('skips a record that is JSON but not a row map', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      segment('Product').writeAsStringSync('[1,2,3]\n', mode: FileMode.append);

      expect(await rows.rows('Product'), hasLength(1));
    });

    test('skips an empty line', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      segment('Product').writeAsStringSync('\n', mode: FileMode.append);

      expect(await rows.rows('Product'), <Map<String, Object?>>[
        <String, Object?>{'id': 'p1'},
      ]);
    });

    test('applies an erased record as a removal', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      await rows.put('Product', 'p2', <String, Object?>{'id': 'p2'});
      await rows.erase('Product', 'p1');

      expect(await rows.rows('Product'), <Map<String, Object?>>[
        <String, Object?>{'id': 'p2'},
      ]);
    });
  });

  group('erase', () {
    test(
      'answers false and appends nothing for a key that is not stored',
      () async {
        await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
        final before = records('Product').length;

        expect(await rows.erase('Product', 'absent'), isFalse);
        expect(records('Product'), hasLength(before));
      },
    );

    test('answers false for a collection that was never written', () async {
      expect(await rows.erase('Product', 'p1'), isFalse);
      expect(segment('Product').existsSync(), isFalse);
    });

    test('answers true and tombstones a stored key', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});

      expect(await rows.erase('Product', 'p1'), isTrue);
      expect(await rows.rows('Product'), isEmpty);
      expect(records('Product'), hasLength(2));
    });
  });

  group('compact', () {
    test('does nothing for a collection that was never written', () async {
      await rows.compact('Product');

      expect(segment('Product').existsSync(), isFalse);
    });

    test('rewrites the segment as one record per live key', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1', 'n': 1});
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1', 'n': 2});
      await rows.put('Product', 'p2', <String, Object?>{'id': 'p2'});
      await rows.erase('Product', 'p2');
      expect(records('Product'), hasLength(4));

      await rows.compact('Product');

      expect(records('Product'), hasLength(1));
      expect(jsonDecode(records('Product').single), <String, Object?>{
        'key': 'p1',
        'row': <String, Object?>{'id': 'p1', 'n': 2},
      });
      expect(await rows.rows('Product'), <Map<String, Object?>>[
        <String, Object?>{'id': 'p1', 'n': 2},
      ]);
    });

    test('leaves an empty segment when no key is live', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
      await rows.erase('Product', 'p1');

      await rows.compact('Product');

      expect(segment('Product').readAsStringSync(), isEmpty);
      expect(await rows.rows('Product'), isEmpty);
    });

    test(
      'drops a record that is not JSON and one that is not a row map',
      () async {
        await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});
        segment(
          'Product',
        ).writeAsStringSync('{not-json}\n[1,2,3]\n', mode: FileMode.append);

        await rows.compact('Product');

        expect(records('Product'), hasLength(1));
        expect(await rows.rows('Product'), hasLength(1));
      },
    );

    test('leaves no scratch file behind', () async {
      await rows.put('Product', 'p1', <String, Object?>{'id': 'p1'});

      await rows.compact('Product');

      expect(File('${segment('Product').path}.tmp').existsSync(), isFalse);
    });
  });
}
