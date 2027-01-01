import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/src/persistence/persistent_rows.dart';

/// The dev.72/generated persistent_rows.dart truncates a crash-torn tail that
/// is a COMPLETE record missing only its final newline (data loss) and treats
/// a valid-JSON non-record line as a silent deletion instead of raising
/// WalCorruption. These assert the correct (strict/repair) behavior, which
/// fails on the current generated code — reproducing #2693's regressions.
void main() {
  group('2693 regression reproduction on current generated persistent_rows.dart', () {
    test('complete record missing only its final newline must not be dropped', () async {
      final dir = await Directory.systemTemp.createTemp('repro2693-');
      addTearDown(() => dir.delete(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);
      await rows.put('c', 'k1', {'v': 1});

      // Crash after the JSON payload, before the trailing newline: the tail is
      // a complete record missing only its final newline.
      final seg = File('${dir.path}/c.wal');
      var content = await seg.readAsString();
      expect(content.endsWith('\n'), isTrue, reason: 'seed wrote a newline');
      await seg.writeAsString(
        content.substring(0, content.length - 1),
        flush: true,
      );

      // Next append must REPAIR the torn tail (old strict behavior) not
      // TRUNCATE it (dev.72 drops the still-valid record).
      await rows.put('c', 'k2', {'v': 2});
      final after = await seg.readAsString();
      expect(
        after.contains('"k1"'),
        isTrue,
        reason:
            'complete record missing only its final newline must survive '
            'the next append (dev.72 truncates it -> data loss)',
      );
    });

    test(
      'a valid-JSON non-record line must raise WalCorruption, not delete',
      () async {
        final dir = await Directory.systemTemp.createTemp('repro2693-');
        addTearDown(() => dir.delete(recursive: true));
        final rows = FileWalRows(directoryPath: dir.path);
        await rows.put('c', 'ghost', {'v': 1});

        // Valid JSON but not a valid record: row is a String (not a Map, not an
        // explicit tombstone). Correct behavior raises WalCorruption; dev.72
        // treats it as a deletion and silently drops the row.
        final seg = File('${dir.path}/c.wal');
        await seg.writeAsString(
          '{"key":"ghost","row":"corrupt"}\n',
          mode: FileMode.append,
        );

        await expectLater(
          rows.rows('c'),
          throwsA(isA<WalCorruption>()),
          reason:
              'corrupt non-record line must raise WalCorruption '
              '(dev.72 silently deletes the row instead)',
        );
      },
    );
  });
}
