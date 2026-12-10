// Issue #2394: the version-constraint adapter of scripts/local_ci.sh.
//
// The adapter runs the published zuraffa_ci engine when no sibling checkout
// exists, and re-activates it when the already-activated version does not
// satisfy $ZURAFFA_CI_VERSION. That decision is graded here black-box: a fake
// `dart` on PATH records every pub call, so the script runs end to end without
// touching the real global activation state.
//
// Two review findings on PR #2392 are pinned:
//   * a prerelease sorts BELOW its stable version (0.2.0-dev.1 does not
//     satisfy ^0.2.0), and
//   * $ZURAFFA_CI_VERSION is a Pub constraint (>=0.2.0 <0.3.0), not always a
//     caret string, and must never reach arithmetic parsing as ">=0".
import 'dart:io';

import 'package:test/test.dart';

const _fakeDart = r'''#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DART_LOG"
case "$1 $2 $3" in
  "pub global list") echo "zuraffa_ci ${FAKE_ACTIVATED:-0.2.0}" ;;
  "pub global activate") ;;
  "pub global run") echo "RAN" ;;
esac
exit 0
''';

void main() {
  late Directory root;
  late File dartLog;
  late String path;

  setUp(() {
    root = Directory.systemTemp.createTempSync('local-ci-version-2394-');
    final bin = Directory('${root.path}/bin')..createSync();
    final dart = File('${bin.path}/dart')..writeAsStringSync(_fakeDart);
    Process.runSync('chmod', ['+x', dart.path]);
    dartLog = File('${root.path}/dart.log');
    path = '${bin.path}:${Platform.environment['PATH']}';
    // The adapter under test lives in its own work tree so the sibling
    // ../zuraffa_ci lookup stays under this fixture's control.
    final scripts = Directory('${root.path}/work/scripts')
      ..createSync(recursive: true);
    File('scripts/local_ci.sh').copySync('${scripts.path}/local_ci.sh');
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<ProcessResult> runScript({
    required String constraint,
    required String activated,
  }) {
    return Process.run(
      'bash',
      ['scripts/local_ci.sh'],
      workingDirectory: '${root.path}/work',
      environment: {
        'PATH': path,
        'ZURAFFA_CI_PACKAGE': '',
        'ZURAFFA_CI_VERSION': constraint,
        'FAKE_ACTIVATED': activated,
        'DART_LOG': dartLog.path,
      },
    );
  }

  bool activated() =>
      dartLog.existsSync() &&
      dartLog.readAsLinesSync().any((c) => c.startsWith('pub global activate'));

  String output(ProcessResult r) => '${r.stdout}${r.stderr}';

  group('caret constraint', () {
    test('stable 0.2.0 satisfies ^0.2.0 without re-activation', () async {
      final result = await runScript(constraint: '^0.2.0', activated: '0.2.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('0.2.5 satisfies ^0.2.0 without re-activation', () async {
      final result = await runScript(constraint: '^0.2.0', activated: '0.2.5');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('a prerelease does NOT satisfy ^0.2.0 and re-activates', () async {
      final result = await runScript(
        constraint: '^0.2.0',
        activated: '0.2.0-dev.1',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test('0.3.0 does not satisfy ^0.2.0 and re-activates', () async {
      final result = await runScript(constraint: '^0.2.0', activated: '0.3.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test('a prerelease of the upper bound does NOT satisfy ^0.2.0', () async {
      final result = await runScript(
        constraint: '^0.2.0',
        activated: '0.3.0-dev.1',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });
  });

  group('range constraint', () {
    test('>=0.2.0 <0.3.0 accepts 0.2.0 (no arithmetic parsing)', () async {
      final result = await runScript(
        constraint: '>=0.2.0 <0.3.0',
        activated: '0.2.0',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
      expect(output(result), isNot(contains('syntax error')));
    });

    test('>=0.2.0 <0.3.0 rejects 0.3.0 and re-activates', () async {
      final result = await runScript(
        constraint: '>=0.2.0 <0.3.0',
        activated: '0.3.0',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test(
      'whitespace after an operator: >= 0.2.0 < 0.3.0 accepts 0.2.5',
      () async {
        final result = await runScript(
          constraint: '>= 0.2.0 < 0.3.0',
          activated: '0.2.5',
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isFalse);
      },
    );

    test('>=0.2.0 <0.3.0 rejects the upper bound prerelease', () async {
      final result = await runScript(
        constraint: '>=0.2.0 <0.3.0',
        activated: '0.3.0-dev.1',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });
  });

  group('other constraint forms', () {
    test('any accepts the activated version', () async {
      final result = await runScript(constraint: 'any', activated: '9.9.9');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('an exact version accepts itself', () async {
      final result = await runScript(constraint: '0.2.0', activated: '0.2.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('>0.2.0 rejects 0.2.0 and re-activates', () async {
      final result = await runScript(constraint: '>0.2.0', activated: '0.2.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test('<=0.2.5 accepts 0.2.5 (inclusive max)', () async {
      final result = await runScript(constraint: '<=0.2.5', activated: '0.2.5');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('a union accepts a version from its second alternative', () async {
      final result = await runScript(
        constraint: '^1.0.0 || ^2.0.0',
        activated: '2.3.4',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });
  });
}
