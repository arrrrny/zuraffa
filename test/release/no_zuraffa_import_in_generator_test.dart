import 'dart:io';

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

      final importRe = RegExp(r"""import\s+['"]package:zuraffa/""");
      final offenders = <String>[];

      for (final root in generatorRoots) {
        final dir = Directory(root);
        if (!dir.existsSync()) continue;
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          // Generated parts are emitted, never hand-written; they are out of
          // scope for a hand-written-source guard.
          if (entity.path.endsWith('.zfa.dart') ||
              entity.path.endsWith('.zorphy.dart')) {
            continue;
          }
          if (importRe.hasMatch(entity.readAsStringSync())) {
            offenders.add(entity.path);
          }
        }
      }

      expect(
        offenders,
        isEmpty,
        reason:
            'these generator sources import package:zuraffa/ — the '
            'generator must depend only on zorphy + zuraffa_core + tool '
            'packages (zuraffa#2261 AC2):\n${offenders.join('\n')}',
      );
    },
  );
}
