// Bug #2323 — `zfa tdd verify` had no `--branch` option: the CLI only
// registered `--feature/--json/--explain/--project/--timeout/--runner`, so the
// documented branch-wide verification command answered exit 2 with
// `Could not find an option named "--branch"`.
//
// Contract pinned here (remediation, minimal):
//   1. `--branch` is a registered flag — the CLI accepts it (no
//      "Could not find an option" usage error).
//   2. `--branch` discovers every feature that carries a `tdd/artifacts.json`
//      under `specs/` and `.specify/bugs/`, sorted by directory basename.
//   3. The branch gate is the WORST per-feature gate (same precedence the
//      single-feature audit uses): PASS only when every feature passes; a
//      single notAssessed/preflightRed/failSurvived/failTimeout fails the
//      branch; an empty branch is an honest notAssessed, never a silent pass.
//   4. `--branch` together with `--feature` is a usage error (exit 2) — the
//      two scopes are mutually exclusive.
//
// Test tier: FAST (no real mutation run — the empty fixture has no features,
// and the discovery/aggregation helpers are pure).
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/src/cli/cli_runner.dart';
import 'package:zuraffa/src/cli/exit_protocol.dart';
import 'package:zuraffa/src/plugins/tdd/models/mutation_outcome.dart';
import 'package:zuraffa/src/plugins/tdd/services/branch_verify.dart';

void main() {
  group('CLI — the --branch flag is registered (#2323)', () {
    test(
      '`tdd verify --branch` is accepted (no "Could not find an option")',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('bug2323_cli_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));

        final runner = CliRunner(exitOnCompletion: false);
        final out = await runner.runCapturing([
          'tdd',
          'verify',
          '--branch',
          '--project',
          tmpDir.path,
        ]);

        expect(
          out,
          isNot(contains('Could not find an option named "--branch"')),
          reason: out,
        );
      },
    );

    test(
      '--branch together with --feature is a usage error (exit 2)',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('bug2323_cli_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));

        final runner = CliRunner(exitOnCompletion: false);
        final out = await runner.runCapturing([
          'tdd',
          'verify',
          '--branch',
          '--feature',
          '044-test-tdd-generation',
          '--project',
          tmpDir.path,
        ]);

        expect(
          CliRunner.lastDispatchedExitCode,
          ExitProtocol.usage,
          reason: out,
        );
      },
    );
  });

  group('branch feature discovery (#2323)', () {
    test(
      'finds every feature with a tdd/artifacts.json, sorted by basename',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('bug2323_disc_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));

        // Two spec features (one without artifacts.json — ignored) and one bug
        // feature under .specify/bugs/.
        _writeArtifacts(tmpDir, 'specs', '020-beta');
        _writeArtifacts(tmpDir, 'specs', '010-alpha');
        Directory(
          p.join(tmpDir.path, 'specs', '005-no-artifacts'),
        ).createSync(recursive: true);
        _writeArtifacts(tmpDir, '.specify/bugs', 'stale-cache');

        final found = BranchFeatureDiscovery.discover(tmpDir.path);

        expect(found.map((f) => f.name).toList(), [
          '010-alpha',
          '020-beta',
          'stale-cache',
        ], reason: found.map((f) => f.dir).join(', '));
      },
    );

    test(
      'a project with no specs/ or .specify/bugs/ discovers nothing',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('bug2323_disc_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));

        expect(BranchFeatureDiscovery.discover(tmpDir.path), isEmpty);
      },
    );
  });

  group('branch gate aggregation (#2323)', () {
    test('all features pass → pass', () {
      expect(
        BranchGate.aggregate([
          MutationGateDecision.pass,
          MutationGateDecision.pass,
        ]),
        MutationGateDecision.pass,
      );
    });

    test('a single survived mutant fails the branch', () {
      expect(
        BranchGate.aggregate([
          MutationGateDecision.pass,
          MutationGateDecision.failSurvived,
        ]),
        MutationGateDecision.failSurvived,
      );
    });

    test(
      'notAssessed outranks a plain fail (same precedence as one feature)',
      () {
        expect(
          BranchGate.aggregate([
            MutationGateDecision.failSurvived,
            MutationGateDecision.notAssessed,
          ]),
          MutationGateDecision.notAssessed,
        );
      },
    );

    test('preflightRed outranks failSurvived', () {
      expect(
        BranchGate.aggregate([
          MutationGateDecision.failSurvived,
          MutationGateDecision.preflightRed,
        ]),
        MutationGateDecision.preflightRed,
      );
    });

    test('an empty branch is an honest notAssessed, never a silent pass', () {
      expect(BranchGate.aggregate(const []), MutationGateDecision.notAssessed);
    });
  });

  group('branch verdict carries proof/traceability drift (#2333 review)', () {
    test(
      'a drifted feature surfaces in the JSON envelope drifts list with a fix',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('bug2333_drift_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));

        // One feature whose spec.md no longer matches the recorded
        // traceability hash — a traceability drift (exit 3, re-plan).
        _writeDriftedFeature(tmpDir, '010-drifted');

        final runner = CliRunner(exitOnCompletion: false);
        final out = await runner.runCapturing([
          'tdd',
          'verify',
          '--branch',
          '--json',
          '--project',
          tmpDir.path,
        ]);

        // The branch exits the drift class (3), never an ordinary failure.
        expect(
          CliRunner.lastDispatchedExitCode,
          ExitProtocol.drift,
          reason: out,
        );

        final envelope = _lastJsonLine(out);
        expect(envelope, isNotNull, reason: out);
        final drifts = (envelope!['drifts'] as List).cast<String>();
        expect(
          drifts.any((d) => d.contains('010-drifted')),
          isTrue,
          reason: drifts.join('; '),
        );
        expect(
          (envelope['fix'] as String?)?.isNotEmpty ?? false,
          isTrue,
          reason: out,
        );
      },
    );
  });
}

/// Writes a feature that carries a `tdd/artifacts.json` (so discovery finds
/// it), a `spec.md`, and a `tdd/traceability.md` whose recorded spec-hash is
/// all-zeros — guaranteed to mismatch the spec's real hash, so verify reports
/// a traceability drift before the mutation audit runs.
void _writeDriftedFeature(Directory root, String name) {
  final featureDir = Directory(p.join(root.path, 'specs', name));
  final tddDir = Directory(p.join(featureDir.path, 'tdd'));
  tddDir.createSync(recursive: true);
  File(
    p.join(tddDir.path, 'artifacts.json'),
  ).writeAsStringSync('{"feature": "$name", "records": []}');
  File(
    p.join(featureDir.path, 'spec.md'),
  ).writeAsStringSync('# Spec $name\n\nFR-1: the system must do the thing.\n');
  File(p.join(tddDir.path, 'traceability.md')).writeAsStringSync(
    '# Traceability: $name\n\n'
    '<!-- tdd:traceability\n'
    'spec-hash: sha256:${'0' * 64}\n'
    '-->\n',
  );
}

/// The last stdout line parsed as JSON, or null when the output does not end
/// in a JSON object (the envelope is the final line in `--json` mode).
Map<String, Object?>? _lastJsonLine(String out) {
  final lines = out.trim().split('\n');
  for (var i = lines.length - 1; i >= 0; i--) {
    final line = lines[i].trim();
    if (!line.startsWith('{')) continue;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, Object?>) return decoded;
    } catch (_) {
      // not the envelope line — keep scanning upward
    }
  }
  return null;
}

void _writeArtifacts(Directory root, String parent, String name) {
  File(p.join(root.path, parent, name, 'tdd', 'artifacts.json'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('{"feature": "$name", "records": []}');
}
