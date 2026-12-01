// Target-test runner + suite-regression scoping for `zfa tdd make` (issue #2250).
library;

import 'package:path/path.dart' as p;

import '../models/generation_plan.dart';
import '../models/red_classification.dart';
import '../services/pipeline_runner.dart';
import '../services/runner.dart';
import '../services/suite_guard.dart';
import '../tdd_plugin.dart';
import '../../../commands/build_command.dart' show BuildCommand;
import '../../../core/dependencies/builder_dependency_preflight.dart';

class MakeTestRunner {
  const MakeTestRunner();

  /// The per-behavior guard for the make plan's terminal `build` step
  /// (issue #737). Returns the passing target-test [RunRecord] when the
  /// tolerance engages, null otherwise (the honest `generation-error`
  /// stop stands).
  ///
  /// The plan's terminal `build` step validates the WHOLE project, so
  /// its non-zero exit can reflect pre-existing red suite state or
  /// build-config noise rather than this behavior's generation. The
  /// tolerance engages only when ALL of the following hold:
  ///
  ///   - the pipeline failed at the plan's TERMINAL step (an earlier
  ///     failure means real generation work never ran — no tolerance);
  ///   - that step is a `build` step (the #737 scope: the make plan's
  ///     build/guard logic only);
  ///   - the failed step's output carries NO analyzer ERRORS (issue
  ///     #942): `dart analyze` error lines mean the generated tree does
  ///     not compile — the behavior test can pass only because nothing
  ///     exercises the broken files. Tolerating that would green-wash
  ///     the make; the honest stop stands instead;
  ///   - the CURRENT behavior's own test — the profile `single`
  ///     command, e.g. `dart test test/tdd/u3_test.dart` — runs and
  ///     passes right now (the same per-behavior check the TDD loop is
  ///     built on; it also compiles the scaffolded subject, so broken
  ///     generated code still fails here).
  ///
  /// Anything else (launch failure, red target test, non-build step)
  /// returns null: safe-failure, never a silent pass.
  Future<RunRecord?> toleratedTerminalBuildFailure({
    required SingleTestRunner runner,
    required GenerationPlan plan,
    required PipelineResult result,
    required String singleTemplate,
    String? fileTemplate,
    required String testPath,
    required String testName,
    required String workingDirectory,
  }) async {
    final idx = result.firstFailureIndex;
    if (idx < 0 || idx != plan.steps.length - 1) return null;
    final args = plan.steps[idx].args;
    if (args.isEmpty || args.first != 'build') return null;
    // Issue #942: a failed build whose analyze stage reports ERRORS is
    // not tolerable noise — the generated tree does not compile. The
    // behavior's own test passing proves nothing here (nothing may
    // exercise the broken files), so the tolerance must refuse and keep
    // the honest `generation-error` stop. Warnings/info/build-config
    // noise still tolerable (the #737 scope).
    final buildOutput = result.steps[idx].output;
    if (BuildCommand.analyzeReportsError(buildOutput)) {
      final errorLines = BuildCommand.countAnalyzerErrors(buildOutput);
      print(
        '   terminal build step failed with $errorLines analyzer error(s) '
        '— a non-compiling generated tree is not tolerable noise '
        '(issue #942): the per-behavior guard refuses the tolerance.',
      );
      return null;
    }
    final run = await runTargetTest(
      runner: runner,
      singleTemplate: singleTemplate,
      fileTemplate: fileTemplate,
      testPath: testPath,
      testName: testName,
      workingDirectory: workingDirectory,
    );
    if (!run.startedProcess || run.exitCode != 0) return null;
    return run;
  }

  // The errors-only analyze gate (issue #1407): the make's interpretation
  // of the terminal build step's analyze verdict reads the gate's own line
  // through `BuildCommand.analyzeGateWarningsOnlyRefusal` /
  // `BuildCommand.logAnalyzeGateRefusal` (issue #1472 moved both onto
  // `BuildCommand`, the shared #1035 parser home, so the make's and the
  // refactor pass registry's readers cannot drift apart), and the
  // `analyze-gate:` profile opt-in through `TddProfileKeys.warningsBlocking`.

