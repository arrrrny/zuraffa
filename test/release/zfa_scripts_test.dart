// Issue #2428: the zfa CLI is owned by zuraffa_codegen, not this repository.
// scripts/rebuild.sh and scripts/zfa must therefore build from the
// zuraffa_codegen checkout instead of this repo's retired bin/.
//
// Graded black-box: a fake `dart` on PATH records every call (argument list +
// working directory), and a fake zuraffa_codegen checkout provides the
// bin/zfa.dart entrypoint. Only `dart` is stubbed: PATH keeps the host's
// /usr/bin:/bin because the scripts (and the fixtures themselves) still use
// host coreutils, git and perl. Like local_ci_version_constraint_test.dart,
// the scripts run end to end without touching real toolchain or install state.
import 'dart:io';

import 'package:test/test.dart';

// `dart pub get` succeeds; `dart build cli --target=<t> -o <out>` fails when
// <t> is missing and otherwise writes an executable bundle at
// <out>/bundle/bin/zfa; `dart compile exe <t> --output <out>` does the same
// for a plain executable.
const _fakeDart = r'''#!/usr/bin/env bash
printf '%s :: %s\n' "$PWD" "$*" >> "$DART_LOG"
case "$1 $2" in
  "pub get")
    exit 0 ;;
  "build cli")
    target=""; out=""; want_out=""
    for arg in "$@"; do
      case "$arg" in
        --target=*) target="${arg#--target=}" ;;
        -o) want_out=1; continue ;;
      esac
      if [ -n "$want_out" ]; then out="$arg"; want_out=""; fi
    done
    if [ ! -f "$target" ]; then
      printf '"%s" file not found.\n' "$PWD/$target" >&2
      exit 1
    fi
    mkdir -p "$out/bundle/bin"
    printf '#!/bin/sh\necho "zfa fake 1.0.0"\n' > "$out/bundle/bin/zfa"
    chmod +x "$out/bundle/bin/zfa"
    exit 0 ;;
  "compile exe")
    target=""; out=""; want_out=""
    shift 2
    for arg in "$@"; do
      case "$arg" in
        --output) want_out=1; continue ;;
        --packages=*) continue ;;
      esac
      if [ -n "$want_out" ]; then out="$arg"; want_out=""; continue; fi
      if [ -z "$target" ]; then target="$arg"; fi
    done
    if [ ! -f "$target" ]; then
      printf '"%s" file not found.\n' "$target" >&2
      exit 1
    fi
    mkdir -p "$(dirname "$out")"
    printf '#!/bin/sh\necho "zfa fake 1.0.0"\n' > "$out"
    chmod +x "$out"
    exit 0 ;;
esac
exit 0
''';

