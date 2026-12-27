// Issue #2621: the zuraffa_core 8.0.0-dev.68 re-emit must not emit redundant
// `import 'package:zorphy_annotation/zorphy_annotation.dart'` lines. dev.68's
// zuraffa_core re-exports the zorphy symbols, so the direct zorphy_annotation
// import is redundant and fails `dart analyze --fatal-infos lib test`
// (lib/src/di/zfa_container.dart:4, lib/src/persistence/in_memory_store_datasource.dart:6,
// lib/src/persistence/persistent_store_adapter.dart:6).
//
// This test runs the self-host emit with the CURRENT tool/zfa_self_host_gate
// pin (the same resolve+emit the lockstep script uses) into a temp dir and
// asserts the three reported files come back free of that import. It fails on
// the ungated emitter (ae44a9d7, which emits the import) and passes on the
// gated emitter (fix/issue-2621-gate, which routes zorphy references to the
// zuraffa_core barrel / drops the redundant import).
//
// Regression for arrrrny/zuraffa#2621.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// The three files the issue names as carrying the redundant import.
const _reportedFiles = <String>[
  'lib/src/di/zfa_container.dart',
  'lib/src/persistence/in_memory_store_datasource.dart',
  'lib/src/persistence/persistent_store_adapter.dart',
];

const _redundantImport =
    "import 'package:zorphy_annotation/zorphy_annotation.dart';";

void main() {
  late Directory temp;
  late String gatePc;
  late String zfaScript;
  late String coreBarrel;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('issue-2621-emit-');

    // Resolve the self-host gate to its committed pin with a FRESH resolution
    // (mirrors scripts/lockstep_release_gate.sh, which `dart pub get`s the
    // gate before emitting). The .dart_tool is gitignored build state; clearing
    // it avoids a stale/partial package_config from a fresh checkout so the
    // emitter compiles against the complete dependency graph.
    final gate = Directory('tool/zfa_self_host_gate');
    final gateTool = Directory('${gate.path}/.dart_tool');
    if (gateTool.existsSync()) gateTool.deleteSync(recursive: true);
    final pubGet = await Process.run('dart', [
      'pub',
      'get',
    ], workingDirectory: gate.path);
    expect(
      pubGet.exitCode,
      0,
      reason: 'gate `dart pub get` failed:\n${pubGet.stderr}',
    );

    gatePc = File('${gate.path}/.dart_tool/package_config.json').absolute.path;
    expect(
      gatePc,
      isNot(''),
      reason: 'gate package_config missing after pub get',
    );

    // zfa_script = zuraffa_codegen/bin/zfa.dart from the gate package_config,
    // resolved the way the lockstep script resolves it.
    final pc =
        json.decode(File(gatePc).readAsStringSync()) as Map<String, dynamic>;
    final packages = pc['packages'] as List<dynamic>;
    final codegen = packages.cast<Map<String, dynamic>>().firstWhere(
      (p) => p['name'] == 'zuraffa_codegen',
    );
    final rootUri = Uri.parse(codegen['rootUri'] as String);
    zfaScript = '${rootUri.path}/bin/zfa.dart';
    expect(
      File(zfaScript).existsSync(),
      isTrue,
      reason: 'zfa.dart missing at $zfaScript',
    );

    // core barrel: the facade's zuraffa_core version from pubspec.lock.
    final lock = File('pubspec.lock').readAsStringSync();
    final lines = lock.split('\n');
    var inCore = false;
    String? coreVersion;
    for (final line in lines) {
      if (line == '  zuraffa_core:') {
        inCore = true;
        continue;
      }
      if (inCore) {
        if (line.contains('version:')) {
          coreVersion = line.split('"').elementAt(1);
          break;
        }
        if (line.trim().isEmpty || line.startsWith('  ') == false) break;
      }
    }
    expect(
      coreVersion,
      isNotNull,
      reason: 'no zuraffa_core version in pubspec.lock',
    );
    final pubCache =
        Platform.environment['PUB_CACHE'] ??
        '${Platform.environment['HOME']}/.pub-cache';
    coreBarrel =
        '$pubCache/hosted/pub.dev/zuraffa_core-$coreVersion/lib/zuraffa_core.dart';
    expect(
      File(coreBarrel).existsSync(),
      isTrue,
      reason:
          'core barrel missing: $coreBarrel (run `dart pub get` at the repo root)',
    );
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test(
    'dev.68 re-emit does not emit redundant zorphy_annotation imports '
    '(issue #2621)',
    timeout: const Timeout(Duration(minutes: 5)),
    () async {
      // Emit into a temp dir with the gated/ungated pin's emitter.
      final emit = await Process.run('dart', [
        'run',
        '--packages=$gatePc',
        zfaScript,
        'self-host',
        'emit',
        '--zuraffa',
        temp.path,
        '--zuraffa-flutter',
        '${temp.path}/flutter',
        '--core-barrel',
        coreBarrel,
      ], workingDirectory: Directory.current.path);
      expect(
        emit.exitCode,
        0,
        reason:
            'self-host emit failed (exit ${emit.exitCode}):\n${emit.stderr}',
      );

      for (final rel in _reportedFiles) {
        final file = File('${temp.path}/$rel');
        expect(file.existsSync(), isTrue, reason: 'emit did not produce $rel');
        final content = file.readAsStringSync();
        expect(
          content.contains(_redundantImport),
          isFalse,
          reason:
              '$rel still carries the redundant zorphy_annotation import '
              'after the dev.68 re-emit with the current gate pin '
              '(ungated emitter?).',
        );
      }
    },
  );
}
