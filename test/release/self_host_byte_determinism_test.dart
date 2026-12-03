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
/// `lib/` is empty until `emit`). The test never writes into the package.
void main() {
  test(
    'zfa self-host verify --strict exits 0 (byte-identical to the emitter)',
    () async {
      final repoRoot = Directory.current.path;
      final result = await Process.run(Platform.resolvedExecutable, <String>[
        'run',
        'zuraffa_codegen:zfa',
        'self-host',
        'verify',
        '--strict',
        '--zuraffa',
        p.join(repoRoot, 'zuraffa'),
        '--zuraffa-flutter',
        p.join(repoRoot, '.dart_tool', 'zfa_self_host', 'zuraffa_flutter'),
      ], workingDirectory: p.join(repoRoot, 'tool', 'zfa_self_host_gate'));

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
            '--zuraffa zuraffa --zuraffa-flutter '
            '.dart_tool/zfa_self_host/zuraffa_flutter` to regenerate',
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