void main() {
  late Directory root;
  late Directory zuraffa;
  late Directory codegen;
  late File dartLog;
  late String path;

  // A checkout that carries everything the scripts probe for: the CLI
  // entrypoint, the pubspec pair and a resolved package config.
  Directory makeCodegen(String dirPath) {
    final dir = Directory(dirPath)..createSync(recursive: true);
    Directory('${dir.path}/bin').createSync();
    File('${dir.path}/bin/zfa.dart').writeAsStringSync('void main() {}\n');
    File('${dir.path}/pubspec.yaml')
        .writeAsStringSync('name: zuraffa_codegen\n');
    Directory('${dir.path}/.dart_tool').createSync();
    File('${dir.path}/.dart_tool/package_config.json')
        .writeAsStringSync('{"packages": []}\n');
    return dir;
  }

  // Checked git: a fixture command that fails (e.g. a globally enforced
  // commit signing policy with no signing support) must fail the test where
  // it happens, not surface later as a missing marker.
  ProcessResult runGit(Directory dir, List<String> args) {
    final result = Process.runSync('git', args, workingDirectory: dir.path);
    if (result.exitCode != 0) {
      throw StateError(
        'git ${args.join(' ')} failed (${result.exitCode}): '
        '${result.stderr}',
      );
    }
    return result;
  }

  void gitInit(Directory dir) {
    runGit(dir, ['init', '-q']);
    runGit(dir, ['add', '-A']);
    runGit(dir, [
      '-c',
      'commit.gpgsign=false',
      '-c',
      'user.email=fixture@example.com',
      '-c',
      'user.name=fixture',
      'commit',
      '-qm',
      'init',
    ]);
  }

  String gitHead(Directory dir) =>
      (runGit(dir, ['rev-parse', 'HEAD']).stdout as String).trim();

  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('zfa-scripts-2428-')
          .resolveSymbolicLinksSync(),
    );
    zuraffa = Directory('${root.path}/zuraffa')..createSync();
    Directory('${zuraffa.path}/scripts').createSync();
    File('scripts/rebuild.sh').copySync('${zuraffa.path}/scripts/rebuild.sh');
    File('scripts/zfa').copySync('${zuraffa.path}/scripts/zfa');
    File('${zuraffa.path}/pubspec.yaml').writeAsStringSync('name: zuraffa\n');
    gitInit(zuraffa);

    codegen = makeCodegen('${root.path}/zuraffa_codegen');
    gitInit(codegen);

    final bin = Directory('${root.path}/bin')..createSync();
    final dart = File('${bin.path}/dart')..writeAsStringSync(_fakeDart);
    Process.runSync('chmod', ['+x', dart.path]);
    dartLog = File('${root.path}/dart.log');
    path = '${bin.path}:/usr/bin:/bin';
  });

  tearDown(() => root.deleteSync(recursive: true));

  List<String> calls() =>
      dartLog.existsSync() ? dartLog.readAsLinesSync() : const [];

  // Child environment for both scripts. ZURAFFA_CODEGEN_ROOT and
  // ZFA_NO_REBUILD are neutralized because Process.run inherits the parent
  // environment by default: a developer's exported override would otherwise
  // select a real checkout instead of the fixture.
  Map<String, String> childEnv({Map<String, String>? env}) => {
    'PATH': path,
    'HOME': '${root.path}/home',
    'DART_LOG': dartLog.path,
    'ZURAFFA_CODEGEN_ROOT': '',
    'ZFA_NO_REBUILD': '',
    ...?env,
  };

  group('scripts/rebuild.sh', () {
    Future<ProcessResult> runRebuild({Map<String, String>? env}) {
      return Process.run(
        'bash',
        ['scripts/rebuild.sh'],
        workingDirectory: zuraffa.path,
        environment: childEnv(
          env: {'ZURAFFA_BIN': '${root.path}/install', ...?env},
        ),
      );
    }

    test('builds zfa from the sibling zuraffa_codegen checkout', () async {
      final result = await runRebuild();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(
        calls(),
        contains('${codegen.path} :: pub get --no-example --enforce-lockfile'),
        reason: output,
      );
      expect(
        calls().where((c) => c.contains('build cli --target=bin/zfa.dart')),
        isNotEmpty,
        reason: output,
      );
      expect(
        calls().where((c) => c.contains(':: build cli ')).single,
        startsWith('${codegen.path} ::'),
        reason: output,
      );
      expect(File('${root.path}/install/zfa').existsSync(), isTrue);
      // The marker is the facade checkout the install was made for: the
      // installed CLI's staleness probe compares it to an enclosing
      // `zuraffa` worktree's HEAD.
      expect(
        File('${root.path}/install/zfa.build_commit').readAsStringSync().trim(),
        gitHead(zuraffa),
      );
      // The codegen checkout the binary was built from, recorded for the
      // launcher's adoption check.
      expect(
        File('${root.path}/install/zfa.codegen_root').readAsStringSync().trim(),
        codegen.path,
      );
      // The bundle belongs to the codegen checkout: the facade commit marker
      // lives only beside the installed binary.
      expect(
        File('${codegen.path}/build/zfa_bundle/bundle/bin/zfa.build_commit')
            .existsSync(),
        isFalse,
      );
    });

    test('ZURAFFA_CODEGEN_ROOT wins over the sibling layout', () async {
      final explicit = makeCodegen('${root.path}/elsewhere/codegen');
      final result = await runRebuild(
        env: {'ZURAFFA_CODEGEN_ROOT': explicit.path},
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(
        calls().where((c) => c.contains('build cli ')).single,
        startsWith('${explicit.path} ::'),
        reason: output,
      );
    });

    test('fails with a named error when no codegen checkout exists', () async {
      codegen.deleteSync(recursive: true);
      final result = await runRebuild();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0));
      expect(output, contains('zuraffa_codegen checkout not found'));
    });
  });

  group('scripts/zfa', () {
    Future<ProcessResult> runLauncher({Map<String, String>? env}) {
      return Process.run(
        'bash',
        ['scripts/zfa', '--version'],
        workingDirectory: zuraffa.path,
        environment: childEnv(env: env),
      );
    }

    test('compiles the zuraffa_codegen entrypoint and execs it', () async {
      final result = await runLauncher();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(output, contains('zfa fake 1.0.0'), reason: output);
      final compileCall = calls().singleWhere((c) => c.contains('compile exe'));
      expect(compileCall, contains('${codegen.path}/bin/zfa.dart'));
      expect(
        compileCall,
        contains('--packages=${codegen.path}/.dart_tool/package_config.json'),
      );
      expect(compileCall, isNot(contains('${zuraffa.path}/bin')));
      expect(
        File('${zuraffa.path}/.dart_tool/zfa_cli_bin/zfa.codegen_root')
            .readAsStringSync()
            .trim(),
        codegen.path,
      );
    });

    test('ZURAFFA_CODEGEN_ROOT wins over the sibling layout', () async {
      final explicit = makeCodegen('${root.path}/elsewhere/codegen');
      final result = await runLauncher(
        env: {'ZURAFFA_CODEGEN_ROOT': explicit.path},
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(
        calls().singleWhere((c) => c.contains('compile exe')),
        contains('${explicit.path}/bin/zfa.dart'),
        reason: output,
      );
    });

    test('fails with a named error when no codegen checkout exists', () async {
      codegen.deleteSync(recursive: true);
      final result = await runLauncher();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, isNot(0));
      expect(output, contains('zuraffa_codegen checkout not found'));
    });

    test('runs a warm cache when the codegen checkout is gone', () async {
      final first = await runLauncher();
      expect(first.exitCode, 0, reason: '${first.stdout}${first.stderr}');
      codegen.deleteSync(recursive: true);
      final second = await runLauncher();
      final output = '${second.stdout}${second.stderr}';
      expect(second.exitCode, 0, reason: output);
      expect(output, contains('zfa fake 1.0.0'), reason: output);
      expect(output, contains('staleness cannot be verified'), reason: output);
      expect(calls().where((c) => c.contains('compile exe')), hasLength(1));
    });

    test(
      'does not reuse a cache built from another codegen checkout',
      () async {
        // Build checkout B first: its files are then OLDER than A's cached
        // executable, so mtimes alone would call the cache fresh.
        final other = makeCodegen('${root.path}/other_codegen');
        final first = await runLauncher();
        expect(first.exitCode, 0, reason: '${first.stdout}${first.stderr}');
        final second = await runLauncher(
          env: {'ZURAFFA_CODEGEN_ROOT': other.path},
        );
        final output = '${second.stdout}${second.stderr}';
        expect(second.exitCode, 0, reason: output);
        final compileCalls = calls()
            .where((c) => c.contains('compile exe'))
            .toList();
        expect(compileCalls, hasLength(2), reason: output);
        expect(
          compileCalls.last,
          contains('${other.path}/bin/zfa.dart'),
          reason: output,
        );
      },
    );

    test(
      'does not adopt a system binary built from another codegen checkout',
      () async {
        final other = makeCodegen('${root.path}/other_codegen');
        final install = Directory('${root.path}/home/.local/bin')
          ..createSync(recursive: true);
        final systemZfa = File('${install.path}/zfa')
          ..writeAsStringSync('#!/bin/sh\necho "system zfa"\n');
        Process.runSync('chmod', ['+x', systemZfa.path]);
        File('${install.path}/zfa.build_commit')
            .writeAsStringSync('${gitHead(zuraffa)}\n');
        File('${install.path}/zfa.codegen_root')
            .writeAsStringSync('${codegen.path}\n');

        // Selected checkout B: the system binary was built from A, so it must
        // be rejected even though its mtimes and facade marker look fresh.
        final rejected = await runLauncher(
          env: {'ZURAFFA_CODEGEN_ROOT': other.path},
        );
        final rejectedOutput = '${rejected.stdout}${rejected.stderr}';
        expect(rejected.exitCode, 0, reason: rejectedOutput);
        expect(
          rejectedOutput,
          contains('zfa fake 1.0.0'),
          reason: rejectedOutput,
        );
        expect(
          calls().where((c) => c.contains('compile exe')),
          isNotEmpty,
          reason: rejectedOutput,
        );

        // Selected checkout A: the same system binary is now adopted.
        final adopted = await runLauncher();
        final adoptedOutput = '${adopted.stdout}${adopted.stderr}';
        expect(adopted.exitCode, 0, reason: adoptedOutput);
        expect(adoptedOutput, contains('system zfa'), reason: adoptedOutput);
        expect(calls().where((c) => c.contains('compile exe')), hasLength(1));
      },
    );
  });
}
