// Issue #2621: the zuraffa_core 8.0.0-dev.68 re-emit must not emit redundant
// `import 'package:zorphy_annotation/zorphy_annotation.dart'` lines. dev.68's
// zuraffa_core re-exports the zorphy symbols, so the direct zorphy_annotation
// import is redundant and fails `dart analyze --fatal-infos lib test`
// (lib/src/di/zfa_container.dart:4, lib/src/persistence/in_memory_store_datasource.dart:6,
// lib/src/persistence/persistent_store_adapter.dart:6).
//
// This test runs the self-host emit with the CURRENT tool/zfa_self_host_gate
// pin (the same resolve+emit the lockstep script uses) into a temp dir and
// asserts the three reported files come back free of that import and the two
// rerouted files source their zorphy symbols from the zuraffa_core barrel. It
// fails on the ungated emitter (ae44a9d7, which emits the import) and passes
// on the gated emitter (fix/issue-2621-gate, which routes zorphy references
// to the zuraffa_core barrel / drops the redundant import).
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

/// The two files the gated emitter re-routes: their zorphy symbol is sourced
/// from the zuraffa_core barrel instead of a direct zorphy_annotation import.
const _reroutedFiles = <String>[
  'lib/src/persistence/file_wal_store_datasource.dart',
  'lib/src/persistence/sqlite_store_datasource.dart',
];

const _zorphyAnnotationUri = 'package:zorphy_annotation/zorphy_annotation.dart';
const _coreBarrelUri = 'package:zuraffa_core/zuraffa_core.dart';

/// The package URI of every import directive in [content], regardless of
/// quote style or trailing `as`/`show`/`hide` clauses.
final _importUri = RegExp(
  r"""^\s*import\s+['"]([^'"]+)['"]""",
  multiLine: true,
);

/// Whether [content] imports [packageUri] as a top-level import.
bool importsPackageUri(String content, String packageUri) =>
    _importUri.allMatches(content).any((m) => m.group(1) == packageUri);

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
    final pubGet = await Process.run(Platform.resolvedExecutable, [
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

    // core barrel: resolve zuraffa_core's rootUri from the ROOT package config
    // instead of a fixed hosted/pub.dev path — PUB_HOSTED_URL mirrors store
    // hosted packages under hosted/<mirror host>/, which the hard-coded path
    // misses. Materializes the root config on a fresh clone the way the gate
    // config is resolved above.
    final rootPc = File('.dart_tool/package_config.json');
    if (!rootPc.existsSync()) {
      final rootPubGet = await Process.run(Platform.resolvedExecutable, [
        'pub',
        'get',
        '--no-example',
      ]);
      expect(
        rootPubGet.exitCode,
        0,
        reason: 'root `dart pub get` failed:\n${rootPubGet.stderr}',
      );
    }
    expect(
      rootPc.existsSync(),
      isTrue,
      reason: 'root package_config missing after `dart pub get`',
    );
    final rootPcCfg =
        json.decode(rootPc.readAsStringSync()) as Map<String, dynamic>;
    final rootPackages = rootPcCfg['packages'] as List<dynamic>;
    final corePkg = rootPackages.cast<Map<String, dynamic>>().firstWhere(
      (p) => p['name'] == 'zuraffa_core',
      orElse: () =>
          throw StateError('zuraffa_core missing from root package_config'),
    );
    final coreRootUri = Uri.parse(corePkg['rootUri'] as String);
    coreBarrel = '${coreRootUri.path}/lib/zuraffa_core.dart';
    expect(
      File(coreBarrel).existsSync(),
      isTrue,
      reason:
          'core barrel missing: $coreBarrel (run `dart pub get` at the repo '
          'root)',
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
      final emit = await Process.run(Platform.resolvedExecutable, [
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
          importsPackageUri(content, _zorphyAnnotationUri),
          isFalse,
          reason:
              '$rel still carries the redundant zorphy_annotation import '
              'after the dev.68 re-emit with the current gate pin '
              '(ungated emitter?).',
        );
      }

      // The two rerouted files: they must source their zorphy symbols from
      // the zuraffa_core barrel, with no direct zorphy_annotation import.
      for (final rel in _reroutedFiles) {
        final file = File('${temp.path}/$rel');
        expect(file.existsSync(), isTrue, reason: 'emit did not produce $rel');
        final content = file.readAsStringSync();
        expect(
          importsPackageUri(content, _coreBarrelUri),
          isTrue,
          reason:
              '$rel should source its zorphy symbols from the zuraffa_core '
              'barrel after the dev.68 re-emit with the current gate pin '
              '(reroute missing?).',
        );
        expect(
          importsPackageUri(content, _zorphyAnnotationUri),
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
