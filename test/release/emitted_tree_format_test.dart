// Issue #2405: `lib/` and `test/smoke_test.dart` are emitter output, and the
// emitter formats what it writes at `DartFormatter.latestLanguageVersion`.
// The emitted `pubspec.yaml` declares `sdk: ^3.11.0`, so a bare `dart format`
// parses the tree at 3.11 and rejects the emitter's own bytes. This suite runs
// the formatter at the emitter's language version over the whole tree, so a
// re-emission that drifts away from `dart format` cannot land unnoticed.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final root = Directory.current.path;

  /// The language version `zuraffa_codegen`'s self-host emitter formats at.
  ///
  /// It is read from `tool/format_language_version` — the single source of
  /// truth the `Format` step in `.github/workflows/ci.yaml` reads too, so the
  /// two cannot drift apart.
  String formatterLanguageVersion() =>
      File('$root/tool/format_language_version').readAsStringSync().trim();

  test('the emitted tree is dart format clean', () async {
    final languageVersion = formatterLanguageVersion();
    final result = await Process.run(Platform.resolvedExecutable, <String>[
      'format',
      '--language-version',
      languageVersion,
      '--output=none',
      '--set-exit-if-changed',
      'lib',
      'test',
    ]);
    expect(
      result.exitCode,
      0,
      reason:
          'dart format --language-version $languageVersion '
          'changed files:\n${result.stdout}${result.stderr}',
    );
  });

  test('CI formats at the shared language version', () {
    final workflow = File('$root/.github/workflows/ci.yaml').readAsStringSync();
    expect(
      workflow,
      contains('tool/format_language_version'),
      reason: 'the Format step must read the shared language version',
    );
    expect(
      workflow,
      isNot(contains('--language-version 3')),
      reason: 'the Format step must not hardcode a language version',
    );
  });
}