  /// Issue #1530 (FR-008): the `green-with-failed-build` receipt's
  /// warnings block — the tolerated class is never a quiet default.
  /// Prints the analyzer `warning -` lines from the failed build output
  /// verbatim (the #1407 presentation contract: a capped sample plus a
  /// remainder count so the transcript stays readable), or an explicit
  /// no-warnings line when the output carries none (the build failed
  /// for another reason). Print-only: the #942/#737 grading that chose
  /// this path is untouched.
  static void printToleratedBuildWarnings(String buildOutput) {
    final warningLines = RegExp(
      r'^\s*warning\s*-\s.*$',
      multiLine: true,
    ).allMatches(buildOutput).map((m) => m.group(0)!.trim()).toList();
    if (warningLines.isEmpty) {
      print(
        '   no analyzer warnings reported — the build failed for '
        'another reason (see output above).',
      );
      return;
    }
    print('   analyzer warnings in the failed build output (verbatim):');
    const maxLogged = 10;
    for (final line in warningLines.take(maxLogged)) {
      print('   $line');
    }
    final remainder = warningLines.length - maxLogged;
    if (remainder > 0) {
      print('   ... $remainder more warning(s)');
    }
  }

  /// Issue #1551: whether [args] IS the plan's composition step — the
  /// spec-052 composition lane's argv shape `['tdd', 'compose', <id>,
  /// '--feature', <f>]` (generation_planner.dart branch 3b; the same argv
  /// CompositionPlanner emits through make's #642 fallback).
  static bool isCompositionStepArgs(List<String> args) =>
      args.length >= 2 && args[0] == 'tdd' && args[1] == 'compose';

  /// Issue #1551: whether the failed composition step's own output
  /// carries the compose command's machine summary line naming the
  /// `no-green-units` outcome (compose_command.dart's fail-closed anchor
  /// discovery) FOR [behaviorId] — the UNMET PRECONDITION verdict, as
  /// opposed to any other compose failure (a misfire, a missing anchor
  /// artifact), which keeps the honest `generation-error` grading.
  ///
  /// The summary's `behavior=` field is bound to the behavior being made:
  /// the verdict must be THIS behavior's own precondition, so a summary
  /// naming any other behavior is not a match — the classification stays
  /// exact rather than routing on any no-green-units line in the tail.
  static RegExp composeNoGreenUnitsSummaryFor(String behaviorId) => RegExp(
    '^compose: behavior=${RegExp.escape(behaviorId)} '
    r'outcome=no-green-units(?:\s|$)',
    multiLine: true,
  );

  static bool composeOutputReportsNoGreenUnits(
    String composeOutput,
    String behaviorId,
  ) => composeNoGreenUnitsSummaryFor(behaviorId).hasMatch(composeOutput);

  /// The issue #1402 targeted remedy (the issue's minimum expected fix):
  /// the exact sentence an agent hand-driving the cycle needs.
  static const String plainNameRemedy =
      '   --> fix: test name must contain the behavior description '
      'verbatim — rename the test(...) to embed it (issue #1402).';

  /// package:test's exit code when the runner executed zero tests
  /// (`--plain-name` / `--name` matched nothing) — issue #1402.
  static const int exitCodeNoTests = 79;

  /// The runner's no-tests signature (issue #1402): `dart test` /
  /// `flutter test` exit 79 with a "No tests ran." transcript when the
  /// `--plain-name` filter matched zero tests.
  ///
  /// Scoped to the make command's own target-test invocations — the
  /// `--plain-name` flag semantics and the verify-red logic are untouched.
  static bool noTestsRan(RunRecord run) =>
      run.startedProcess &&
      run.exitCode == exitCodeNoTests &&
      run.output.contains('No tests ran');

