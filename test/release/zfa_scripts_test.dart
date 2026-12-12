// Issue #2428: the zfa CLI is owned by zuraffa_codegen, not this repository.
// scripts/rebuild.sh and scripts/zfa must therefore build from the
// zuraffa_codegen checkout instead of this repo's retired bin/.
//
// Graded black-box: a fake `dart` on PATH records every call (argument list +
// working directory), and a fake zuraffa_codegen checkout provides the
// bin/zfa.dart entrypoint. Like local_ci_version_constraint_test.dart, the
// scripts run end to end without touching real toolchain or install state.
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

  void gitInit(Directory dir) {
    Process.runSync('git', ['init', '-q'], workingDirectory: dir.path);
    Process.runSync('git', ['add', '-A'], workingDirectory: dir.path);
    Process.runSync('git', [
      '-c',
      'user.email=fixture@example.com',
      '-c',
      'user.name=fixture',
      'commit',
      '-qm',
      'init',
    ], workingDirectory: dir.path);
  }

  String gitHead(Directory dir) =>
      (Process.runSync('git', [
                'rev-parse',
                'HEAD',
              ], workingDirectory: dir.path).stdout
              as String)
          .trim();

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

    codegen = Directory('${root.path}/zuraffa_codegen')..createSync();
    Directory('${codegen.path}/bin').createSync();
    File('${codegen.path}/bin/zfa.dart').writeAsStringSync('void main() {}\n');
    File('${codegen.path}/pubspec.yaml')
        .writeAsStringSync('name: zuraffa_codegen\n');
    Directory('${codegen.path}/.dart_tool').createSync();
    File('${codegen.path}/.dart_tool/package_config.json')
        .writeAsStringSync('{"packages": []}\n');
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

  group('scripts/rebuild.sh', () {
    Future<ProcessResult> runRebuild({Map<String, String>? env}) {
      return Process.run(
        'bash',
        ['scripts/rebuild.sh'],
        workingDirectory: zuraffa.path,
        environment: {
          'PATH': path,
          'HOME': '${root.path}/home',
          'DART_LOG': dartLog.path,
          'ZURAFFA_BIN': '${root.path}/install',
          ...?env,
        },
      );
    }

    test('builds zfa from the sibling zuraffa_codegen checkout', () async {
      final result = await runRebuild();
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(
        calls(),
        contains('${codegen.path} :: pub get --no-example'),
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
    });

    test('ZURAFFA_CODEGEN_ROOT wins over the sibling layout', () async {
      final explicit = Directory('${root.path}/elsewhere/codegen')
        ..createSync(recursive: true);
      Directory('${explicit.path}/bin').createSync();
      File('${explicit.path}/bin/zfa.dart')
          .writeAsStringSync('void main() {}\n');
      File('${explicit.path}/pubspec.yaml')
          .writeAsStringSync('name: zuraffa_codegen\n');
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
    Future<ProcessResult> runLauncher() {
      return Process.run(
        'bash',
        ['scripts/zfa', '--version'],
        workingDirectory: zuraffa.path,
        environment: {
          'PATH': path,
          'HOME': '${root.path}/home',
          'DART_LOG': dartLog.path,
        },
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
    });
  });
}
