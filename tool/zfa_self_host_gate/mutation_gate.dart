// ZFA-001 (arrrrny/zuraffa#2325) — the `mutation_gate` entry point.
//
// A THIN delegate: every capability lives in the published `zuraffa_codegen`
// package (`package:zuraffa_codegen/src/mutation/mutation_gate.dart`,
// ZCG-001 / codegen#35). This file only wires the repo's config to that
// library, so the gate has exactly one owner and never a hand-rolled copy.
//
//   dart run tool/mutation_gate.dart --check-tdd-pairing
//       fail-closed TDD file-pairing audit: every emitted `lib/src/**/*.dart`
//       under the target dirs must have a paired `test/**_test.dart` mirror.
//
//   dart run tool/mutation_gate.dart [--strict]
//       the full gate: pairing + one textual mutation at a time over the
//       target files, each run against the configured test command. `--strict`
//       succeeds only at 0 survivors AND pairing ok (the issue's "100% kill").
//
// Resolution: this entry runs from `tool/zfa_self_host_gate/` (a hosted-only
// package depending on zuraffa_codegen) — see that package's pubspec for why
// it cannot live in the repo root's graph. local_ci.sh runs it that way.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:zuraffa_codegen/src/mutation/mutation_gate.dart';

/// The emitted Layer 3 package this gate audits (relative to the repo root).
const String kRepoRoot = 'zuraffa';

/// TDD pairing is held on emitted sources (`lib/src`) — every emitted
/// `lib/src/**/*.dart` must have a paired `test/**_test.dart` mirror. This is
/// the PAIRING scope only; the mutation scope is the emitted runtime sources
/// declared by `<targets>` in `mutation-test.xml` (`lib/src/capabilities`), so
/// a 100% kill proves the oracle suite detects a regression in the emitted
/// adapters rather than merely that editing a test file breaks it.
const List<String> kPairingSourceDirs = ['lib/src'];

/// The config the published gate parses (`<targets>` + `<test-command>`),
/// living beside this script inside the gate package (the repo-root
/// `mutation-test.xml` path is gitignored by an older TDD-scratch rule).
const String kConfigPath = 'mutation-test.xml';

/// Resolves the repo root from this script's own location
/// (`<repo>/tool/zfa_self_host_gate/mutation_gate.dart`), never from the CWD.
String _resolveRepoRoot() {
  final script = File(Platform.script.toFilePath()).absolute.path;
  final gateDir = p.dirname(script);
  final repoRoot = p.normalize(p.join(gateDir, '..', '..'));
  if (File(p.join(repoRoot, 'pubspec.yaml')).existsSync()) return repoRoot;
  stderr.writeln('mutation_gate: cannot locate the repo root from $script');
  exit(2);
}

void main(List<String> args) {
  final checkPairingOnly = args.contains('--check-tdd-pairing');
  final strict =
      args.contains('--strict') || args.contains('--check-tdd-pairing');
  if (args.any(
    (a) => a.startsWith('-') && a != '--check-tdd-pairing' && a != '--strict',
  )) {
    stderr.writeln(
      'mutation_gate: unknown option ${args.where((a) => a.startsWith('-') && a != '--check-tdd-pairing' && a != '--strict').join(' ')}',
    );
    stderr.writeln(
      'usage: dart run tool/mutation_gate.dart [--check-tdd-pairing] [--strict]',
    );
    exit(2);
  }

  final repoRoot = _resolveRepoRoot();
  final emittedRoot = p.join(repoRoot, kRepoRoot);
  final configFile = File(
    p.join(
      p.dirname(File(Platform.script.toFilePath()).absolute.path),
      kConfigPath,
    ),
  );
  if (!configFile.existsSync()) {
    stderr.writeln(
      'mutation_gate: $kConfigPath not found at ${configFile.path}',
    );
    exit(2);
  }

  final MutationConfig config;
  try {
    config = parseMutationConfig(configFile.readAsStringSync());
  } on MutationConfigError catch (e) {
    stderr.writeln('mutation_gate: $e');
    exit(2);
  }

  if (checkPairingOnly) {
    final pairing = checkTddPairing(emittedRoot, kPairingSourceDirs);
    if (pairing.ok) {
      stdout.writeln(
        'mutation_gate: TDD pairing OK (${kPairingSourceDirs.join(', ')})',
      );
      exit(0);
    }
    stderr.writeln(
      'mutation_gate: TDD pairing FAILED — ${pairing.unpaired.length} unpaired source(s):',
    );
    for (final src in pairing.unpaired) {
      stderr.writeln('  $src -> ${pairedTestPath(src)}');
    }
    exit(1);
  }

  final report = runMutationGate(
    repoRoot: emittedRoot,
    config: config,
    sourceDirs: kPairingSourceDirs,
  );
  stdout.writeln(
    'mutation_gate: ${report.total} mutant(s), ${report.survived} survived, '
    'pairing ${report.pairing.ok ? 'OK' : 'FAILED'}',
  );
  for (final s in report.survivors) {
    stderr.writeln('  SURVIVED $s');
  }
  for (final src in report.pairing.unpaired) {
    stderr.writeln('  UNPAIRED $src -> ${pairedTestPath(src)}');
  }
  if (strict) {
    if (report.total == 0) {
      stderr.writeln(
        'mutation_gate: strict FAILED — 0 mutants generated; refusing a vacuous pass',
      );
      exit(1);
    }
    if (!report.strictOk) exit(1);
    stdout.writeln('mutation_gate: strict OK (100% kill, 0 survivors)');
    exit(0);
  }
  exit(report.survived == 0 && report.pairing.ok ? 0 : 1);
}
