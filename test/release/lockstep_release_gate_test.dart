// Issue #2555: the parity gate is the gate that certifies the 8.0.0-dev.N
// line, and two of its claims were ungraded:
//
// 1. `--parity-from` is the gate's hermetic seam, but no test drove it: an
//    aligned line, an off-line package, a stale tag and a partial fixture all
//    went ungraded.
// 2. `zuraffa_ui_testing` is published from the `zuraffa_ui` repository
//    (`packages/zuraffa_ui_testing`) and serves on pub.dev, yet it was not in
//    the graded set at all, so the gate could report the line aligned while a
//    package the line names lagged behind.
//
// Graded black-box: the script runs against fixture rows, and the live-row
// case stubs `curl` and `git` on PATH, so no test touches pub.dev or a real
// checkout.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('lockstep-gate-2555-');
  });

  tearDown(() {
    root.deleteSync(recursive: true);
  });

  /// This checkout's version, which the gate grades the line against.
  String targetVersion() {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*(\S+)$',
      multiLine: true,
    ).firstMatch(pubspec);
    return match!.group(1)!;
  }

  /// `<package> <version> <tag>` rows, one per package, at [version].
  File rows(
    List<String> packages, {
    String? version,
    Set<String> staleTags = const {},
  }) {
    final v = version ?? targetVersion();
    final file = File('${root.path}/parity-rows.txt');
    file.writeAsStringSync(
      [
        for (final package in packages)
          '$package $v ${staleTags.contains(package) ? 'v8.0.0-dev.1' : 'v$v'}',
      ].join('\n'),
    );
    return file;
  }

  ProcessResult gate(
    List<String> args, {
    Map<String, String> environment = const {},
  }) {
    return Process.runSync('bash', [
      'scripts/lockstep_release_gate.sh',
      '--gate',
      'parity',
      ...args,
    ], environment: environment);
  }

  const line = [
    'zuraffa',
    'zuraffa_core',
    'zuraffa_codegen',
    'zuraffa_flutter',
    'zuraffa_ui',
    'zuraffa_agent',
    'zuraffa_browser_core',
    'zuraffa_ui_testing',
  ];

  test('a fully aligned line passes and grades every package', () {
    final v = targetVersion();
    final result = gate(['--parity-from', rows(line).path]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stdout, contains('lockstep parity: OK (8 packages at $v'));
  });

  test('one lagging package fails the line and is named', () {
    final v = targetVersion();
    final result = gate([
      '--parity-from',
      rows(line, version: '8.0.0-dev.1').path,
    ]);
    expect(result.exitCode, isNot(0));
    expect(result.stderr, contains('✗ zuraffa 8.0.0-dev.1 — expected $v'));
    expect(result.stderr, contains('lockstep parity: FAIL'));
  });

  test('a stale tag fails even when every version matches', () {
    final result = gate([
      '--parity-from',
      rows(line, staleTags: {'zuraffa_ui'}).path,
    ]);
    expect(result.exitCode, isNot(0));
    expect(result.stderr, contains('✗ zuraffa_ui tag v8.0.0-dev.1'));
  });

  test(
    'a fixture omitting a line package is refused, not graded as aligned',
    () {
      final result = gate([
        '--parity-from',
        rows(line.where((p) => p != 'zuraffa_ui_testing').toList()).path,
      ]);
      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('fixture omits: zuraffa_ui_testing'));
    },
  );

  test('a federated package resolves its tag from its owning repository', () {
    final v = targetVersion();
    final binPath = '${root.path}/bin';
    Directory(binPath).createSync();
    final gitLog = File('${root.path}/git.log');
    // curl answers every registry read with this checkout's line version.
    File('${binPath}/curl')
      ..writeAsStringSync('''
#!/usr/bin/env bash
printf '%s' '{"name":"x","versions":[{"version":"$v"}]}'
''')
      ..createSync();
    // git records the repository it was asked about and answers every one of
    // them with the line tag, so only the package set is under test.
    File('${binPath}/git').writeAsStringSync('''
#!/usr/bin/env bash
printf '%s\\n' "\$*" >> "\${GIT_LOG:?}"
printf 'v$v\\trefs/tags/v$v\\n'
''');

    for (final tool in ['curl', 'git']) {
      Process.runSync('chmod', ['+x', '${binPath}/$tool']);
    }

    final result = gate(
      [],
      environment: {
        'PATH': '${binPath}:${Platform.environment['PATH']}',
        'GIT_LOG': gitLog.path,
      },
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');

    final asked = gitLog.readAsLinesSync();
    expect(
      asked.where((line) => line.contains('zuraffa_ui_testing')).toList(),
      isEmpty,
      reason: 'the federated package has no repository of its own to tag',
    );
    expect(
      asked.where((line) => line.contains('arrrrny/zuraffa_ui.git')).length,
      greaterThanOrEqualTo(2),
      reason: 'zuraffa_ui and its federated zuraffa_ui_testing share one tag namespace',
    );
  });
}
