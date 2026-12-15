// Issue #2405: `lib/` and `test/smoke_test.dart` are emitter output, and the
// emitter formats what it writes at `DartFormatter.latestLanguageVersion`.
// The emitted `pubspec.yaml` declares the matching `environment: sdk`
// constraint, so the plain `dart format` command every fleet repo runs parses
// the tree at the emitter's language version. This suite runs that exact
// command over the whole tree, so a re-emission that drifts away from
// `dart format` cannot land unnoticed.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final root = Directory.current.path;

  test('the emitted tree is dart format clean', () async {
    final result = await Process.run(Platform.resolvedExecutable, <String>[
      'format',
      '--output=none',
      '--set-exit-if-changed',
      'lib',
      'test',
    ]);
    expect(
      result.exitCode,
      0,
      reason: 'dart format changed files:\n${result.stdout}${result.stderr}',
    );
  });

  test('CI runs the plain format check', () {
    final workflow = File('$root/.github/workflows/ci.yaml').readAsStringSync();
    expect(
      workflow,
      contains('dart format --set-exit-if-changed lib test'),
      reason: 'the Format step must run the plain fleet command',
    );
    expect(
      workflow,
      isNot(contains('--language-version')),
      reason:
          'the emitted pubspec declares the language version the emitter '
          'formats at, so no pin is needed',
    );
  });
}
