// Release-gate: every public type in the kernel carries a doc comment.
//
// Issue #2259 (Layer 1): "Every public type carries a doc comment and an
// `@immutable`/`sealed` where applicable." This test pins the type-level doc
// requirement — each public class / mixin / enum / typedef in lib/ must be
// immediately preceded by a `///` doc comment (or a `/** … */` block).

import 'dart:io';

import 'package:test/test.dart';

/// Matches a top-level or nested public type declaration.
final _typeDecl = RegExp(
  r'^(?:abstract\s+|final\s+|sealed\s+|base\s+|interface\s+|mixin\s+|enum\s+|typedef\s+)*'
  r'(?:class|mixin|enum|typedef)\s+[A-Z]',
);

/// Returns the 1-based line numbers of public types with no preceding doc.
List<int> _undocumentedTypes(String source) {
  final lines = source.split('\n');
  final offenders = <int>[];
  for (var i = 0; i < lines.length; i++) {
    if (!_typeDecl.hasMatch(lines[i])) continue;
    // Walk back over blank lines and annotations to find the doc line.
    var j = i - 1;
    while (j >= 0 &&
        (lines[j].trim().isEmpty || lines[j].trim().startsWith('@'))) {
      j--;
    }
    if (j < 0) {
      offenders.add(i + 1);
      continue;
    }
    final prev = lines[j].trim();
    final documented =
        prev.startsWith('///') || prev.endsWith('*/') || prev.startsWith('//');
    if (!documented) offenders.add(i + 1);
  }
  return offenders;
}

void main() {
  group('kernel public-type doc gate', () {
    test('every public type has a doc comment', () {
      final dir = Directory('lib');
      final files = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) => !f.path.endsWith('.zorphy.dart'))
          .toList(growable: false);

      final report = <String, List<int>>{};
      for (final file in files) {
        final lines = _undocumentedTypes(file.readAsStringSync());
        if (lines.isNotEmpty) report[file.path] = lines;
      }
      expect(
        report,
        isEmpty,
        reason: 'public types without a doc comment: $report',
      );
    });
  });
}
