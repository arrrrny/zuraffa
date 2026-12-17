// Issue #2471: the fleet publish flow must run on the fleet's own
// `8.0.0-dev.N` prerelease line. Two of the reported blockers are code in
// this repository:
//
// 1. scripts/update_fleet.sh (the documented bump tool) and scripts/release.sh
//    accepted only a stable `x.y.z`, so the version the whole fleet runs was
//    rejected before anything could move.
// 2. scripts/publish_fleet.sh's INVENTORY still read zuraffa_core from inside
//    the zuraffa monorepo, but the kernel is its own checkout
//    (`${DEV_ROOT}/zuraffa_core`).
//
// Graded black-box, like zfa_scripts_test.dart: each script runs against a
// throwaway fixture tree, and `dart`, `curl` and `gh` are stubs on PATH, so no
// test touches the network, pub.dev or a real checkout.
import 'dart:io';

import 'package:test/test.dart';

// Records its working directory when DART_LOG is set (publish_fleet runs one
// `dart pub publish` per package, in that package's directory), and
// materializes the bundle layout release.sh copies from on `build cli`.
// Every other call (pub get, pub publish) is a success no-op.
const _fakeDart = r'''#!/usr/bin/env bash
if [ -n "${DART_LOG:-}" ]; then printf '%s\n' "$PWD" >> "$DART_LOG"; fi
if [ "$1 $2" = "build cli" ]; then
  target=""; out=""; want_out=""
  for arg in "$@"; do
    case "$arg" in
      --target=*) target="${arg#--target=}" ;;
      -o) want_out=1; continue ;;
    esac
    if [ -n "$want_out" ]; then out="$arg"; want_out=""; fi
  done
  name="$(basename "$target" .dart)"
  mkdir -p "$out/bundle/bin"
  printf '#!/bin/sh\necho fake %s\n' "$name" > "$out/bundle/bin/$name"
  chmod +x "$out/bundle/bin/$name"
fi
exit 0
''';

// No registry, no network: an empty body reads as "version not on pub.dev".
const _fakeCurl = r'''#!/usr/bin/env bash
exit 0
''';

// Every `gh release view/create/upload` succeeds; nothing leaves the host.
const _fakeGh = r'''#!/usr/bin/env bash
exit 0
''';

