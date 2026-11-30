/// `zfa tdd make <behavior-id>` — generation-only green step of the
/// TDD loop (spec 047-tdd-make, FR-001..011; 041 Phase 8, T062-T065).
///
/// The command:
///   1. Resolves the target behavior's test path + runnable test name
///      from the artifact registry (FR-001, FR-002) — same resolution
///      rules as `verify-red`.
///   2. Requires certified-red evidence (a red entry from `verify-red`)
///      in `tdd/cycle-log.md` BEFORE generating anything (FR-001).
///      Missing precondition → `not-certified-red` non-zero exit
///      naming the remediation (US2.AC1).
///   3. Re-runs the target test before generating and confirms it
///      STILL fails (FR-003). An already-green test takes the SKIP
///      transition (issue #694, amending US2.AC3): generation is
///      skipped entirely, NO suite run happens — the scoped single-test
///      re-run is the evidence run (issue #741), a green evidence entry
///      with an explicitly empty generation block is appended, and the
///      command exits 0 with `outcome=skipped` so the run loop proceeds
///      past completed behaviors instead of deadlocking on re-runs.
///   4. Plans the minimal generation through the zuraffa pipeline
///      (FR-005): `entity create` / `make` / `build` (never hand-
///      writes source, never edits tests — FR-004).
///   5. Executes the plan via [PipelineRunner], capturing every
///      invocation as a [GenerationStep] (FR-006). Misfire-stop on
///      unexpressible behaviors (US4) or failing generation steps
///      (US4.AC2) — with one per-behavior guard (issue #737, amended by
///      issue #942): a failure of the plan's TERMINAL `build` step is
///      tolerated when the CURRENT behavior's own test passes (the
///      profile `single` command) AND the failed build's output carries
///      no analyzer errors — a non-compiling generated tree is not
///      tolerable noise and keeps the honest `generation-error` stop.
///   6. Runs the target test via the profile `single` command and
///      requires a PASS (FR-007). Then requires no NEW suite failures
///      that are attributable to this make, relative to a pre-run
///      baseline (US3; issue #731): a failure counts against the make
///      only when it lives in the current behavior's own test file or
///      in a file that was fully green at baseline. Failures confined
///      to files that were ALREADY red at baseline are pre-existing red
///      behaviors (e.g. deferred acceptance tests) and never block
///      the make — their failing-test identifiers may even vary
///      between the two suite runs. Issue #741: the baseline may come
///      from the run's cached snapshot (`--suite-baseline`, written
///      once per `zfa tdd run`) and the guard may be the scoped
///      single-test result; the live full suite runs only for a
///      standalone make or when the cache/scoped transcript is
///      unusable (safe fallback).
///   7. On success, appends a green-evidence entry to
///      `specs/<feature>/tdd/cycle-log.md` (FR-008) containing the
///      generation commands, runner command, runner exit code,
///      captured passing output, full-suite result, and timestamp.
///   8. On any failure, exits non-zero, appends no green entry, and
///      leaves the test file and cycle log unmodified (FR-009).
///   9. Prints the machine-readable summary line
///      `make: behavior=<id> outcome=<label> feature=<feature>`
///      as the final stdout line on every code path (FR-010); exit
///      code 0 means exactly "green certified" (US5.AC2).
///  10. Honors the misfire-stop policy: any internal step that cannot
///      complete stops the command immediately, non-zero, with a
///      clear report (FR-011).
///
/// Rejections and misfires are signaled through dart:io `exitCode`
/// (which [CliRunner] honors) rather than by throwing, so the summary
/// line stays the final stdout line.
library;

import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';

import '../../../core/dependencies/builder_dependency_preflight.dart';
import '../models/generation_plan.dart';
import '../services/verdict_emitter.dart';
import '../tdd_plugin.dart';
import 'make_driver.dart';
import 'make_generator.dart';
import 'make_summary_printer.dart';
import 'make_test_runner.dart';

