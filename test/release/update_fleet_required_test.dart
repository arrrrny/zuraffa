// Findings on #2702, all in scripts/update_fleet.sh:
//
// A. `--check` skipped missing repositories and still exited 0, so the release
//    train's final gate could certify an incomplete fleet. The strict check
//    now fails when a *required* checkout (the train's stops, via
//    ZURAFFA_FLEET_REQUIRED or `--require`) is absent — while an absent
//    optional fleet checkout is still skipped (not every fleet checkout is
//    mandatory).
// B. The fixed inventory (FLEET_REPOS) omitted the published train stops
//    zuraffa_core, zuraffa_codegen and zuraffa_browser_core, so their drift
//    was never certified.
// C. check_pubspec validated only the `zuraffa` constraint, so a stale caret
//    on any other fleet dependency passed a check for a newer published line.
//
// Hermetic: fake DEV_ROOTs of pubspec-only repos, run in --check mode (pure
// shell/python — no git, dart, network or pub get).
import 'dart:io';

import 'package:test/test.dart';

const _target = '8.0.0-dev.99';

void main() {
  late Directory root;

  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('update-fleet-required-')
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  String clean(String pkg) => 'name: $pkg\nversion: $_target\n';

  String drifted(String pkg) => clean(pkg).replaceFirst(_target, '8.0.0-dev.1');

  /// Build a fake DEV_ROOT; each entry is repo directory name -> pubspec body.
  Directory buildFleet(Map<String, String> pubspecs) {
    final devRoot = Directory('${root.path}/dev')..createSync();
    pubspecs.forEach((repo, body) {
      File('${devRoot.path}/$repo/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(body);
    });
    return devRoot;
  }

  Future<ProcessResult> runCheck(
    Directory devRoot, {
    List<String> extra = const [],
    String? requiredEnv,
  }) {
    return Process.run(
      'bash',
      ['scripts/update_fleet.sh', _target, '--check', ...extra],
      workingDirectory: Directory.current.path,
      environment: {
        'PATH': Platform.environment['PATH'] ?? '/usr/local/bin:/usr/bin:/bin',
        'HOME': root.path,
        'ZURAFFA_DEV_ROOT': devRoot.path,
        if (requiredEnv != null) 'ZURAFFA_FLEET_REQUIRED': requiredEnv,
      },
    );
  }

  String out(ProcessResult r) => '${r.stdout}${r.stderr}';

  test('A: a required checkout that is missing fails the check', () async {
    final devRoot = buildFleet({'zuraffa': clean('zuraffa')});
    // zuraffa_core is a train stop but is not checked out here.
    final result = await runCheck(devRoot, requiredEnv: 'zuraffa_core');
    expect(result.exitCode, isNot(0), reason: out(result));
    expect(out(result), contains('required checkout missing'));
  });

  test(
    'A2: without a required list an absent optional checkout is skipped',
    () async {
      final devRoot = buildFleet({'zuraffa': clean('zuraffa')});
      // zuraffa_ffi is a fleet repo but not a train stop and not checked out.
      final result = await runCheck(devRoot);
      expect(result.exitCode, 0, reason: out(result));
    },
  );

  test(
    'A3: --require fails the check when a required checkout is missing',
    () async {
      final devRoot = buildFleet({'zuraffa': clean('zuraffa')});
      final result = await runCheck(
        devRoot,
        extra: ['--require', 'zuraffa_core'],
      );
      expect(result.exitCode, isNot(0), reason: out(result));
      expect(out(result), contains('required checkout missing'));
    },
  );

  test('B: the published train stops are in the structural check', () async {
    final devRoot = buildFleet({
      'zuraffa': clean('zuraffa'),
      'zuraffa_core': drifted('zuraffa_core'),
      'zuraffa_codegen': drifted('zuraffa_codegen'),
      'zuraffa_browser_core': drifted('zuraffa_browser_core'),
    });
    final result = await runCheck(devRoot);
    expect(
      result.exitCode,
      isNot(0),
      reason: 'drifted train stops must fail the check: ${out(result)}',
    );
    expect(out(result), contains('version drift: zuraffa_core'));
  });

  test(
    'C: every fleet dependency caret is checked, not only zuraffa',
    () async {
      final devRoot = buildFleet({
        'zuraffa': clean('zuraffa'),
        'zuraffa_flutter': clean('zuraffa_flutter'),
        'zuraffa_ui':
            'name: zuraffa_ui\nversion: $_target\n'
            'dependencies:\n'
            '  zuraffa: ^$_target\n'
            '  zuraffa_flutter: ^8.0.0-dev.1\n', // stale caret on another fleet dep
      });
      final result = await runCheck(devRoot);
      expect(
        result.exitCode,
        isNot(0),
        reason: 'stale fleet caret must fail the check: ${out(result)}',
      );
      expect(
        out(result),
        contains('zuraffa_flutter constraint drift in zuraffa_ui'),
      );
    },
  );
}
