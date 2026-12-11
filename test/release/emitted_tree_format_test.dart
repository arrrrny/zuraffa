// Issue #2405: `lib/` and `test/smoke_test.dart` are emitter output, and the
// emitter formats what it writes at `DartFormatter.latestLanguageVersion`.
// The emitted `pubspec.yaml` declares `sdk: ^3.11.0`, so a bare `dart format`
// parses the tree at 3.11 and rejects the emitter's own bytes. This suite runs
// the formatter at the emitter's language version over the whole tree, so a
// re-emission that drifts away from `dart format` cannot land unnoticed.
import 'dart:io';

import 'package:test/test.dart';

/// The language version `zuraffa_codegen`'s self-host emitter formats at.
///
/// Keep in step with the `Format` step in `.github/workflows/ci.yaml`.
const _formatterLanguageVersion = '3.13';

void main() {
  test('the emitted tree is dart format clean', () async {
    final result = await Process.run(Platform.resolvedExecutable, <String>[
      'format',
      '--language-version',
      _formatterLanguageVersion,
      '--output=none',
      '--set-exit-if-changed',
      'lib',
      'test',
    ]);
    expect(
      result.exitCode,
      0,
      reason:
          'dart format --language-version $_formatterLanguageVersion '
          'changed files:\n${result.stdout}${result.stderr}',
    );
  });
}
