import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// TDD pairing audit for the emitted Layer 3 facade (ZFA-001,
/// arrrrrny/zuraffa#2325).
///
/// Every emitted source under `zuraffa/lib/src/**` must have a paired
/// hand-authored oracle test mirroring it under `zuraffa/test/**`:
/// `lib/src/capabilities/session_adapter.dart` pairs with
/// `test/capabilities/session_adapter_test.dart`. This is the contract that
/// makes the mutation gate's oracle suite meaningful: an emitted module with no
/// paired test is never exercised, so its mutants are neither killed nor
/// reported.
///
/// The mapping is the published gate's rule
/// (`zuraffa_codegen` `pairedTestPath`: `lib/src/a/b.dart` ->
/// `test/a/b_test.dart` — the `src/` segment is dropped), kept here as a
/// plain release test now that the mutation sweep itself is the fleet's
/// sharded `mutation_test` gate (`mutation-scope.xml` +
/// `scripts/mutation_gate.sh`), which mutates lib sources but does not audit
/// test pairing on its own.
///
/// Pairing is held on `lib/src` only: the barrel (`lib/zuraffa.dart`) is a
/// pure re-export list with no behavior of its own, and its contract is
/// pinned by every oracle test importing it.
void main() {
  /// `lib/src/a/b.dart` -> `test/a/b_test.dart`; null outside `lib/src/`.
  String? pairedTestPath(String sourcePath) {
    const prefix = 'lib/src/';
    if (!sourcePath.startsWith(prefix)) return null;
    if (!sourcePath.endsWith('.dart')) return null;
    final stem = sourcePath.substring(prefix.length, sourcePath.length - 5);
    return 'test/${stem}_test.dart';
  }

  test('every emitted zuraffa/lib/src source has a paired oracle test', () {
    final libSrc = Directory('zuraffa/lib/src');
    expect(libSrc.existsSync(), isTrue, reason: 'zuraffa/lib/src is missing');

    final unpaired = <String>[];
    for (final entity in libSrc.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final rel = p
          .relative(entity.path, from: 'zuraffa')
          .replaceAll('\\', '/');
      final paired = pairedTestPath(rel);
      if (paired == null) continue;
      if (!File(p.join('zuraffa', paired)).existsSync()) {
        unpaired.add('$rel -> zuraffa/$paired');
      }
    }

    expect(
      unpaired,
      isEmpty,
      reason:
          'emitted sources without a paired oracle test are never exercised — '
          'their mutants are neither killed nor reported:\n'
          '${unpaired.join('\n')}',
    );
  });

  test('the mapping drops src/ and is null outside lib/src', () {
    expect(
      pairedTestPath('lib/src/capabilities/session_adapter.dart'),
      'test/capabilities/session_adapter_test.dart',
    );
    expect(
      pairedTestPath('lib/src/a/b.dart'),
      'test/a/b_test.dart',
      reason: 'the src/ segment must not leak into the test path',
    );
    expect(pairedTestPath('lib/zuraffa.dart'), isNull);
    expect(pairedTestPath('lib/src/notes.txt'), isNull);
  });
}