  /// Run the behavior's target test through the profile `single` template
  /// with the issue #1402 zero-match guard.
  ///
  /// `--plain-name` is a literal SUBSTRING match against the OUTER
  /// test(...) name; a hand-edited test whose name no longer embeds the
  /// behavior description verbatim matches ZERO tests, the runner exits
  /// 79 ("No tests ran"), and the transcript proves nothing about the
  /// behavior. Left alone, the drift check grades the phantom as "still
  /// red" and spends generation the post-run can never observe — the
  /// issue's silent exit-79 dead-end.
  ///
  /// When the single run carries the zero-match signature (only for a
  /// template that actually carries `--plain-name`):
  ///   1. WARN — name the mismatch and the exact resolved command;
  ///   2. fall back to the WHOLE target file through the profile's `file:`
  ///      template so the caller grades real evidence (the drift check
  ///      then re-certifies red/green from an honest transcript);
  ///   3. when the fallback is unavailable (no `file:` template) or ALSO
  ///      runs zero tests, emit the targeted remedy and return the
  ///      ORIGINAL zero-match record — callers keep today's honest
  ///      grading, now with the diagnosis printed.
  Future<RunRecord> runTargetTest({
    required SingleTestRunner runner,
    required String singleTemplate,
    String? fileTemplate,
    required String testPath,
    required String testName,
    required String workingDirectory,
    Duration? timeout,
  }) async {
    final run = await runner.runSingle(
      singleTemplate: singleTemplate,
      testPath: testPath,
      testName: testName,
      workingDirectory: workingDirectory,
      timeout: timeout,
    );
    if (!singleTemplate.contains('--plain-name') || !noTestsRan(run)) {
      return run;
    }
    final display = singleTemplate
        .replaceAll('{file}', testPath)
        .replaceAll('{name}', testName);
    print(
      '   issue #1402: --plain-name matched ZERO tests — the outer '
      'test(...) name does not contain the behavior description verbatim '
      '(command: `$display`).',
    );
    final fallback = fileTemplate;
    if (fallback == null || fallback.trim().isEmpty) {
      print(plainNameRemedy);
      return run;
    }
    final resolvedFallback = fallback
        .replaceAll('{file}', testPath)
        .replaceAll('{name}', testName);
    print('   falling back to the whole target file: $resolvedFallback');
    final fileRun = await runner.runSingle(
      singleTemplate: fallback,
      testPath: testPath,
      testName: testName,
      workingDirectory: workingDirectory,
      timeout: timeout,
    );
    if (!fileRun.startedProcess) {
      print(
        '   the whole-file fallback did not start (`$resolvedFallback`): '
        '${fileRun.output}',
      );
      print(plainNameRemedy);
      return run;
    }
    if (noTestsRan(fileRun)) {
      print(plainNameRemedy);
      return run;
    }
    return fileRun;
  }

  /// The missing-builder-dependency classifier for a failed plan step
  /// (issue #1322). Returns the missing builder registrations when ALL of
  /// the following hold, null otherwise (the caller keeps the existing
  /// grading):
  ///
  ///   - the failed step IS a plan `build` step ([stepArgs] starts with
  ///     `build`) — only build failures can carry the missing-builder
  ///     class;
  ///   - the step actually failed (non-zero exit);
  ///   - the shared classifier diagnoses a builder registered in
  ///     build.yaml whose package is not resolvable in
  ///     `.dart_tool/package_config.json` (corroborated by build_runner's
  ///     unknown-builder signal in the captured step output).
  static List<RegisteredBuilder>? missingBuildersForBuildStep({
    required GenerationStep step,
    required List<String> stepArgs,
    required String projectRoot,
  }) {
    if (stepArgs.isEmpty || stepArgs.first != 'build') return null;
    if (step.exitCode == 0) return null;
    final missing = BuilderDependencyPreflight.missingBuildersForFailedBuild(
      projectRoot: projectRoot,
      buildOutput: step.output,
    );
    return missing.isEmpty ? null : missing;
  }

  /// The behavior description the planner will see — the record's own
  /// parsing contract ([ArtifactRecord.descriptionSegment]): the
  /// description segment with any legacy `<id> — ` echo stripped
  /// (bug #871). Issue #873: stripping is canonical so the planner
  /// never reads the behavior's own id as an entity name.
  String descriptionFor(ArtifactRecord record) => record.descriptionSegment;

