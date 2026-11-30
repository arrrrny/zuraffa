// Release-gate: the kernel has zero untyped `catch (e)` clauses.
//
// Issue #2259 (Layer 1) requires zero `catch (e)` without a typed `on`
// clause. Every catch in the kernel must be `on <Type> catch (...)` so the
// caught type is explicit. This test scans the kernel's lib/ sources and
// fails on any bare `catch (` that is not preceded by an `on <Type>` on the
// same logical clause.
//
// A `catch` is "typed" when its line (or the line it closes) carries an
// `on <Type>` before the `catch`. We approximate by requiring the `catch`
// keyword to be on a line that also contains `on `, OR the preceding
// non-empty line to end with an `on <Type>` clause.

import 'dart:io';

import 'package:test/test.dart';

/// Returns the line numbers of every untyped `catch (` in [source].
List<int> _untypedCatchLines(String source) {
  final lines = source.split('\n');
  final offenders = <int>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();
    if (trimmed.startsWith('//')) continue; // doc/comment mention
    final catchMatch = RegExp(r'\bcatch\s*\(').firstMatch(line);
    if (catchMatch == null) continue;
    // Typed if `on <Type>` appears on the same line before `catch`.
    final onBefore = RegExp(
      r'\bon\s+[A-Za-z_$][\w$<>?, ]*\s*$',
    ).hasMatch(line.substring(0, catchMatch.start));
    final sameLineOn = RegExp(r'\bon\s+[A-Za-z_$]').hasMatch(line);
    if (onBefore || sameLineOn) continue;
    // Typed if the previous non-empty, non-comment line ends with `on <Type>`.
    var j = i - 1;
    while (j >= 0 &&
        (lines[j].trim().isEmpty || lines[j].trim().startsWith('//'))) {
      j--;
    }
    if (j >= 0 &&
        RegExp(r'\bon\s+[A-Za-z_$][\w$<>?, ]*$').hasMatch(lines[j].trim())) {
      continue;
    }
    offenders.add(i + 1);
  }
  return offenders;
}

void main() {
  group('kernel zero-untyped-catch gate', () {
    test('no lib/ source has an untyped catch (e)', () {
      final dir = Directory('lib');
      final files = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) => !f.path.endsWith('.zorphy.dart'))
          .toList(growable: false);

      final report = <String, List<int>>{};
      for (final file in files) {
        final lines = _untypedCatchLines(file.readAsStringSync());
        if (lines.isNotEmpty) {
          report[file.path] = lines;
        }
      }
      expect(report, isEmpty, reason: 'untyped catch clauses found: $report');
    });
  });
}
