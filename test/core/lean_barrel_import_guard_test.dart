// Issue #2169 (ZFA-019) — lean core barrel import guard (#1661).
//
// The v8 deletion removed `lib/src/plugins/tdd/**` and relocated the shared
// evidence services. This guard pins the public barrel (`lib/zuraffa.dart`)
// to that reality: every `export`/`import` it names MUST resolve to a file
// that exists on disk, and no source under `lib/` may still reference the
// deleted `plugins/tdd` surface. A dangling barrel line is exactly how a
// deletion ships a broken package, so it fails the default lane here.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

String _repoRoot(String from) {
  var dir = Directory(from).absolute.path;
  while (!File(p.join(dir, 'pubspec.yaml')).existsSync()) {
    final parent = p.dirname(dir);
    if (parent == dir) {
      throw StateError('repo root with pubspec.yaml not found above $from');
    }
    dir = parent;
  }
  return dir;
}

/// The relative `export`/`import` URIs a barrel file names (package: and
/// dart: URIs are not file paths and are skipped).
Iterable<String> _relativeUris(String source) {
  final re = RegExp(r"""(?:export|import)\s+['"]([^'"]+)['"]""");
  return re
      .allMatches(source)
      .map((m) => m.group(1)!)
      .where((u) => !u.startsWith('package:') && !u.startsWith('dart:'));
}

void main() {
  final root = _repoRoot(Directory.current.path);

  group('lean core barrel (#1661 / #2169)', () {
    test('every relative export/import in lib/zuraffa.dart resolves', () {
      final barrel = File(p.join(root, 'lib', 'zuraffa.dart'));
      expect(barrel.existsSync(), isTrue, reason: 'public barrel missing');

      final missing = <String>[];
      for (final uri in _relativeUris(barrel.readAsStringSync())) {
        final target = p.join(root, 'lib', uri);
        if (!File(target).existsSync()) missing.add(uri);
      }
      expect(
        missing,
        isEmpty,
        reason:
            'lib/zuraffa.dart names files that do not exist (dangling '
            'barrel after the plugins/tdd deletion):\n${missing.join('\n')}',
      );
    });

    test('no lib/ source references the deleted plugins/tdd surface', () {
      final offenders = <String>[];
      for (final entity in Directory(
        p.join(root, 'lib'),
      ).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final content = entity.readAsStringSync();
        if (content.contains("plugins/tdd/") ||
            content.contains("plugins/tdd'")) {
          offenders.add(p.relative(entity.path, from: root));
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'issue #2169 deleted lib/src/plugins/tdd — these files still '
            'reference it:\n${offenders.join('\n')}',
      );
    });
  });
}