  /// The target name parsed from the runnable name's description
  /// segment. For entity-bearing descriptions like "create entity
  /// User with email" the planner derives the entity name itself.
  String? targetFor(ArtifactRecord record) {
    final desc = descriptionFor(record);
    // For behaviors whose description names a target, return it.
    // Otherwise null and let the planner decide.
    final m = RegExp(r'entity\s+([A-Z][A-Za-z0-9_]*)').firstMatch(desc);
    if (m != null) return m.group(1);
    return null;
  }

  /// The runnable test name for `--plain-name` matching — the record's
  /// own contract ([ArtifactRecord.plainTestName]): the last segment with
  /// any legacy `<id> — ` echo stripped (bug #871), so both the legacy
  /// and the re-rendered test-file shapes substring-match.
  String runnableNameOf(ArtifactRecord record) => record.plainTestName;

  /// The NEW failures (guard − baseline, by name) that THIS make can
  /// be held responsible for (issue #731). A new failing identifier is
  /// a regression only when
  ///
  ///   - it lives in the current behavior's own test file — the file
  ///     this make owns, so any new red in it is this make's doing; or
  ///   - its file had NO failures at baseline — the whole file was
  ///     passing before this make, so a red there is a genuine
  ///     collateral regression.
  ///
  /// Failures confined to a file that was ALREADY red at baseline
  /// belong to a pre-existing red behavior (e.g. an acceptance test
  /// deferred to phase 2). Such a behavior stays red across the whole
  /// cycle by design, and its failing-test identifier may even vary
  /// between the two suite runs (dynamic test names), so it never
  /// blocks this make: if only the current behavior's test passes,
  /// the make certifies green/skipped regardless of other behaviors
  /// being red.
  List<String> regressionsAttributableToThisMake({
    required SuiteSnapshot baseline,
    required List<String> newFailures,
    required String testPath,
  }) {
    final baselineRedFiles = baseline.failedTests.map(testFileOf).toSet();
    final regressed = <String>[];
    for (final id in newFailures) {
      final file = testFileOf(id);
      final inCurrentBehaviorFile = sameTestFile(testPath, file);
      final fileWasAlreadyRed = baselineRedFiles.any(
        (redFile) => sameTestFile(file, redFile),
      );
      if (inCurrentBehaviorFile || !fileWasAlreadyRed) {
        regressed.add(id);
      }
    }
    return regressed;
  }

  /// The test-file path embedded in a failing-test identifier (or in a
  /// target test path). Handles the three shapes the suite transcript
  /// produces:
  ///
  ///   - progress lines: `test/foo_test.dart: group name test name`
  ///     (everything before the first `:` is the file);
  ///   - load failures: `loading test/foo_test.dart`;
  ///   - target test paths, which are already bare file paths.
  String testFileOf(String id) {
    var s = id.trim();
    const loading = 'loading ';
    if (s.startsWith(loading)) s = s.substring(loading.length);
    final idx = s.indexOf(':');
    if (idx > 0) s = s.substring(0, idx);
    return s.trim();
  }

  /// Project-relative POSIX normalization (spec 1529): the form the
  /// write probe reports and the scoped guard command appends — absolute
  /// or backslash-shaped inputs collapse to one comparable form.
  static String relPosix(String path, String from) {
    final rel = p.isAbsolute(path) ? p.relative(path, from: from) : path;
    return p.normalize(rel).replaceAll('\\', '/');
  }

  /// Whether two test-file paths denote the same file. Paths compared
  /// may mix absolute target paths with runner-printed relative ones,
  /// so the match is a boundary-aware suffix match (the `/` boundary
  /// keeps `xu2_test.dart` from matching `u2_test.dart`).
  bool sameTestFile(String a, String b) {
    final x = a.replaceAll(r'\', '/');
    final y = b.replaceAll(r'\', '/');
    return x == y || x.endsWith('/$y') || y.endsWith('/$x');
  }
}
