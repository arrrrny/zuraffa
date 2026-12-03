import 'dart:io';

import 'package:test/test.dart';

/// The targets `mutation-scope.xml` actually lists.
///
/// `mutation_test` 1.8.1 mutates exactly these paths: a `part` file is NOT
/// pulled in by its library entry, so a library listed without its generated
/// part leaves that part entirely unswept. That is the hole this guard closes.
///
/// Deliberately broader than `scripts/check_coverage.sh`, which excludes
/// `*.g.dart` / `*.zorphy.dart` from its measurement. That exclusion is a
/// technical necessity there — a `part of` file cannot be imported, so it can
/// only be compiled through its library — and it is NOT a statement that
/// generated code is out of bounds for the kernel: in this package the
/// generated wire codecs ARE the shipped runtime (AGENTS.md rule 5: nothing is
/// emitted at runtime), and a mutator working on text can and must reach them.
/// Do not "align" the two lists.
Set<String> scopedTargets(String manifestXml) => RegExp(
  r'<file>([^<]+)</file>',
).allMatches(manifestXml).map((m) => m.group(1)!.trim()).toSet();

/// lib sources that a sweep would never mutate.
Set<String> missingFromScope({
  required Iterable<String> libFiles,
  required Set<String> scoped,
}) => libFiles.where((path) => !scoped.contains(path)).toSet();

/// Manifest entries that name nothing on disk.
Set<String> ghostTargets({
  required Set<String> scoped,
  required bool Function(String path) exists,
}) => scoped
    .where((path) => path.startsWith('zuraffa/lib/') && !exists(path))
    .toSet();

void main() {
  group(
    'mutation scope inventory (ZFA-001, arrrrrny/zuraffa#2325; unified shape from zuraffa_core PR #68)',
    () {
      test(
        'every lib/**/*.dart and oracle non-test source is a mutation-scope member',
        () {
          final libFiles = Directory('zuraffa/lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => file.path.endsWith('.dart'))
              .map((file) => file.path.replaceAll(r'\', '/'))
              .toSet();
          // Hand-authored oracle SOURCES only. A test file is never a
          // mutation target (the fleet's manifests list sources, never tests
          // — mutating a test's own assertions is circular): the oracle
          // suite's sensitivity is proven by the sweep over zuraffa/lib.
          final oracleFiles = Directory('tool/zuraffa_oracle')
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => file.path.endsWith('.dart'))
              .where((file) => !file.path.contains('/.dart_tool/'))
              .where((file) => !file.path.contains('/test/'))
              .map((file) => file.path.replaceAll(r'\', '/'))
              .toSet();
          final scoped = scopedTargets(
            File('mutation-scope.xml').readAsStringSync(),
          );

          expect(
            missingFromScope(
              libFiles: libFiles.union(oracleFiles),
              scoped: scoped,
            ),
            isEmpty,
            reason:
                'AGENTS.md: every new lib source and every hand-authored '
                'oracle source must be added to mutation-scope.xml in the PR '
                'that adds it. A file missing here is never swept, so its '
                'mutants are neither killed nor reported.',
          );
        },
      );

      test('no manifest entry is a ghost', () {
        final scoped = scopedTargets(
          File('mutation-scope.xml').readAsStringSync(),
        );
        expect(
          ghostTargets(
            scoped: scoped,
            exists: (path) => File(path).existsSync(),
          ),
          isEmpty,
          reason:
              'A target that no longer exists makes the gate pass over nothing. '
              'Delete the entry, do not leave it to rot in the manifest.',
        );
      });

      group('the guard is not vacuous', () {
        test('an unlisted lib source is flagged', () {
          expect(
            missingFromScope(
              libFiles: ['zuraffa/lib/src/a.dart', 'zuraffa/lib/src/b.dart'],
              scoped: {'zuraffa/lib/src/a.dart'},
            ),
            {'zuraffa/lib/src/b.dart'},
          );
        });

        test('a generated part is not covered by its library entry', () {
          // The exact shape of the gap this guard exists for: the library is
          // listed, the part is not, and the sweep silently skips the part.
          expect(
            missingFromScope(
              libFiles: ['zuraffa/lib/src/a.dart', 'lib/src/a.zorphy.dart'],
              scoped: {'zuraffa/lib/src/a.dart'},
            ),
            {'lib/src/a.zorphy.dart'},
          );
        });

        test('a manifest entry pointing at a deleted file is flagged', () {
          expect(
            ghostTargets(
              scoped: {
                'zuraffa/lib/src/gone.dart',
                'zuraffa/lib/src/here.dart',
              },
              exists: (path) => path == 'zuraffa/lib/src/here.dart',
            ),
            {'zuraffa/lib/src/gone.dart'},
          );
        });

        test('a cross-package entry is not ghost-checked against lib/', () {
          // Entries relative to this package may reach a sibling package; only
          // lib/ paths are verifiable from here.
          expect(
            ghostTargets(
              scoped: {'../other_pkg/lib/src/x.dart'},
              exists: (path) => false,
            ),
            isEmpty,
          );
        });
      });
    },
  );
}
