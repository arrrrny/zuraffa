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

    test('fails when the inventory target is a regular file, not a directory (root-proof ENOTDIR fixture)', () async {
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
      // Root-proof fixture: the zuraffa_core inventory target is a regular
      // FILE, not a directory, so the pubspec under it (whose parent is this
      // regular file) is ENOTDIR for every uid. No chmod is involved, so this
      // asserts the fail-closed path under root too — unlike chmod 000, which
      // root bypasses (verified: root enters a chmod-000 directory).
      File('${devRoot.path}/zuraffa_core')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: zuraffa_core\nversion: 8.0.0-dev.44\n');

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
      expect(output, contains('zuraffa_core'), reason: output);
      final dirs = File(log).existsSync()
          ? File(log).readAsLinesSync()
          : const <String>[];
      expect(
        dirs,
        isNot(contains(Directory.current.path)),
        reason: 'dry-run fell back to the caller directory: $output',
      );
    });

    test('fails when entering zuraffa_core fails (cd guard, root-proof BASH_ENV override)', () async {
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
      // zuraffa_core is a REAL directory with its pubspec, so the inventory
      // `-d` check passes and the only remaining fail point is the failed `cd`
      // inside the publish subshell (publish_fleet.sh:682). No chmod and no
      // root skip: the cd builtin is overridden via BASH_ENV so the failure
      // binds every uid — root included — and the subshell stops instead of
      // falling through to a dry-run in the caller directory.
      File('${devRoot.path}/zuraffa_core/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: zuraffa_core\nversion: 8.0.0-dev.44\n');
      final cdGuard = File('${root.path}/cd_guard.sh')
        ..writeAsStringSync(
          'cd() { case "\$1" in */zuraffa_core) return 1 ;; '
          'esac; builtin cd "\$@"; }\n',
        );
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
          extra: {'DART_LOG': log, 'BASH_ENV': cdGuard.path},
        ),
      );
      final output = '${result.stdout}${result.stderr}';
      // The cd guard fired (not the inventory `-d` check, which passed because
      // zuraffa_core is a directory): the run stops INCOMPLETE before any dry
      // run, and dart never executed in zuraffa_core or the caller directory.
      expect(result.exitCode, isNot(0), reason: output);
      expect(output, contains('fleet publish INCOMPLETE'), reason: output);
      expect(output, isNot(contains('dry-run ok')), reason: output);
      final dirs = File(log).existsSync()
          ? File(log).readAsLinesSync()
          : const <String>[];
      expect(
        dirs,
        isNot(contains(Directory.current.path)),
        reason: 'dry-run fell back to the caller directory: $output',
      );
      expect(
        dirs,
        isNot(contains('${devRoot.path}/zuraffa_core')),
        reason: 'dart ran in zuraffa_core despite the cd guard: $output',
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
        // Note: the zuraffa_ui override assertion moved to the #2604 group
        // below — alignment must not re-add a committed override to it.
        // Assert the WHOLE line: `contains('zuraffa: ^8.0.0-dev.44')` is also
        // true for the truncated `zuraffa: ^8.0.0-dev.44-dev.40`.
        final readme = File('${devRoot.path}/zuraffa/README.md')
            .readAsStringSync();
        expect(readme, contains('zuraffa: ^8.0.0-dev.44\n'), reason: output);
        expect(readme, isNot(contains('-dev.40')), reason: output);
      },
    );
  });

  group(
    'scripts/update_fleet.sh does not write a committed override (#2604)',
    () {
      test('alignment leaves every fleet package override-free', () async {
        // Issue #2604: a normal alignment run must not re-add the xml override
        // to zuraffa_flutter (its zero-override smoke gate refuses it, #2490)
        // NOR to any other package (#2593 retired the xml override). No
        // package may carry a committed dependency_overrides afterwards.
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
        // No fleet cross-dep on zuraffa_ui, so no sibling path override is
        // generated — the assertion is about the xml policy, not stripping.
        File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
            'dependencies:\n  http: ^1.0.0\n',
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
        final ui = File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
            .readAsStringSync();
        expect(
          ui,
          isNot(contains('dependency_overrides')),
          reason:
              'alignment must not re-add a committed dependency_overrides '
              'to any package (#2604): $output',
        );
      });
    },
  );

  group(
    'scripts/update_fleet.sh does not re-add a committed override (#2604)',
    () {
      test(
        'alignment leaves a clean package free of dependency_overrides',
        () async {
          // Issue #2604: the mono-version refresh re-added the committed
          // `dependency_overrides: xml: 7.2.0` entry that #2593 removed, and
          // left an empty block in the example. A clean package (post-#2593
          // state) must stay clean — the tooling must not re-add a committed
          // override. zuraffa_ui has no fleet cross-deps, so no sibling path
          // override is generated; only the xml policy could add a section.
          final devRoot = emptyDevRoot();
          // The tool requires the core zuraffa checkout to exist under the dev
          // root; it is exempt from the override policy. zuraffa_ui is the
          // non-exempt package under test and has no fleet cross-deps, so no
          // sibling path override is generated — only the xml policy could add
          // a dependency_overrides section.
          File('${devRoot.path}/zuraffa/pubspec.yaml')
            ..createSync(recursive: true)
            ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.40\n');
          File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
            ..createSync(recursive: true)
            ..writeAsStringSync(
              'name: zuraffa_ui\nversion: 8.0.0-dev.40\n'
              'dependencies:\n  http: ^1.0.0\n',
            );

          final result = await Process.run(
            'bash',
            ['scripts/update_fleet.sh', '8.0.0-dev.44', '--no-commit'],
            workingDirectory: Directory.current.path,
            environment: childEnv(devRoot: devRoot.path),
          );
          final output = '${result.stdout}${result.stderr}';
          expect(result.exitCode, 0, reason: output);

          final pubspec = File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
              .readAsStringSync();
          expect(
            pubspec,
            isNot(contains('dependency_overrides')),
            reason:
                'alignment must not re-add a committed dependency_overrides '
                '(#2604): $output',
          );
          expect(
            pubspec,
            isNot(contains('xml:')),
            reason:
                'the xml override is the #2593 removal; the tooling must not '
                're-add it (#2604): $output',
          );
        },
      );
    },
  );

  group('update_fleet.sh commit gate (#2604)', () {
    test(
      'refuses to commit a repo with a surviving dependency_overrides',
      () async {
        // Issue #2604: the strip removes sibling path overrides but not a
        // pre-existing xml override, so the commit gate must refuse to commit
        // that repo instead of landing a red base.
        final devRoot = emptyDevRoot();

        void gitInitCommit(String path) {
          Process.runSync('git', ['init', '-q'], workingDirectory: path);
          // Persist the identity locally so the tool's own commit works (the
          // tool does not pass -c, and an unset identity aborts its commit).
          Process.runSync('git', [
            'config',
            'user.name',
            't',
          ], workingDirectory: path);
          Process.runSync('git', [
            'config',
            'user.email',
            't@t',
          ], workingDirectory: path);
          Process.runSync('git', ['add', '-A'], workingDirectory: path);
          Process.runSync('git', [
            'commit',
            '-qm',
            'base',
          ], workingDirectory: path);
        }

        File('${devRoot.path}/zuraffa/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.40\n');
        File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa_ui\nversion: 8.0.0-dev.40\n'
            'dependencies:\n  zuraffa: ^8.0.0-dev.40\n'
            'dependency_overrides:\n  xml: 7.1.0\n',
          );
        gitInitCommit('${devRoot.path}/zuraffa');
        gitInitCommit('${devRoot.path}/zuraffa_ui');

        final result = await Process.run(
          'bash',
          ['scripts/update_fleet.sh', '8.0.0-dev.44'],
          workingDirectory: Directory.current.path,
          environment: childEnv(devRoot: devRoot.path),
        );
        final output = '${result.stdout}${result.stderr}';

        // zuraffa_ui's xml override is not a sibling path, so it survives the
        // strip; the gate must refuse its commit (no new commit beyond base).
        // Inline async Process.run, stdout interpolated to a String before
        // counting — this file's analyzer reads a chained Process result as
        // dynamic, so keep it to the pattern the rest of the file uses clean.
        final uiLog = await Process.run('git', [
          'log',
          '--oneline',
        ], workingDirectory: '${devRoot.path}/zuraffa_ui');
        final uiLogOut = '${uiLog.stdout}';
        expect(
          uiLogOut.trim().split('\n').length,
          1,
          reason:
              'zuraffa_ui must not be committed with a surviving '
              'dependency_overrides (#2604 gate): $output',
        );
        expect(output, contains('#2604'), reason: output);
        expect(
          result.exitCode,
          isNot(0),
          reason:
              'apply must fail when the commit gate refuses a repo '
              '(#2605): $output',
        );
        // The gate is not over-blocking: the clean zuraffa repo still commits.
        final coreLog = await Process.run('git', [
          'log',
          '--oneline',
        ], workingDirectory: '${devRoot.path}/zuraffa');
        final coreLogOut = '${coreLog.stdout}';
        expect(
          coreLogOut.trim().split('\n').length,
          greaterThan(1),
          reason: 'zuraffa (clean) should still commit: $output',
        );
      },
    );

    test(
      'refuses to commit a repo with an oddly-spelled override (#2605)',
      () async {
        // #2605: the gate uses the shared YAML-aware key check, so a valid
        // spelling the literal grep misses (`dependency_overrides :`) is
        // still refused at the commit gate, and apply exits nonzero (#2605).
        final devRoot = emptyDevRoot();

        void gitInitCommit(String path) {
          Process.runSync('git', ['init', '-q'], workingDirectory: path);
          Process.runSync('git', [
            'config',
            'user.name',
            't',
          ], workingDirectory: path);
          Process.runSync('git', [
            'config',
            'user.email',
            't@t',
          ], workingDirectory: path);
          Process.runSync('git', ['add', '-A'], workingDirectory: path);
          Process.runSync('git', [
            'commit',
            '-qm',
            'base',
          ], workingDirectory: path);
        }

        File('${devRoot.path}/zuraffa/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.40\n');
        File('${devRoot.path}/zuraffa_ui/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa_ui\nversion: 8.0.0-dev.40\n'
            'dependencies:\n  zuraffa: ^8.0.0-dev.40\n'
            'dependency_overrides :\n  xml: 7.1.0\n',
          );
        gitInitCommit('${devRoot.path}/zuraffa');
        gitInitCommit('${devRoot.path}/zuraffa_ui');

        final result = await Process.run(
          'bash',
          ['scripts/update_fleet.sh', '8.0.0-dev.44'],
          workingDirectory: Directory.current.path,
          environment: childEnv(devRoot: devRoot.path),
        );
        final output = '${result.stdout}${result.stderr}';

        // The odd spelling survived the tool+strip (both plain-spelling
        // only) and the YAML-aware gate refused the commit.
        final uiLog = await Process.run('git', [
          'log',
          '--oneline',
        ], workingDirectory: '${devRoot.path}/zuraffa_ui');
        expect(
          '${uiLog.stdout}'.trim().split('\n').length,
          1,
          reason:
              'zuraffa_ui must not be committed with a surviving '
              'dependency_overrides (#2605 gate): $output',
        );
        expect(output, contains('#2604'), reason: output);
        expect(
          result.exitCode,
          isNot(0),
          reason:
              'apply must fail when the commit gate refuses a repo '
              '(#2605): $output',
        );
        // The gate is not over-blocking: the clean zuraffa repo still commits.
        final coreLog = await Process.run('git', [
          'log',
          '--oneline',
        ], workingDirectory: '${devRoot.path}/zuraffa');
        expect(
          '${coreLog.stdout}'.trim().split('\n').length,
          greaterThan(1),
          reason: 'zuraffa (clean) should still commit: $output',
        );
      },
    );
  });

  group('scripts/update_fleet.sh --check', () {
    late Directory devRoot;

    setUp(() => devRoot = emptyDevRoot());

    Directory repo(String name) =>
        Directory('${devRoot.path}/$name')..createSync(recursive: true);

    // A clean pubspec carries NO dependency_overrides — #2593 retired the
    // xml override and #2604 forbids re-adding it, so "clean" means
    // override-free (a committed section is drift under the new policy).
    File cleanPubspec(String path, {String? constraint}) =>
        File('$path/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa\nversion: 8.0.0-dev.44\n'
            'dependencies:\n  zuraffa: ${constraint ?? '^8.0.0-dev.44'}\n',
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

    test('exempts zuraffa itself from the committed-override ban', () async {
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

    test('exempts zuraffa_flutter from the committed-override ban', () async {
      // Issue #2490: zuraffa_flutter's zero-override consumer smoke gate
      // (tools/flutter_smoke_gate.sh) refuses ANY dependency_overrides in the
      // repo pubspec, so the fleet alignment must not require one there.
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

    test('rejects a re-added xml override on other fleet packages', () async {
      final root = repo('zuraffa_ui');
      File('${root.path}/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
          'dependencies:\n  zuraffa: ^8.0.0-dev.44\n'
          'dependency_overrides:\n  xml: 7.1.0\n',
        );

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(
        output,
        contains('committed dependency_overrides'),
        reason: output,
      );
    });

    test('rejects a committed override in an example manifest', () async {
      // #2605: the example loop only ran check_outside_overrides, so an
      // example carrying a committed override reported clean while apply's
      // commit gate refused the same manifest.
      final root = repo('zuraffa_ui');
      File('${root.path}/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
          'dependencies:\n  zuraffa: ^8.0.0-dev.44\n',
        );
      File('${root.path}/example/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: example\nversion: 0.1.0\n'
          'dependency_overrides:\n  xml: 7.1.0\n',
        );

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(
        output,
        contains('committed dependency_overrides'),
        reason: output,
      );
    });

    test(
      'rejects a committed override in a workspace member manifest',
      () async {
        // #2605: check exempted workspace members from the ban, so a member
        // carrying a committed override reported clean while apply's commit
        // gate refused the same manifest. Members live under packages/ (the
        // only subdirectories find_pkg_pubspecs scans besides zuraffa_* dirs).
        final root = repo('zuraffa_ui');
        File('${root.path}/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
            'workspace:\n  - packages/a\n',
          );
        File('${root.path}/packages/a/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'name: a\nversion: 8.0.0-dev.44\n'
            'dependencies:\n  zuraffa: ^8.0.0-dev.44\n'
            'dependency_overrides:\n  xml: 7.1.0\n',
          );

        final result = await runCheck();
        final output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, isNot(0), reason: output);
        expect(
          output,
          contains('committed dependency_overrides'),
          reason: output,
        );
      },
    );

    test('rejects a committed override spelled with a space before the '
        'colon', () async {
      // #2605: a literal `^dependency_overrides:` grep misses valid YAML
      // `dependency_overrides :`, so the ban slipped past check mode.
      final root = repo('zuraffa_ui');
      File('${root.path}/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
          'dependencies:\n  zuraffa: ^8.0.0-dev.44\n'
          'dependency_overrides :\n  xml: 7.1.0\n',
        );

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0), reason: output);
      expect(
        output,
        contains('committed dependency_overrides'),
        reason: output,
      );
    });

    test('accepts a clean non-exempt package with no overrides', () async {
      final root = repo('zuraffa_ui');
      File('${root.path}/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: zuraffa_ui\nversion: 8.0.0-dev.44\n'
          'dependencies:\n  zuraffa: ^8.0.0-dev.44\n',
        );

      final result = await runCheck();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(output, contains('check clean'), reason: output);
    });
  });

  group('no root-skip call remains in this file (#2662)', () {
    test('contains zero root-skip calls', () {
      // The needle is split so this guard cannot match its own source: the
      // file text must contain ZERO occurrences of the root-skip call. That
      // call is what hid the fail-closed path when CI runs as root (#2662);
      // a chmod'd directory skips under root, so the skip must never return.
      const needle =
          'markTest'
          'Skipped(';
      final self = File('test/release/publish_flow_scripts_test.dart');
      final occurrences = self.readAsStringSync().split(needle).length - 1;
      expect(
        occurrences,
        0,
        reason:
            'a root-skip call remains in this file ($occurrences found) — '
            'it hides the fail-closed path when CI runs as root (#2662)',
      );
    });
  });

  group('scripts/publish.sh version sed and self-host verify strict (#2645)', () {
    test('the lib/src/version.dart sed rewrites the const String line on both branches', () {
      final script = File('scripts/publish.sh').readAsStringSync();
      // Every sed that rewrites lib/src/version.dart (one per OSTYPE branch)
      // is extracted and run with the real sed against the real file. The
      // unanchored pattern `^const version = '.*'` never matches the
      // `const String version = '...'` line the generator emits, so a
      // standalone version bump would leave the constant stale and the
      // bump-drift guard would refuse the publish.
      final programs = [
        for (final m in RegExp(
          r"sed -i(?: '')? \x22(s/[^\x22]*)\x22 lib/src/version\.dart",
        ).allMatches(script))
          m.group(1)!,
      ];
      expect(
        programs,
        hasLength(2),
        reason:
            'expected one version.dart sed per OSTYPE branch in scripts/publish.sh, found ${programs.length}',
      );

      final current = RegExp(
        r"^const String version = '([^']*)';",
        multiLine: true,
      ).firstMatch(File('lib/src/version.dart').readAsStringSync())!.group(1)!;
      for (final program in programs) {
        // The script expands $VERSION inside double quotes; the test binds it.
        final concrete = program.replaceAll(r'$VERSION', '9.9.9');
        final fixture = File('${root.path}/version.dart')
          ..writeAsStringSync(File('lib/src/version.dart').readAsStringSync());
        final result = Process.runSync('sed', [concrete, fixture.path]);
        expect(
          result.exitCode,
          0,
          reason: 'sed failed on "$concrete": ${result.stderr}',
        );
        expect(
          result.stdout,
          contains("const String version = '9.9.9';"),
          reason:
              'sed program "$concrete" did not rewrite the const String version '
              'line — the pattern must be anchored to "const String version = ..." '
              'as lib/src/version.dart:11 carries it; output was: ${result.stdout}',
        );
        expect(
          result.stdout,
          isNot(contains("const String version = '$current';")),
          reason:
              'sed program "$concrete" left the old version line in place: ${result.stdout}',
        );
      }
    });

    test('self-host verify runs --strict on both the skip echo and the real call', () {
      final script = File('scripts/publish.sh').readAsStringSync();
      // The generated-output freshness gate must run strict like
      // .github/workflows/ci.yaml:106 and scripts/lockstep_release_gate.sh:349 —
      // a non-strict run misses stray extra files under lib/.
      final invocations = [
        for (final m in RegExp(
          r"scripts/zfa self-host verify([^\x22\n]*)",
        ).allMatches(script))
          m.group(1)!,
      ];
      expect(
        invocations,
        hasLength(2),
        reason:
            'expected the verify call and its skip echo in scripts/publish.sh',
      );
      for (final tail in invocations) {
        expect(
          tail,
          contains('--strict'),
          reason:
              'self-host verify invocation missing --strict: scripts/zfa self-host verify$tail',
        );
      }
    });

    test('all three scratch probes declare sdk: ^3.14.0 and no stale ^3.11.0', () {
      // The three release probe scripts generate scratch consumer/pubspec files
      // that resolve against the package; they must carry the same SDK floor
      // as pubspec.yaml (^3.14.0), not the older ^3.11.0.
      for (final path in [
        'scripts/publish.sh',
        'scripts/check_publish_order.sh',
        'scripts/lockstep_release_gate.sh',
      ]) {
        final script = File(path).readAsStringSync();
        expect(
          script,
          isNot(contains('sdk: ^3.11.0')),
          reason:
              '$path still declares the stale probe SDK sdk: ^3.11.0 (pubspec.yaml requires ^3.14.0)',
        );
        expect(
          script,
          contains('sdk: ^3.14.0'),
          reason:
              '$path scratch probe does not declare the package SDK sdk: ^3.14.0',
        );
      }
    });
  });
}
