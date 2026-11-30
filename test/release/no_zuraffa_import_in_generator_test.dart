import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

/// AC2 of zuraffa#2261 (the v8 codegen epic): the hand-written generator
/// package `zuraffa_codegen` (Layer 2) must never reach back into the
/// generated package `zuraffa` (Layer 3).
///
/// This guard lives in the `zuraffa` repo because the epic's mechanical gate
/// is "no file under `zuraffa_codegen/lib` imports `package:zuraffa/`". Until
/// `zuraffa_codegen` is populated with the relocated generators (#2261 steps
/// 2-3), this test pins the invariant on the generator sources that still
/// live in THIS repo (`lib/src/generator/**`, `lib/src/core/ast/**`,
/// `lib/src/core/builder/**`) so the dependency direction cannot silently
/// invert during the migration.
///
/// A violation means a generator source imported the runtime package — the
/// forbidden Layer 2 -> Layer 3 edge the epic bans.
void main() {
  test(
    'generator sources do not import package:zuraffa/ (forbidden Layer 2 -> 3 edge)',
    () {
      // The generator surfaces that move to zuraffa_codegen in #2261. They must
      // resolve their input contract through zuraffa_core's public API only.
      final generatorRoots = <String>[
        'lib/src/generator',
        'lib/src/core/ast',
        'lib/src/core/builder',
      ];

      final offenders = <String>[];
      final foundRoots = <String>[];
      var scannedFiles = 0;

      for (final root in generatorRoots) {
        final dir = Directory(root);
        if (!dir.existsSync()) continue;
        foundRoots.add(root);
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          // Generated parts are emitted, never hand-written; they are out of
          // scope for a hand-written-source guard.
          if (entity.path.endsWith('.zfa.dart') ||
              entity.path.endsWith('.zorphy.dart')) {
            continue;
          }
          scannedFiles++;
          if (_reachesZuraffa(entity.readAsStringSync(), entity.path)) {
            offenders.add(entity.path);
          }
        }
      }

      // Vacuous-pass guard: a release guard that goes green having scanned
      // nothing is the silent-inversion hole this slice exists to close. A
      // wrong CWD or a post-#2261 relocation that removes every root must
      // fail loudly here, not pass on an empty `offenders` list.
      expect(
        foundRoots,
        isNotEmpty,
        reason:
            'none of the declared generator roots exist '
            '($generatorRoots) — the guard would scan nothing; check the '
            'working directory or the #2261 relocation',
      );
      expect(
        scannedFiles,
        greaterThan(0),
        reason:
            'the guard scanned zero hand-written .dart files under '
            '$foundRoots — refusing to pass vacuously',
      );

      expect(
        offenders,
        isEmpty,
        reason:
            'these generator sources import or re-export package:zuraffa/ — '
            'the generator must depend only on zorphy + zuraffa_core + tool '
            'packages (zuraffa#2261 AC2):\n${offenders.join('\n')}',
      );
    },
  );
}

/// Whether [source] contains an `import` or `export` directive whose target —
/// the default URI OR any conditional (`if (dart.library.x) '...'`) alternative
/// — resolves to `package:zuraffa/`.
///
/// Uses the analyzer AST (`parseString`) rather than a source-text regex so:
///  - a conditional import cannot smuggle the dependency past the guard via an
///    alternative URI the default-URI check never inspects;
///  - a re-export (`export 'package:zuraffa/...'`) is caught, not just imports;
///  - an import-shaped string literal in ordinary code is NOT a false positive.
bool _reachesZuraffa(String source, String path) {
  final unit = parseString(
    content: source,
    path: path,
    throwIfDiagnostics: false,
  ).unit;
  for (final directive in unit.directives) {
    if (directive is ImportDirective) {
      if (_isZuraffaUri(directive.uri.stringValue)) return true;
      for (final configuration in directive.configurations) {
        if (_isZuraffaUri(configuration.uri.stringValue)) return true;
      }
    } else if (directive is ExportDirective) {
      if (_isZuraffaUri(directive.uri.stringValue)) return true;
    }
  }
  return false;
}

bool _isZuraffaUri(String? uri) =>
    uri != null && uri.startsWith('package:zuraffa/');