void main() {
  late Directory root;
  late Directory bin;

  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('publish-flow-2471-')
          .resolveSymbolicLinksSync(),
    );
    bin = Directory('${root.path}/bin')..createSync();
    for (final entry in {
      'dart': _fakeDart,
      'curl': _fakeCurl,
      'gh': _fakeGh,
    }.entries) {
      final stub = File('${bin.path}/${entry.key}')
        ..writeAsStringSync(entry.value);
      Process.runSync('chmod', ['+x', stub.path]);
    }
  });

  tearDown(() => root.deleteSync(recursive: true));

  // The fixture fleet root: an empty directory the scripts can walk without
  // finding a real checkout.
  Directory emptyDevRoot() =>
      Directory('${root.path}/dev')..createSync(recursive: true);

  Map<String, String> childEnv({
    required String devRoot,
    Map<String, String>? extra,
  }) => {
    'PATH': '${bin.path}:/usr/bin:/bin',
    'HOME': root.path,
    'ZURAFFA_DEV_ROOT': devRoot,
    ...?extra,
  };

  group('scripts/update_fleet.sh version guard', () {
    Future<ProcessResult> runCheck(String version) => Process.run(
      'bash',
      ['scripts/update_fleet.sh', version, '--check'],
      workingDirectory: Directory.current.path,
      environment: childEnv(devRoot: emptyDevRoot().path),
    );

    for (final version in [
      '8.0.0',
      '8.0.0-dev.44',
      '8.0.0-dev.44+20261216',
      '0.0.1-alpha.1',
      '8.0.0--dev',
    ]) {
      test('accepts $version', () async {
        final result = await runCheck(version);
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, 0, reason: output);
        expect(output, contains('check clean'), reason: output);
      });
    }

    for (final version in [
      '8.0.0.1',
      'v8.0.0',
      '8.0',
      'banana',
      '8.0.0-',
      '8.0.0-dev..44',
      '8.0.0-dev.',
    ]) {
      test('rejects $version', () async {
        final result = await runCheck(version);
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, isNot(0), reason: output);
        expect(output, contains('Version must be semver'), reason: output);
      });
    }
  });

  group('scripts/release.sh version guard', () {
    late Directory checkout;

    setUp(() {
      checkout = Directory('${root.path}/release-checkout')..createSync();
      Directory('${checkout.path}/scripts/lib').createSync(recursive: true);
      File('scripts/release.sh')
          .copySync('${checkout.path}/scripts/release.sh');
      File('scripts/lib/semver.sh')
          .copySync('${checkout.path}/scripts/lib/semver.sh');
    });

    Future<ProcessResult> runRelease(String version) => Process.run(
      'bash',
      ['scripts/release.sh', version],
      workingDirectory: checkout.path,
      environment: {'PATH': '${bin.path}:/usr/bin:/bin', 'HOME': root.path},
    );

    for (final version in [
      '8.0.0',
      '8.0.0-dev.44',
      '8.0.0-dev.44+20261216',
      '8.0.0--dev',
    ]) {
      test('accepts $version', () async {
        final result = await runRelease(version);
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, 0, reason: output);
        expect(output, isNot(contains('Invalid version format')));
        expect(
          Directory('${checkout.path}/build/release_$version').existsSync(),
          isTrue,
          reason: output,
        );
      });
    }

    for (final version in [
      '8.0.0.1',
      'v8.0.0',
      '8.0',
      'banana',
      '8.0.0-',
      '8.0.0-dev..44',
      '8.0.0-dev.',
    ]) {
      test('rejects $version', () async {
        final result = await runRelease(version);
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, isNot(0), reason: output);
        expect(output, contains('Invalid version format'), reason: output);
        expect(
          Directory('${checkout.path}/build').existsSync(),
          isFalse,
          reason: 'a rejected version must not start a build: $output',
        );
      });
    }
  });

  group('scripts/publish_fleet.sh INVENTORY', () {
    test(
      'reads zuraffa_core from its own checkout, not the monorepo',
      () async {
        final devRoot = emptyDevRoot();
        // The three-layer gate lives in the codegen checkout; this test grades
        // where the kernel's pubspec is read from, not the gate.
        final sync =
            File(
                '${devRoot.path}/zuraffa_codegen/scripts/'
                'check_three_layer_version_sync.sh',
              )
              ..createSync(recursive: true)
              ..writeAsStringSync('#!/bin/sh\nexit 0\n');
        Process.runSync('chmod', ['+x', sync.path]);
        // The kernel is its own checkout.
        File('${devRoot.path}/zuraffa_core/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: zuraffa_core\nversion: 8.0.0-dev.44\n');
        // The monorepo checkout exists but no longer carries the kernel inside.
        File('${devRoot.path}/zuraffa/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.44\n');

        final log = '${root.path}/dart.log';
        final result = await Process.run(
          'bash',
          [
            'scripts/publish_fleet.sh',
            '8.0.0-dev.44',
            '--only',
            'zuraffa_core',
            '--dry-run-only',
          ],
          workingDirectory: Directory.current.path,
          environment: childEnv(
            devRoot: devRoot.path,
            extra: {'DART_LOG': log},
          ),
        );
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, 0, reason: output);
        // A stale inventory row still "works" — it silently runs the publish
        // step in whatever directory the wrong path's parent happens to be, so
        // the assertion is on the directory, not on the exit code.
        final dirs = File(log).readAsLinesSync();
        expect(dirs, isNotEmpty, reason: output);
        expect(dirs.toSet(), {
          '${devRoot.path}/zuraffa_core',
        }, reason: '$output\nran in: $dirs');
      },
    );

    test('fails when the inventory directory cannot be entered', () async {
      final devRoot = emptyDevRoot();
      final sync =
          File(
              '${devRoot.path}/zuraffa_codegen/scripts/'
              'check_three_layer_version_sync.sh',
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('#!/bin/sh\nexit 0\n');
      Process.runSync('chmod', ['+x', sync.path]);
      File('${devRoot.path}/zuraffa/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.44\n');
      // The directory EXISTS (so the `-d` diagnostic passes) but cannot be
      // entered: a failed `cd` in the publish subshell must stop the run, not
      // fall through to a dry-run in the caller's directory.
      final core = Directory('${devRoot.path}/zuraffa_core')
        ..createSync(recursive: true);
      File('${core.path}/pubspec.yaml')
          .writeAsStringSync('name: zuraffa_core\nversion: 8.0.0-dev.44\n');
      Process.runSync('chmod', ['000', core.path]);
      addTearDown(() => Process.runSync('chmod', ['755', core.path]));
      if (Process.runSync('id', ['-u']).stdout.toString().trim() == '0') {
        markTestSkipped('directory permissions do not bind root');
        return;
      }

      final log = '${root.path}/dart.log';
      final result = await Process.run(
        'bash',
        [
          'scripts/publish_fleet.sh',
          '8.0.0-dev.44',
          '--only',
          'zuraffa_core',
          '--dry-run-only',
        ],
        workingDirectory: Directory.current.path,
        environment: childEnv(devRoot: devRoot.path, extra: {'DART_LOG': log}),
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(output, isNot(contains('fleet publish complete')), reason: output);
      final dirs = File(log).existsSync()
          ? File(log).readAsLinesSync()
          : const <String>[];
      expect(
        dirs,
        isNot(contains(Directory.current.path)),
        reason: 'dry-run fell back to the caller directory: $output',
      );
    });

    test('fails loudly when the inventory checkout is missing', () async {
      final devRoot = emptyDevRoot();
      final sync =
          File(
              '${devRoot.path}/zuraffa_codegen/scripts/'
              'check_three_layer_version_sync.sh',
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('#!/bin/sh\nexit 0\n');
      Process.runSync('chmod', ['+x', sync.path]);
      File('${devRoot.path}/zuraffa/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.44\n');

      final result = await Process.run(
        'bash',
        [
          'scripts/publish_fleet.sh',
          '8.0.0-dev.44',
          '--only',
          'zuraffa_core',
          '--dry-run-only',
        ],
        workingDirectory: Directory.current.path,
        environment: childEnv(devRoot: devRoot.path),
      );
      final output = '${result.stdout}${result.stderr}';
      // The publish subshell runs in a `||` list, where errexit is off: a
      // failed `cd` must not fall through to a dry-run in the caller's dir.
      expect(result.exitCode, isNot(0), reason: output);
      expect(output, contains('does not exist'), reason: output);
      expect(output, isNot(contains('fleet publish complete')), reason: output);
    });
  });

  group('scripts/update_fleet.sh prerelease bump', () {
    test(
      'rewrites the prerelease version and constraints without truncating',
      () async {
        final devRoot = emptyDevRoot();
        File('${devRoot.path}/zuraffa/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.40\n');
        // The README install guide exercises the shell-side rewrite too: with
        // no README the old truncating sed never ran and the assertions below
        // could not tell a truncation from a clean rewrite.
        File('${devRoot.path}/zuraffa/README.md')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            '# zuraffa\n\n```yaml\ndependencies:\n'
            '  zuraffa: ^8.0.0-dev.40\n```\n',
          );
        File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa_ui\nversion: 8.0.0-dev.40\n'
            'dependencies:\n  zuraffa: ^8.0.0-dev.40\n',
          );

        final result = await Process.run(
          'bash',
          ['scripts/update_fleet.sh', '8.0.0-dev.44', '--no-commit'],
          workingDirectory: Directory.current.path,
          environment: childEnv(devRoot: devRoot.path),
        );
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, 0, reason: output);

        expect(
          File('${devRoot.path}/zuraffa/pubspec.yaml').readAsStringSync(),
          contains('version: 8.0.0-dev.44'),
          reason: output,
        );
        expect(
          File('${devRoot.path}/zuraffa_ui/pubspec.yaml').readAsStringSync(),
          contains('zuraffa: ^8.0.0-dev.44'),
          reason: output,
        );
        expect(
          File('${devRoot.path}/zuraffa/pubspec.yaml').readAsStringSync(),
          isNot(contains('xml: 7.1.0')),
          reason:
              'zuraffa is exempt from the fleet xml override policy: '
              'its pubspec.yaml is generator output',
        );
        expect(
          File('${devRoot.path}/zuraffa_ui/pubspec.yaml').readAsStringSync(),
          contains('xml: 7.1.0'),
          reason: 'every other fleet package keeps the xml override',
        );
        // Assert the WHOLE line: `contains('zuraffa: ^8.0.0-dev.44')` is also
        // true for the truncated `zuraffa: ^8.0.0-dev.44-dev.40`.
        final readme = File('${devRoot.path}/zuraffa/README.md')
            .readAsStringSync();
        expect(readme, contains('zuraffa: ^8.0.0-dev.44\n'), reason: output);
        expect(readme, isNot(contains('-dev.40')), reason: output);
      },
    );
  });

  group('scripts/update_fleet.sh xml policy exemptions', () {
    test(
      'alignment writes no xml override into zuraffa_flutter, others keep it',
      () async {
        // Issue #2490: a normal alignment run must not re-add the xml override
        // to zuraffa_flutter (its zero-override smoke gate refuses it), while
        // every other fleet package keeps the xml policy.
        final devRoot = emptyDevRoot();
        File('${devRoot.path}/zuraffa/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.44\n');
        File('${devRoot.path}/zuraffa_flutter/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa_flutter\nversion: 8.0.0-dev.44\n'
            'dependencies:\n  zuraffa: ^8.0.0-dev.44\n',
          );
        File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
            'dependencies:\n  zuraffa: ^8.0.0-dev.44\n',
          );

        final result = await Process.run(
          'bash',
          ['scripts/update_fleet.sh', '8.0.0-dev.44', '--no-commit'],
          workingDirectory: Directory.current.path,
          environment: childEnv(devRoot: devRoot.path),
        );
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, 0, reason: output);

        final flutter = File('${devRoot.path}/zuraffa_flutter/pubspec.yaml')
            .readAsStringSync();
        // The smoke gate matches the root `dependency_overrides:` KEY (a
        // comment mentioning it is fine), so assert the same shape.
        expect(
          flutter,
          isNot(matches(RegExp(r'^dependency_overrides:', multiLine: true))),
          reason: 'zuraffa_flutter must stay override-free (#2490): $output',
        );
        expect(
          File('${devRoot.path}/zuraffa_ui/pubspec.yaml').readAsStringSync(),
          contains('xml: 7.1.0'),
          reason: 'every other fleet package keeps the xml override: $output',
        );
      },
    );
  });

  group('scripts/update_fleet.sh --check', () {
    late Directory devRoot;

    setUp(() => devRoot = emptyDevRoot());

    Directory repo(String name) =>
        Directory('${devRoot.path}/$name')..createSync(recursive: true);

    File cleanPubspec(String path, {String? constraint}) =>
        File('$path/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa\nversion: 8.0.0-dev.44\n'
            'dependencies:\n  zuraffa: ${constraint ?? '^8.0.0-dev.44'}\n'
            'dependency_overrides:\n  xml: 7.1.0\n',
          );

    Future<ProcessResult> runCheck() => Process.run(
      'bash',
      ['scripts/update_fleet.sh', '8.0.0-dev.44', '--check'],
      workingDirectory: Directory.current.path,
      environment: childEnv(devRoot: devRoot.path),
    );

    test('accepts the target constraint behind Markdown delimiters', () async {
      final root = repo('zuraffa');
      cleanPubspec(root.path);
      File('${root.path}/README.md')
          .writeAsStringSync('Use `zuraffa: ^8.0.0-dev.44` here.\n');

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(output, contains('check clean'), reason: output);
    });

    test('reports a stale README constraint', () async {
      final root = repo('zuraffa');
      cleanPubspec(root.path);
      File('${root.path}/README.md')
          .writeAsStringSync('Use `zuraffa: ^8.0.0-dev.40` here.\n');

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(
        output,
        contains('stale zuraffa constraint in README'),
        reason: output,
      );
    });

    test('rejects a longer version sharing the target prefix', () async {
      final root = repo('zuraffa');
      cleanPubspec(root.path);
      File('${root.path}/README.md')
          .writeAsStringSync('zuraffa: ^8.0.0-dev.44-dev.40\n');

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(
        output,
        contains('stale zuraffa constraint in README'),
        reason: output,
      );
    });

    test('reports a zuraffa constraint drift in a pubspec', () async {
      final root = repo('zuraffa');
      cleanPubspec(root.path, constraint: '^8.0.0-dev.40');

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(output, contains('zuraffa constraint drift'), reason: output);
    });

    test('exempts zuraffa itself from the xml override policy', () async {
      final root = repo('zuraffa');
      File('${root.path}/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: zuraffa\nversion: 8.0.0-dev.44\n'
          'dependencies:\n  zuraffa: ^8.0.0-dev.44\n',
        );

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(output, contains('check clean'), reason: output);
    });

    test('exempts zuraffa_flutter from the xml override policy', () async {
      // Issue #2490: zuraffa_flutter's zero-override consumer smoke gate
      // (tools/flutter_smoke_gate.sh) refuses ANY dependency_overrides in the
      // repo pubspec, so the fleet alignment must not demand the xml policy
      // override there.
      final root = repo('zuraffa_flutter');
      File('${root.path}/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: zuraffa_flutter\nversion: 8.0.0-dev.44\n'
          'dependencies:\n  zuraffa: ^8.0.0-dev.44\n',
        );

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(output, contains('check clean'), reason: output);
    });

    test('still requires the xml override on other fleet packages', () async {
      final root = repo('zuraffa_ui');
      File('${root.path}/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
          'dependencies:\n  zuraffa: ^8.0.0-dev.44\n',
        );

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(
        output,
        contains('no dependency_overrides section (xml policy)'),
        reason: output,
      );
    });
  });
}