class MakeCommand extends Command<void> {
  MakeCommand(this.plugin) {
    argParser.addFlag(
      'json',
      help:
          'Emit a versioned verdict.v1 JSON envelope as the final stdout '
          'line (VISION §5, issue #964).',
      negatable: false,
    );
    argParser.addOption(
      'feature',
      help:
          'Feature name (e.g. 047-tdd-make). Restricts target '
          'resolution to specs/<feature>/tdd/artifacts.json. When '
          'omitted, every feature registry is scanned.',
    );
    argParser.addOption(
      'project',
      aliases: const ['project-root'],
      help:
          'Project root containing specs/, test/, and .specify/ (the fixture '
          'or target project). When omitted, the current working directory is '
          'used. Tests pass the temp fixture root here instead of mutating '
          'Directory.current, which is process-global and unsafe under '
          'concurrent test execution.',
    );
    argParser.addOption(
      'zfa-bin',
      help:
          'Override the zfa entrypoint for pipeline sub-processes. Tests use '
          'this to point at a fake zfa script; production runs auto-resolve '
          'via Platform.script or `zfa` on PATH.',
    );
    argParser.addOption(
      'timeout',
      valueHelp: 'minutes',
      help:
          'Hard deadline in minutes for every process this command spawns — '
          'the target test (default 2 min), the full suite baseline/guard and '
          'each generation pipeline step (default 10 min each). Fractions are '
          'allowed (0.5 = 30 seconds). On timeout the child is killed '
          '(SIGKILL) and the command stops non-zero as runner-error (bug '
          '#742).',
    );
    argParser.addOption(
      'baseline-scope',
      help:
          'Issue #1374: scope the LIVE suite baseline to a directory '
          '(canonically the feature test dir) so the first baseline can '
          'be produced on constrained agents.',
    );
    argParser.addOption(
      'suite-baseline',
      help:
          'Path to a cached full-suite baseline snapshot (run-baseline.json) '
          'written once per run by `zfa tdd run` (issue #741). When given and '
          'readable, make reuses the cached pre-run failure set instead of '
          'running the full suite, and certifies the post-generation guard '
          'from the scoped single-test result — falling back to the live '
          'suite when the cache is missing, corrupt, or unparseable.',
    );
    argParser.addFlag(
      'strict-routing',
      help:
          'Refuse undeclared routing intent (no `**Type**` marker, contract '
          'trace, or kind declaration) instead of falling back to the legacy '
          'description-keyed branches and the composition fallback '
          '(feature 071, issue #951).',
      negatable: false,
    );
    argParser.addFlag(
      'stub',
      help:
          'Demote generation to shallow func-stubs (the legacy escape hatch). '
          'Default generates contract-conforming mocks via zfa mock create.',
      defaultsTo: false,
    );
    argParser.addFlag(
      'author',
      help:
          'Sanctioned skin-authoring mode (issue #1258): transition a '
          'SCAFFOLDED widget test (the zfa:tdd: scaffolded marker) from '
          'placeholder finders to the author-supplied concrete finders in '
          '--finders-file, re-certify red-before-green honestly, write the '
          'hand-delta receipt into the provenance ledger, clear the marker, '
          'and continue through the normal make flow. Without --author a '
          'scaffolded test is still refused (issue #912 defect 3).',
      negatable: false,
    );
    argParser.addOption(
      'finders-file',
      help:
          'Path to a file holding the author-supplied concrete finder '
          'statements (find.text / find.byType ... assertions) that '
          'replace the scaffolded placeholder block. Required with '
          '--author; the file must not carry the scaffold marker and must '
          'contain at least one expect/expectLater call. Authored finders '
          'that `await` a subject/controller read before a pump are '
          'refused (issue #1855): pump first, then await '
          '(`final Future<void> flip = state!.load();` then '
          '`await tester.pumpAndSettle();` then `await flip;`).',
    );
    argParser.addFlag(
      'born-green',
      help:
          'The issue #1411 born-green hand transition — the no-prior-red '
          'analogue of verify-red\'s --re-certify (issue #1162): certify '
          'green for a behavior whose DESIGNED hand step (real outcome '
          'assertion, vacuous-guard marker removed, subject '
          'hand-implemented) was completed BEFORE the first red '
          'certification. Requires the target test to PASS an honest '
          're-run, the vacuous-guard marker to be absent, the '
          '`<id>:hand` attestation header to be present, and a '
          'non-placeholder subject; refuses safe-failure otherwise. '
          'Inert when certified red already exists (the red-first '
          'ordering owns the behavior).',
      negatable: false,
    );
  }

  final TddPlugin plugin;

  /// Issue #969: the envelope carrier the wrapper reads on exit.
  final VerdictContext _verdict = VerdictContext();

  @override
  String get name => 'make';

  @override
  String get description =>
      'Generate minimal implementation via zfa make/entity create/build, '
      'run the target test green, certify the suite stays clean, and '
      'append green evidence to tdd/cycle-log.md (spec 047).';

  @override
  String get invocation =>
      'zfa tdd make [<behavior-id>] [--feature <name>] '
      '[--project <path>] [--zfa-bin <path>] '
      '[--author --finders-file <path>] [--born-green]';

  @override
  Future<void> run() => runWithVerdictEnvelope(this, _verdict, _run);

  Future<void> _run() async {
    final summaryPrinter = MakeSummaryPrinter(verdict: _verdict);
    final driver = MakeDriver(
      plugin: plugin,
      summaryPrinter: summaryPrinter,
      argResults: argResults,
    );
    final state = await driver.run();
    if (state == null) return;
    await MakeGenerator(
      plugin: plugin,
      summaryPrinter: summaryPrinter,
      argResults: argResults,
    ).run(state);
  }

  /// Static forwarder for tests that reference
  /// [MakeTestRunner.missingBuildersForBuildStep] via [MakeCommand].
  @visibleForTesting
  static List<RegisteredBuilder>? missingBuildersForBuildStep({
    required GenerationStep step,
    required List<String> stepArgs,
    required String projectRoot,
  }) => MakeTestRunner.missingBuildersForBuildStep(
    step: step,
    stepArgs: stepArgs,
    projectRoot: projectRoot,
  );
}
