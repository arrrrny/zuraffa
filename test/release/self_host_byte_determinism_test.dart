/// Weight class: each case spawns a real `dart run` of the hosted
/// generator, so the suite takes the `e2e` weight tag (off the dart_core
/// fast lane, #1510), the `spawn` budget tag (8x/240s ceiling, #1994) and
/// the `slow` tag (off the default `dart test` run — a bare local `dart
/// test` would otherwise pay the hosted-generator run). The dedicated
/// `self_host_gate` CI job runs it explicitly with `--preset=all`.
@Tags(['slow', 'e2e', 'spawn'])
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// ZFA-001 (arrrrny/zuraffa#2325) — the self-host byte-determinism gate.
///
/// Shells out to `zfa self-host verify --strict` (the published
/// `zuraffa_codegen` package's command, run through `dart run
/// zuraffa_codegen:zfa`) against the `zuraffa/` sub-package this scaffold
/// owns. The verifier re-emits the Layer 3 package from `zuraffa_core`'s
/// allowlist and SHA-256-diffs every emitted file against the checkout; any
/// missing, edited or (under `--strict`) extra file under the target `lib/`
/// is drift and fails the gate with exit code 3.
///
/// The `zuraffa/` package is COMMITTED and byte-locked: the verifier proves
/// the checkout is byte-identical to what the emitter produces, so a single
/// hand edit to `zuraffa/lib/` or `zuraffa/pubspec.yaml` fails here.
///
/// The Flutter twin (`zuraffa_flutter/`) is NOT committed — it is a build
/// artifact emitted under `.dart_tool/` (gitignored), so on a fresh checkout
/// the directory does not exist and verifying a missing tree would report
/// drift for the wrong reason. The test emits it into a throwaway temp dir
/// and verifies THAT: two independent emissions must be byte-identical, which
/// is the determinism claim the twin needs to carry. The committed
/// `zuraffa/` package is verified in place against the live emitter.
///
/// The command runs from `tool/zfa_self_host_gate/` — a hosted-only package
/// depending on `zuraffa_codegen`. It cannot run from the ROOT package's
/// context: the root still pins `zuraffa_core` as a path dependency (the
/// in-repo kernel; its hosted migration is arrrrny/zuraffa#2335) while every
/// published `zuraffa_codegen` depends on the hosted one, and pub refuses
/// one package sourced two ways in a graph. The resolver pins the codegen
/// release whose emitter defaults to `zuraffa_core 8.0.0-dev.3`
/// (arrrrny/zuraffa_codegen#111) — dev.4 re-emits dev.1 and reports drift
/// here, so this gate is green only against that release.
///
/// The command is the ONLY generator this scaffold uses (ZFA-001 contract:
/// `lib/` is empty until `emit`). The test never writes into the committed
/// package.
///
/// Weight class: each case spawns a real `dart run` of the hosted generator,
/// so the suite takes the `e2e` weight tag (off the dart_core fast lane,
/// #1510) and the `spawn` budget tag (8x/240s ceiling, #1994). The dedicated
/// `self_host_gate` CI job runs it explicitly.
void main() {
  late Directory scratch;
  late String flutterDir;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('zfa_self_host_gate_');
    flutterDir = p.join(scratch.path, 'zuraffa_flutter');
  });

  tearDown(() {
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  /// Runs `zfa <args>` from the hosted gate package and returns the result.
  Future<ProcessResult> zfa(List<String> args) => Process.run(
    Platform.resolvedExecutable,
    <String>['run', 'zuraffa_codegen:zfa', ...args],
    workingDirectory: p.join(
      Directory.current.path,
      'tool',
      'zfa_self_host_gate',
    ),
  );

  test(
    'the Flutter twin emits byte-identically from two independent destinations',
    () async {
      // Emit into TWO SEPARATE fresh roots and compare by relative path. The
      // destinations differ on purpose: an emitter that embedded its own
      // output path (or any per-run value) would hash identical only when
      // re-emitting over the same directory, so a same-path comparison cannot
      // prove path-independence — this one can.
      final rootA = p.join(scratch.path, 'a');
      final rootB = p.join(scratch.path, 'b');
      for (final root in [rootA, rootB]) {
        final emit = await zfa([
          'self-host',
          'emit',
          '--zuraffa',
          p.join(root, 'zuraffa_unused'),
          '--zuraffa-flutter',
          p.join(root, 'zuraffa_flutter'),
        ]);
        expect(emit.exitCode, 0, reason: '${emit.stdout}\n${emit.stderr}');
      }
      final hashesA = _treeHashes(p.join(rootA, 'zuraffa_flutter'));
      final hashesB = _treeHashes(p.join(rootB, 'zuraffa_flutter'));

      expect(hashesA, isNotEmpty, reason: 'the emitter wrote nothing');
      expect(
        hashesA.keys.toSet(),
        hashesB.keys.toSet(),
        reason: 'two emissions produced different file SETS',
      );
      expect(
        hashesB,
        hashesA,
        reason:
            'two emissions of zuraffa_flutter from different destinations '
            'differ — the emitter is non-deterministic or path-dependent',
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'zfa self-host verify --strict exits 0 on the committed zuraffa/ package',
    () async {
      final repoRoot = Directory.current.path;
      // Emit the (uncommitted) Flutter twin into this test's own scratch
      // first: setUp mints a fresh dir per test, so nothing from the
      // determinism test carries over, and verifying an empty tree would
      // report drift for the wrong reason.
      final emit = await zfa([
        'self-host',
        'emit',
        '--zuraffa',
        p.join(scratch.path, 'zuraffa_unused'),
        '--zuraffa-flutter',
        flutterDir,
      ]);
      expect(emit.exitCode, 0, reason: '${emit.stdout}\n${emit.stderr}');

      final result = await zfa([
        'self-host',
        'verify',
        '--strict',
        '--zuraffa',
        p.join(repoRoot, 'zuraffa'),
        '--zuraffa-flutter',
        flutterDir,
      ]);

      final stdout = (result.stdout as String).trim();
      final stderr = (result.stderr as String).trim();

      expect(
        result.exitCode,
        0,
        reason:
            'self-host verify --strict exited ${result.exitCode}\n'
            'stdout:\n$stdout\n'
            'stderr:\n$stderr\n'
            'fix: run `dart run zuraffa_codegen:zfa self-host emit '
            '--zuraffa zuraffa --zuraffa-flutter <dir>` to regenerate',
      );
      expect(
        stdout,
        contains('self-host verify: OK'),
        reason: 'verifier did not report OK:\n$stdout\n$stderr',
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

/// SHA-256 of every file under [root], keyed by relative path.
Map<String, String> _treeHashes(String root) {
  final out = <String, String>{};
  final dir = Directory(root);
  if (!dir.existsSync()) return out;
  for (final entity in dir.listSync(recursive: true)) {
    if (entity is! File) continue;
    final rel = p.relative(entity.path, from: root);
    out[rel] = entity.readAsStringSync();
  }
  return out;
}
