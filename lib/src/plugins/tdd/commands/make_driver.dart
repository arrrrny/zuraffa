// First half of the `zfa tdd make` run (issue #2250 decomposition):
// resolve target, certify-red precondition, author/born-green/vacuous
// gates, drift check, and the pre-run suite baseline. The second half
// (generation + guard + green evidence) lives in make_generator.dart.
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../../../cli/exit_protocol.dart';

import '../models/generation_plan.dart';
import '../models/red_classification.dart';
import '../services/born_green.dart';
import '../services/dependency_override_preflight.dart';
import '../services/subject_shape.dart';
import '../services/cycle_log.dart';
import '../services/feature_path_resolver.dart';
import '../services/generation_planner.dart';
import '../services/hand_delta_receipt.dart';
import '../services/make_interrupt.dart';
import '../services/nuance_receipts.dart';
import '../services/pipeline_runner.dart';
import '../services/red_classifier.dart';
import '../services/run_baseline_cache.dart';
import '../services/corpus_baseline_cache.dart';
import '../services/run_state_store.dart';
import '../services/skin_authoring.dart';
import '../services/tdd_generation_receipt.dart';
import '../services/runner.dart';
import '../services/test_list_reader.dart';
import '../services/suite_guard.dart';
import '../services/tdd_timeout.dart';
import '../services/contract_blocked_receipt.dart';
import '../services/hand_surface.dart';
import '../services/vacuous_guard.dart';
import '../services/scalar_dummy_subject.dart';
import '../services/widget_scaffold.dart';
import '../tdd_plugin.dart';
import '../../../core/project/project_root.dart';
import 'make_drift_checker.dart';
import 'make_evidence_checker.dart';
import 'make_summary_printer.dart';
import 'make_target_resolver.dart';
import 'make_test_runner.dart';
import 'make_driver_result.dart';

class MakeDriver {
  MakeDriver({
    required this.plugin,
    required this.summaryPrinter,
    required this.argResults,
  });

  final TddPlugin plugin;
  final ArgResults? argResults;
  final MakeSummaryPrinter summaryPrinter;
  final MakeTargetResolver resolver = MakeTargetResolver(
    evidence: MakeEvidenceChecker(),
  );
  final MakeEvidenceChecker evidence = MakeEvidenceChecker();
  final MakeDriftChecker drift = MakeDriftChecker();
  final MakeTestRunner testRunner = MakeTestRunner();

  Future<MakeDriverResult?> run() async {
    final rest = argResults?.rest ?? const <String>[];
    final behaviorId = rest.isNotEmpty ? rest.first : null;
    final featureFlag = argResults?['feature'] as String?;
    if (featureFlag != null && featureFlag.isNotEmpty) {
      try {
        _validateFeatureSegment(featureFlag);
      } on UsageException catch (e) {
        print('zfa tdd make: ${e.message}');
        summaryPrinter.printSummary(
          behavior: behaviorId ?? '-',
          outcome: MakeOutcome.runnerError,
          feature: 'unknown',
        );
        exitCode = 1;
        return null;
      }
    }
    final projectFlag = argResults?['project'] as String?;
    final cwd = projectFlag != null && projectFlag.isNotEmpty
        ? p.absolute(projectFlag)
        : ProjectRoot.find(anchorDir: 'specs');

    // Issue #1471: the --feature reference may name a bug directory
    // (`.specify/bugs/<slug>`) that lives outside `specs/`. The canonical
    // NAME labels the summary lines; the canonical REFERENCE is what a
    // spawned child (`zfa tdd view ... --feature`) must resolve back.
    final resolvedFeature = featureFlag != null && featureFlag.isNotEmpty
        ? TddFeaturePaths.resolveWithPin(
            projectRoot: cwd,
            featureRef: featureFlag,
          )
        : null;
    final featureRef = resolvedFeature?.ref ?? featureFlag;
    final featureLabel = resolvedFeature?.name ?? featureFlag;

    // -----------------------------------------------------------------
    // Issue #1303 preflight: a stale `dependency_overrides` path entry
    // makes every pipeline step die with a raw version-solving dump
    // buried mid-log, and the clean-cache retry burns a full rebuild on
    // a resolution error no cache clean can fix. Validate every
    // override path BEFORE anything spawns; refuse with the honest
    // drift verdict (exit 3) instead.
    // -----------------------------------------------------------------
    final overrideReport = await DependencyOverridePreflight(
      projectRoot: cwd,
    ).check();
    if (!overrideReport.ok) {
      final behavior = behaviorId ?? '-';
      for (final finding in overrideReport.findings) {
        print(DependencyOverridePreflight.findingLine(finding));
      }
      print('$kOverrideFixLine `zfa tdd make`');
      summaryPrinter.printSummary(
        behavior: behavior,
        outcome: MakeOutcome.preflightRed,
        feature: featureLabel ?? 'unknown',
      );
      exitCode = 3;
      return null;
    }

    final zfaBinFlag = argResults?['zfa-bin'] as String?;
    final suiteBaselineFlag = argResults?['suite-baseline'] as String?;
    // Issue #1374: the constrained-agent escape hatch for the live
    // baseline branch below.
    final baselineScope = argResults?['baseline-scope'] as String?;
    if (baselineScope != null) {
      final scopeNorm = p.normalize(baselineScope);
      if (p.isAbsolute(scopeNorm) ||
          scopeNorm == '..' ||
          scopeNorm.startsWith('../')) {
        print(
          'zfa tdd make: --baseline-scope must be a directory relative to '
          'the project root (got "$baselineScope")',
        );
        exitCode = ExitProtocol.usage;
        return null;
      }
    }
    final suiteBaselinePath =
        suiteBaselineFlag != null && suiteBaselineFlag.isNotEmpty
        ? suiteBaselineFlag
        : null;

    // Bug #742: the --timeout override — one uniform deadline for every
    // subprocess this command spawns (single test, suite, pipeline steps).
    Duration? timeoutOverride;
    try {
      timeoutOverride = parseTddTimeoutMinutes(
        argResults?['timeout'] as String?,
      );
    } on TddTimeoutFormatException catch (e) {
      print('zfa tdd make: ${e.message}');
      summaryPrinter.printSummary(
        behavior: behaviorId ?? '-',
        outcome: MakeOutcome.runnerError,
        feature: featureLabel ?? 'unknown',
      );
      exitCode = 1;
      return null;
    }

    final runner = const SingleTestRunner();
    final planner = const GenerationPlanner();
    final pipelineRunner = const PipelineRunner();
    final guard = const SuiteGuard();

    // ---------------------------------------------------------------
    // 1. Resolve the target from the registry (FR-001, FR-002).
    // ---------------------------------------------------------------
    ResolvedTarget target;
    try {
      target = await resolver.resolveTarget(cwd, behaviorId, featureFlag);
    } on MakeResolutionError catch (e) {
      print('zfa tdd make: ${e.message}');
      summaryPrinter.printSummary(
        behavior: behaviorId ?? '-',
        outcome: e.outcome,
        feature: e.feature ?? featureLabel ?? 'unknown',
      );
      exitCode = 1;
      return null;
    }
    final record = target.record;
    print('zfa tdd make: behavior ${record.behaviorId}');
    print('   feature: ${target.featureName}');
    print('   test: ${record.testPath}');

    // ---------------------------------------------------------------
    // Issue #1398: the write-ahead interrupt marker. Read the PREVIOUS
    // make's crash record BEFORE overwriting it with this make's own —
    // read-before-overwrite is the only discrimination needed (a make
    // never adopts its own marker; the recorded pid is auditability
    // only, never a liveness probe). The marker lands BEFORE any work
    // that can mutate the subject, so a make killed mid-flight leaves
    // the durable "I was here, I did not finish" record the resume
    // needs to tell the honest crash class from a dishonest hand-edit.
    // ---------------------------------------------------------------
    final interruptMarker = MakeInterruptMarker(featureDir: target.featureDir);
    final interruptedRecovery =
        await interruptMarker.pendingFor(record.behaviorId) != null;
    summaryPrinter.interruptMarker = interruptMarker;
    // Issue #1669: capture the crash provenance and the drift context the
    // summary funnel reads at clear time — `_printSummary` is sync and
    // must not re-resolve the target to compare the on-disk subject
    // against the certified hash.
    summaryPrinter.interruptInherited = interruptedRecovery;
    summaryPrinter.interruptDriftContext = (cwd, target.featureDir, record);
    try {
      await interruptMarker.begin(behavior: record.behaviorId);
    } on FileSystemException catch (e) {
      // Best-effort by contract (issue #1398 review): a marker-write
      // failure (read-only feature dir, disk full) must not escape run()
      // as a raw stack trace — that bypasses the FR-010 summary funnel
      // (no summary line, no envelope verdict, no clear). Warn and run
      // WITHOUT this make's own write-ahead record: a mid-flight death of
      // THIS run then reads as absence on resume, while a surviving
      // PREVIOUS crash marker keeps its adoption arm below.
      print(
        '   interrupt marker: write failed (${e.message}) — proceeding '
        'WITHOUT the write-ahead crash record; a mid-flight death of '
        'this make will read as absence on resume (no adoption).',
      );
    }
    if (interruptedRecovery) {
      print(
        '   interrupt marker: the previous make of "${record.behaviorId}" '
        'died mid-flight (issue #1398) — its subject mutation is the '
        "driver's own half-made work, distinguishable from a hand-edit.",
      );
    }

    final testPath = p.isAbsolute(record.testPath)
        ? record.testPath
        : p.join(cwd, record.testPath);
    final testName = testRunner.runnableNameOf(record);

    // ---------------------------------------------------------------
    // 2. Precondition: certified-red evidence (FR-001, US2.AC1).
    //    Issue #1258: under --author a SCAFFOLDED target may still earn
    //    its certified red below — the authored red is appended to the
    //    cycle-log BEFORE any generation — so the refusal defers to the
    //    authoring block for exactly that shape (and only that shape:
    //    the block itself re-checks the marker).
    //    Issue #1411: under --born-green the refusal defers to the
    //    born-green transition block — the hand-first ordering's
    //    explicit recovery — and the plain refusal OFFERS the exact
    //    `--born-green` command when the attested hand-first shape
    //    (marker absent + header present) is on disk.
    // ---------------------------------------------------------------
    final authorMode = argResults?['author'] as bool? ?? false;
    final bornGreenFlag = argResults?['born-green'] as bool? ?? false;
    final findersFileFlag = argResults?['finders-file'] as String?;
    final authorTestFile = File(testPath);
    final testIsScaffolded =
        authorTestFile.existsSync() &&
        contentIsScaffolded(await authorTestFile.readAsString());
    final certifiedRed = await evidence.hasCertifiedRed(
      target.featureDir,
      record.behaviorId,
    );
    // Issue #1411: the hand-first shape probe over the CURRENT test
    // bytes — captured once (null when the file is missing/unreadable)
    // and shared by the offer below and the transition block.
    String? handFirstTestContent;
    if (!certifiedRed && authorTestFile.existsSync()) {
      try {
        handFirstTestContent = await authorTestFile.readAsString();
      } on FileSystemException {
        handFirstTestContent = null;
      }
    }
    final handFirstAttested =
        handFirstTestContent != null &&
        !contentCarriesVacuousGuardMarker(handFirstTestContent) &&
        contentCarriesHandStepHeader(handFirstTestContent, record.behaviorId);
    if (!certifiedRed && !(authorMode && testIsScaffolded) && !bornGreenFlag) {
      // Issue #1589: the contract lane's BLOCKED verdict accepted as the
      // precondition state it IS — a parked contract (receipt on disk)
      // whose watched world is UNCHANGED since the verdict says so plainly:
      // implement seam first. The old refusal here dead-ended the
      // documented resume path — it demanded certified red that
      // verify-red is FORBIDDEN to write for a contract (issue #1007),
      // so make and verify-red waited on each other forever. The arm is
      // fail-open: any change signal since the verdict (the #1544 watch
      // set — the seam file, the contract row, the implementation), a
      // missing/unreadable receipt, or a non-contract target falls
      // through to the existing refusal — an in-progress unblock or a
      // stale receipt never gets misdirected, and the #1542 born-green
      // attestation stays the sanctioned recovery for the satisfied
      // contract. No state advances, no evidence is written: the verdict,
      // the contract lane and the state machine are untouched.
      final rowKindQuiet = await evidence.rowKindQuiet(
        target.featureDir,
        record.behaviorId,
      );
      if (rowKindQuiet == BehaviorKind.contract) {
        final blockedRead = ContractBlockedReceiptStore(projectRoot: cwd)
            .readWithPath(
              behaviorId: record.behaviorId,
              feature: target.featureName,
            );
        final blockedAt = blockedRead == null
            ? null
            : DateTime.tryParse(blockedRead.receipt.blockedAt);
        if (blockedRead != null &&
            blockedAt != null &&
            await evidence.blockedWorldUnchangedSince(
              blockedAt,
              projectRoot: cwd,
              featureDir: target.featureDir,
              testPath: testPath,
            )) {
          // Issue #1625: the printed seam is resolved subject-first (the
          // implementation seam the contract test imports, not the
          // generated test) and the wire example only prints when the
          // traced entity exists — the same hand-surface resolution the
          // run driver's blocked stops use.
          final seamPath = HandSurface.seamPathFor(
            projectRoot: cwd,
            feature: target.featureName,
            behaviorId: record.behaviorId,
          );
          // The path the receipt was READ from — a legacy (pre-#1997)
          // receipt is adopted under its feature-less name, so the
          // namespaced path is not always the file that answered.
          final receiptPath = p
              .relative(blockedRead.path, from: cwd)
              .replaceAll(r'\', '/');
          print(
            'zfa tdd make: behavior "${record.behaviorId}" is a BLOCKED '
            'contract (verdict receipt $receiptPath, issue #1007) — '
            'implement seam first: there is no certified red to make '
            'from, and the contract lane never certifies one.',
          );
          print(
            '   ${HandSurface.hintLine(behaviorId: record.behaviorId, seamPath: seamPath, contract: record.sourceCriterion, projectRoot: cwd)} — '
            'once the implementation satisfies the contract, re-run '
            '`zfa tdd verify-red ${record.behaviorId}` (it reports the '
            'contract satisfied and the run unblocks the cycle).',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.implementSeamFirst,
            feature: target.featureName,
          );
          exitCode = 1;
          return null;
        }
      }
      print(
        'zfa tdd make: behavior "${record.behaviorId}" has no certified-red '
        'evidence in cycle-log.md. Run `zfa tdd verify-red '
        '${record.behaviorId}` first.',
      );
      // Issue #1411: the born-green OFFER. The refusal keeps its
      // original first line (the red-first remedy stands for the
      // red-first ordering); the offer names the exact recovery command
      // when the attested hand-first shape is on disk (compare issue
      // #1373's UX gap).
      if (handFirstAttested) {
        print(
          '   born-green hand transition (issue #1411): the test carries '
          'the ${record.behaviorId}:hand attestation and the vacuous-guard '
          'marker is absent — if the designed hand step was completed '
          'before the first red certification (the target test passes '
          'now), certify green with:',
        );
        print('   --> zfa tdd make ${record.behaviorId} --born-green');
      }
      summaryPrinter.printSummary(
        behavior: record.behaviorId,
        outcome: MakeOutcome.notCertifiedRed,
        feature: target.featureName,
      );
      exitCode = 1;
      return null;
    }

    // ---------------------------------------------------------------
    // 3. Load the profile (single + suite) — misfire-stop U30.
    // ---------------------------------------------------------------
    String singleTemplate;
    String suiteTemplate;
    try {
      singleTemplate = await runner.loadSingleTemplate(workingDirectory: cwd);
      suiteTemplate = await runner.loadSuiteTemplate(workingDirectory: cwd);
    } on StateError catch (e) {
      print(e.message);
      summaryPrinter.printSummary(
        behavior: record.behaviorId,
        outcome: MakeOutcome.runnerError,
        feature: target.featureName,
      );
      exitCode = 1;
      return null;
    }
    // Issue #1402: the whole-file fallback template. OPTIONAL by design:
    // a profile without a `file:` key degrades to the remedy-only path —
    // the zero-match guard never fabricates a runner invocation.
    String? fileTemplate;
    try {
      fileTemplate = await runner.loadFileTemplate(workingDirectory: cwd);
    } on StateError {
      fileTemplate = null;
    }

    // ---------------------------------------------------------------
    // 3a. Sanctioned skin-authoring transition (issue #1258). A
    //     SCAFFOLDED widget test — the `zfa:tdd: scaffolded` marker —
    //     could never reach green: gen emits placeholder finders, the
    //     refusal demanded a replacement NO command performed, and
    //     hand-editing a registry-owned test is an out-of-contract
    //     mutation (no receipt, no adopt path, replay divergence).
    //     Under --author the make performs the transition through the
    //     pipeline, in order:
    //       (a) replace the scaffolded scenario block with the
    //           author-supplied concrete finders (--finders-file) and
    //           clear the marker ([SkinAuthoring]);
    //       (b) re-certify red-before-green HONESTLY — the authored
    //           test must FAIL right now, and only an assertion-
    //           classified red certifies (the same discipline as
    //           verify-red's classify gate); the born-green vacuity
    //           (the authored test passing against the certified-red
    //           subject shape, issue #1036 class) and any compile/load
    //           failure restore the scaffolded bytes and refuse —
    //           safe-failure, never a silent pass;
    //       (c) append the authored red evidence to the cycle-log and
    //           write the hand-delta receipt into the feature's
    //           provenance ledger (the realize --scaffold pattern);
    //       (d) fall through with the marker cleared — the certified-red
    //           precondition above now passes on the authored red, and
    //           the normal make flow (drift check → plan → generation →
    //           green) resumes so the run driver no longer stops at
    //           `<id>:make`.
    //     Without --author the 3b refusal below stands unchanged.
    // ---------------------------------------------------------------
    if (authorMode) {
      if (!testIsScaffolded) {
        print(
          'zfa tdd make: behavior "${record.behaviorId}" test carries no '
          'scaffold marker ($scaffoldedMarker) — --author transitions a '
          'SCAFFOLDED skin test to concrete finders, and there is nothing '
          'to author here. Re-run make without --author.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      if (findersFileFlag == null || findersFileFlag.isEmpty) {
        print(
          'zfa tdd make: --author requires --finders-file <path> — the '
          'author-supplied concrete finders (find.text / find.byType ... '
          'statements) that replace the scaffolded placeholder block.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      final findersFile = File(findersFileFlag);
      if (!findersFile.existsSync()) {
        print(
          'zfa tdd make: --finders-file not found: $findersFileFlag. '
          '--> fix: pass the path of the file holding the author-'
          'supplied concrete finders.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      final authorFinders = await findersFile.readAsString();
      final originalContent = await authorTestFile.readAsString();
      final String patchedContent;
      try {
        patchedContent = SkinAuthoring.patchedContent(
          testContent: originalContent,
          authorFinders: authorFinders,
        );
      } on SkinAuthoringException catch (e) {
        print('zfa tdd make: authoring refused — ${e.message}');
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      // (a) The registry-owned test is mutated HERE — inside the
      //     pipeline, receipted below — never by hand.
      await authorTestFile.writeAsString(patchedContent);
      print(
        '   skin authoring (issue #1258): scaffolded placeholder block '
        'replaced with concrete finders from $findersFileFlag — '
        're-certifying red-before-green',
      );

      // (b) Honest red-before-green: the authored test must fail NOW
      //     (the view is still the inert certified-red subject).
      final authoringRun = await testRunner.runTargetTest(
        runner: runner,
        singleTemplate: singleTemplate,
        fileTemplate: fileTemplate,
        testPath: testPath,
        testName: testName,
        workingDirectory: cwd,
        timeout: timeoutOverride,
      );
      final authoringClass = classify(authoringRun);
      if (authoringClass != RedClassification.assertion) {
        await authorTestFile.writeAsString(originalContent);
        if (authoringRun.timedOut) {
          // Issue #1921: the killed child never observed the scenario, so
          // the refusal must name the deadline as infrastructure — blaming
          // the supplied finders sends the author chasing a problem that
          // is not theirs.
          final deadline = timeoutOverride ?? TddTimeouts.defaultSingleTest;
          print(
            'zfa tdd make: skin authoring could not re-certify behavior '
            '"${record.behaviorId}" — the authored-test run TIMED OUT '
            'after ${formatTddTimeout(deadline)} (infrastructure deadline '
            'exceeded, not a finding about the supplied finders). The '
            'scaffolded test was restored byte-identical; re-run with a '
            'larger --timeout <minutes> on a loaded host.',
          );
          print('   ${authoringRun.output.split('\n').first}');
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.timeout,
            feature: target.featureName,
          );
          exitCode = 1;
          return null;
        }
        final why = authoringClass == RedClassification.unexpectedGreen
            ? 'the authored test PASSES against the certified-red subject '
                  'shape — the born-green vacuity (issue #1036 class): the '
                  'supplied finders are satisfiable by the inert stub and '
                  'prove nothing about the scenario'
            : 'the authored test did not certify an honest red '
                  '(classification: ${authoringClass.label})';
        print(
          'zfa tdd make: skin authoring refused for behavior '
          '"${record.behaviorId}" — $why. The scaffolded test was '
          'restored byte-identical; supply scenario-failing concrete '
          'finders in --finders-file (hoist any out-of-reach symbol via an '
          '// import: marker) and re-run.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.scaffolded,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }

      // (c) The authored red is honest: append it (the certified-red
      //     precondition above re-reads the log) and write the hand-delta
      //     receipt into the provenance ledger.
      final redEvidence = failingAssertionOf(authoringRun.output);
      await CycleLog(target.featureDir).append(
        CycleLogEntry(
          behaviorId: record.behaviorId,
          kind: CycleEntryKind.red,
          runnerCommand: authoringRun.command,
          exitCode: authoringRun.exitCode,
          capturedOutput: authoringRun.output,
          classification: FailureClass.assertionFailure,
          redEvidence: redEvidence,
          subjectHash: await drift.subjectHashAt(cwd, record),
          sourceCriterion: record.sourceCriterion,
          testPath: record.testPath,
          timestamp: DateTime.now().toUtc().toIso8601String(),
        ),
      );
      print(
        '   authored red certified (assertion) — red evidence appended to '
        '${TddFeaturePaths.displayDir(cwd: cwd, dir: target.featureDir)}/tdd/cycle-log.md',
      );
      try {
        await NuanceReceipts(
          featureDir: target.featureDir,
          projectRoot: cwd,
        ).record(
          file: p.relative(testPath, from: cwd).replaceAll('\\', '/'),
          reason:
              'skin-authored by zfa tdd make --author (issue #1258): the '
              'scaffolded placeholder finders were replaced with '
              'author-supplied concrete finders and the marker cleared; '
              'the authored red was re-certified before generation',
          adapter: record.behaviorId,
          recordedBy: 'zfa tdd make --author',
        );
        print(
          '   hand-delta receipt recorded in ${TddFeaturePaths.displayDir(cwd: cwd, dir: target.featureDir)}/'
          'tdd/provenance-ledger.json',
        );
      } on NuanceReceiptException catch (e) {
        // The transition is complete and evidenced in the cycle-log, but
        // an unwritten receipt would leave an ungated hand-delta behind —
        // the ledger is the provenance contract. Surface it (safe
        // failure); the next make --author re-records it idempotently.
        print('zfa tdd make: provenance ledger write failed — $e');
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
    }

    // ---------------------------------------------------------------
    // 3b. Scaffolded widget tests cannot certify green (issue #912
    //     defect 3). A generated widget test whose scenario assertions
    //     are still placeholder finders carries the machine-readable
    //     scaffold marker; a green such test proves nothing (a bare
    //     SizedBox() passes it). The behavior is EXCLUDED from
    //     contract-green accounting: refuse with the remedy, exit
    //     non-zero, no green evidence appended.
    // ---------------------------------------------------------------
    final scaffoldCheckFile = File(testPath);
    if (scaffoldCheckFile.existsSync() &&
        contentIsScaffolded(await scaffoldCheckFile.readAsString())) {
      print(
        'zfa tdd make: behavior "${record.behaviorId}" test is SCAFFOLDED '
        '— its scenario assertions are placeholder finders '
        '($scaffoldedMarker, issue #912 defect 3). Replace the '
        'placeholder finders with concrete scenario-derived finders '
        '(find.text / find.byType ...), remove the marker, and re-run '
        'make.',
      );
      summaryPrinter.printSummary(
        behavior: record.behaviorId,
        outcome: MakeOutcome.scaffolded,
        feature: target.featureName,
      );
      exitCode = 1;
      return null;
    }

    // ---------------------------------------------------------------
    // 3b'. Issue #1411: the born-green hand transition — the
    //      no-prior-red analogue of verify-red's --re-certify (issue
    //      #1162). The designed hand step (guide §5a item 1: replace
    //      the vacuous-guard test with real assertions, hand-implement
    //      the subject) may be completed BEFORE the pipeline's first
    //      pass, leaving NO certified red: verify-red grades the
    //      already-passing test unexpected-green and the red-first gate
    //      above refuses — the catch-22 with no supported ordering.
    //      The EXPLICIT --born-green flag certifies green from an
    //      honestly re-run PASSING target test, gated safe-failure-first
    //      on the full hand-first shape:
    //        (a) the test is not vacuous (the vacuous-guard marker is
    //            absent and a real assertion set remains) — the hand
    //            step's test side is DONE;
    //        (b) the test carries the `U<n>:hand` attestation header —
    //            the machine-greppable sibling of the scaffolded /
    //            vacuous-guard markers;
    //        (c) the subject is NOT a born-green placeholder (the
    //            #1036 class: a throwing stub or vacuous scaffold whose
    //            paired test passes proves nothing);
    //        (d) the target test PASSES the honest re-run.
    //      Every failed check refuses with the exact remedy (never a
    //      silent pass); success appends green evidence in the EXISTING
    //      format (the #694/#741 skip pattern: empty generation block,
    //      honest zero suite numbers, subject-hash bound) and exits 0
    //      with the EXPLICIT `born-green` outcome.
    //      With certified red present the flag is INERT — the red-first
    //      ordering owns the behavior unchanged (US2.AC1) — and the
    //      --author flow owns the scaffolded shape above, so the block
    //      requires !authorMode (the authoring block falls through on
    //      success with a stale `certifiedRed` local).
    // ---------------------------------------------------------------
    if (bornGreenFlag && !certifiedRed && !authorMode) {
      final bornTestContent = handFirstTestContent;
      // (a) The vacuity gate: the marker-present (or assertion-free)
      //     test is the hand step's INPUT shape, not its end state.
      if (bornTestContent == null || contentIsVacuousGreen(bornTestContent)) {
        print(
          'zfa tdd make: behavior "${record.behaviorId}" --born-green '
          'refused: the test is VACUOUS-GREEN — the assertion set is '
          'still the UnimplementedError guard (the $vacuousGuardMarker '
          'marker is present), so the designed hand step is not complete '
          '(issue #1411).',
        );
        print(
          '   --> fix: replace the guard with an assertion on the '
          'observable outcome, remove the marker, add the attestation '
          'header, then re-run `zfa tdd make ${record.behaviorId} '
          '--born-green`.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.vacuousGreen,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      // (b) The attestation gate: the header is the hand author's
      //     machine-readable signature that THIS file went through the
      //     designed hand step — without it --born-green would be a
      //     blanket skip-red escape for every never-red behavior.
      if (!contentCarriesHandStepHeader(bornTestContent, record.behaviorId)) {
        print(
          'zfa tdd make: behavior "${record.behaviorId}" --born-green '
          'refused: the test does not carry the <id>:hand attestation '
          'header (issue #1411) — the born-green transition certifies '
          'only the DESIGNED hand step (real outcome assertion, marker '
          'removed, subject hand-implemented).',
        );
        print('   --> fix: add the attestation header line to the test file');
        print('       ${handStepHeader(record.behaviorId)}');
        print(
          '       then re-run `zfa tdd make ${record.behaviorId} '
          '--born-green`.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.notCertifiedRed,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      // (c) The #1036 subject gate: a passing test against a throwing
      //     stub or vacuous scaffold is the born-green vacuity — the
      //     exact class the skip transition refuses.
      final subjectPath = p.isAbsolute(record.subjectPath)
          ? record.subjectPath
          : p.join(cwd, record.subjectPath);
      String? bornSubjectContent;
      try {
        bornSubjectContent = await File(subjectPath).readAsString();
      } on FileSystemException {
        bornSubjectContent = null;
      }
      if (bornSubjectContent != null &&
          subjectIsBornGreenPlaceholder(bornSubjectContent)) {
        print(
          'zfa tdd make: behavior "${record.behaviorId}" --born-green '
          'refused: the subject is still a born-green PLACEHOLDER (a '
          'throwing stub or vacuous scaffold — the issue #1036 class): '
          'the passing test proves nothing about the behavior.',
        );
        print(
          '   --> fix: hand-implement the subject\'s real body, then '
          're-run `zfa tdd make ${record.behaviorId} --born-green`.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.vacuousGreen,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      // (d) The honest evidence run: the transition certifies from the
      //     passing transcript, never from the driver's report.
      final bornRun = await testRunner.runTargetTest(
        runner: runner,
        singleTemplate: singleTemplate,
        fileTemplate: fileTemplate,
        testPath: testPath,
        testName: testName,
        workingDirectory: cwd,
        timeout: timeoutOverride,
      );
      if (bornRun.timedOut) {
        // Bug #742: the killed-child contract — runner-error, never a
        // silent pass.
        print(
          'zfa tdd make: behavior "${record.behaviorId}" — the born-green '
          'evidence run timed out: ${bornRun.output}',
        );
        print(
          '   re-run with a larger --timeout <minutes> if this step '
          'legitimately needs longer.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      if (singleTemplate.contains('--plain-name') &&
          MakeTestRunner.noTestsRan(bornRun)) {
        // Issue #1402: the zero-match guard — no signal, no
        // certification.
        print(
          'zfa tdd make: behavior "${record.behaviorId}" — the born-green '
          'evidence run ran zero tests; the transition cannot be '
          'certified from this transcript.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      if (!bornRun.startedProcess || bornRun.exitCode != 0) {
        // The honest red-first remedy: a failing test is exactly what
        // verify-red certifies — the born-green transition never
        // replaces an earnable red.
        print(
          'zfa tdd make: behavior "${record.behaviorId}" --born-green '
          'refused: the target test FAILS — the born-green hand '
          'transition certifies a genuinely passing test (issue '
          '#1411).',
        );
        print(
          '   --> fix: certify red honestly with `zfa tdd verify-red '
          '${record.behaviorId}` (the red-first ordering), then re-run '
          'make.',
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.notCertifiedRed,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
      print(
        '   born-green hand transition (issue #1411): the target test '
        'passes, the vacuous-guard marker is absent, and the '
        '${record.behaviorId}:hand attestation is present with no prior '
        'red evidence — certifying green from the passing transcript.',
      );
      final bornLog = CycleLog(target.featureDir);
      await bornLog.append(
        CycleLogEntry(
          behaviorId: record.behaviorId,
          kind: CycleEntryKind.green,
          runnerCommand: bornRun.command,
          exitCode: bornRun.exitCode,
          capturedOutput:
              '$bornGreenEvidenceMarker — the designed hand '
              'step was completed before the first red certification '
              '(hand-first ordering); the passing transcript below is the '
              'green evidence bound to the current subject shape.\n'
              '${bornRun.output}',
          redEvidence:
              '$bornGreenEvidenceMarker — no prior red '
              'evidence exists (the hand step preceded the first '
              'certification); green certified from the passing target '
              'test with the vacuous-guard marker absent and the '
              '${record.behaviorId}:hand attestation header present',
          subjectHash: await drift.subjectHashAt(cwd, record),
          sourceCriterion: record.sourceCriterion,
          testPath: record.testPath,
          timestamp: DateTime.now().toUtc().toIso8601String(),
          generationSteps: const [],
          suiteBaselineFailures: 0,
          suiteGuardFailures: 0,
          suiteNewFailures: const [],
        ),
      );
      // Issue #969 T003: the green evidence becomes self-certifying.
      await TddGenerationReceipts.writeBestEffort(
        projectRoot: cwd,
        command: 'tdd make --born-green',
        target: record.behaviorId,
        feature: target.featureName,
        files: {p.join(target.featureDir, 'tdd', 'cycle-log.md'): 'update'},
      );
      // Spec 1423 (the born-green analogue, spec 1136): the hand step's
      // drifted receipted test/subject paths are re-hashed from the
      // CURRENT bytes (action: update) so the verify proof preflight
      // validates the born-green hand-delta instead of dead-ending the
      // cycle — the same #1375-class destruction the skip and
      // re-certify transitions refuse for their lanes, applied to the
      // hand-first one. Without it, a satisfied contract lane (the
      // #1542 wedge) certifies green and STILL fails the preflight on
      // the hand-refined pair.
      await HandDeltaReceipts.refreshBestEffort(
        projectRoot: cwd,
        feature: target.featureName,
        behaviorId: record.behaviorId,
        command: 'tdd make ${record.behaviorId} --born-green',
        transition: 'born-green',
        artifactPaths: [record.testPath, record.subjectPath],
      );
      // Issue #1542: advance the run state for the WEDGED claim. A
      // behavior parked at BLOCKED (the issue #1007 contract verdict;
      // make/refactor never spawn for it) can never re-enter the cycle
      // through the run: the re-driven verify-red unexpected-greens, and
      // the flagless make this driver would spawn refuses
      // not-certified-red before any skip transition. With the
      // certification on the journal AND the claim advanced to done, the
      // next run reconciles done -> green (green-only evidence, bug #682)
      // and re-enters at refactor, where the #1542 evidence check accepts
      // the born-green certification — the run completes without manual
      // run-state surgery. ONLY the wedged state advances: pending
      // promotes through the evidence reconciliation, red re-enters at
      // make, green/mocked re-enter at refactor, and a missing state file
      // means no run was ever started (make never fabricates a run).
      final store = RunStateStore(target.featureDir);
      final runState = await store.load();
      final claimed = runState?.behaviorStates[record.behaviorId];
      if (claimed == BehaviorState.blocked) {
        // Review #1566 finding 1a: hold the same concurrency gate every
        // run-driver write holds. `RunState.advance()` nulls the
        // in-flight marker, so an ungated write here would silently
        // release a live `zfa tdd run`'s claim and let a third run start
        // concurrently.
        final refusal = store.refusalReason(runState);
        if (refusal != null) {
          print('   run-state left untouched: $refusal');
        } else {
          // Review #1566 finding 1b: pass the active ids the way every
          // run-driver `store.save` call site does, so the `dropped`
          // audit key survives the write instead of being erased
          // (`save()` only records it when `activeBehaviorIds` is
          // given). A missing/unreadable test list cannot be recomputed,
          // so the ids already carrying the `dropped` marker are carried
          // through — the audit is preserved, never rewritten.
          Set<String> activeIds;
          try {
            activeIds = {
              for (final row in await TestListReader(target.featureDir).read())
                row.id,
            };
          } on TestListReadException {
            final dropped = (await store.readDropped()).toSet();
            activeIds = runState!.behaviorStates.keys
                .where((id) => !dropped.contains(id))
                .toSet();
          }
          await store.save(
            runState!.advance(record.behaviorId, BehaviorState.done),
            activeBehaviorIds: activeIds,
          );
          print(
            '   run-state advanced: ${record.behaviorId} blocked -> done '
            '(born-green certification, issue #1542)',
          );
        }
      }
      print(
        '   green evidence appended to specs/${target.featureName}/tdd/'
        'cycle-log.md',
      );
      summaryPrinter.printSummary(
        behavior: record.behaviorId,
        outcome: MakeOutcome.bornGreen,
        feature: target.featureName,
      );
      exitCode = 0;
      return null;
    }

    // ---------------------------------------------------------------
    // 3c. Vacuous greens cannot certify green (issue #1259; the scope
    //     widened to the ACCEPTANCE lane by issue #1488) — the analogue
    //     of the scaffolded refusal above (issue #912 defect 3). A test
    //     whose assertion set is only the UnimplementedError guard
    //     proves only "the subject does not throw": a func-scaffolded
    //     dummy `return 0;` (unit) or an empty scenario-runner body
    //     (acceptance) flips it green with zero declared-contract code,
    //     yet the receipt reported complete. The red surface may START
    //     at the guard (the stub throws, the capture returns the error,
    //     the guard fails — honest red); green requires at least one
    //     assertion on the observable outcome named by the behavior
    //     description. Acceptance rows are IN scope because the
    //     composition lane never touches the paired test (the 044
    //     ownership contract — compose_command.dart's library doc), so
    //     a guard-only acceptance test stays guard-only for its whole
    //     life and its post-compose pass is exactly the proof-free
    //     green the run driver already classifies as the marker-absent
    //     `stopped_at=<id>:make` fallback (issue #1308/#1512). Scoped
    //     to UNIT + ACCEPTANCE rows (kindless/legacy rows fail open —
    //     no test list, no refusal).
    // ---------------------------------------------------------------
    final BehaviorKind? vacuousRowKind = await evidence.rowKindQuiet(
      target.featureDir,
      record.behaviorId,
    );
    final vacuousLaneScoped =
        vacuousRowKind == BehaviorKind.unit ||
        vacuousRowKind == BehaviorKind.acceptance;
    if (vacuousLaneScoped && scaffoldCheckFile.existsSync()) {
      final testContent = await scaffoldCheckFile.readAsString();
      // Issue #1651 (merge reconciliation with master's #1667 rule): a
      // UNIT pair whose test assertion set is TYPE-ONLY (not the bare
      // guard) and whose subject body is a scalar dummy is the 9b
      // PLACEHOLDER class — deferred HERE so the 9b gate adjudicates it
      // with the pair's declared routing + the spec's scenarios (the
      // #1310 exemption and the pair-probed placeholder remedy,
      // single-sourced with the run driver's stop). Without the
      // deferral this blunt rule shadows 9b wholesale and its
      // guard-only wording misnames the class.
      var placeholderClassOnDisk = false;
      if (vacuousRowKind == BehaviorKind.unit &&
          contentIsTypeOnlyAssertion(testContent)) {
        final placeholderProbe = File(
          p.isAbsolute(record.subjectPath)
              ? record.subjectPath
              : p.join(cwd, record.subjectPath),
        );
        placeholderClassOnDisk =
            placeholderProbe.existsSync() &&
            contentCarriesScalarDummyBody(
              await placeholderProbe.readAsString(),
            );
      }
      if (!placeholderClassOnDisk &&
          contentIsVacuousGreen(testContent) &&
          !(contentIsTypeOnlyAssertion(testContent) &&
              !contentCarriesVacuousGuardMarker(testContent))) {
        final description = testRunner.descriptionFor(record);
        // Issue #1488 (review): the remedy is LANE-BRANCHED. The unit-lane
        // remedy is an assertion on the capture's observable outcome; the
        // acceptance capture is a parameterless `void` scenario runner
        // (`behavior_test_writer._captureInvocation`), so that instruction
        // is unexpressible there (the capture only ever resolves `null`),
        // and the acceptance fallback deliberately carries NO
        // `$vacuousGuardMarker` (issue #1512 — its absence is the run
        // driver's `:make` vs `:hand` discriminator).
        // Issue #1626: the acceptance branch names the HAND STEP — the
        // traces/re-plan/re-gen remedy it used to prescribe provably
        // LOOPS on the acceptance lane (the lane ignores the contract
        // shape, issue #1512, so re-gen can never add a real acceptance
        // assertion and the #1488 gate refuses again). The named path is
        // the measured working one: the outcome assertion OUTSIDE the
        // capture + the scenario runner implemented in the subject + the
        // attestation header + `--born-green`, with BOTH file paths
        // (project-relative posix — the author must know where to edit).
        // Single-sourced in `acceptanceVacuousHandStepRemedyFor` so the
        // make refusal and the run driver's stop cannot drift.
        final acceptanceLane = vacuousRowKind == BehaviorKind.acceptance;
        final remedy = acceptanceLane
            ? '${summaryPrinter.acceptanceHandStepRemedy(record: record, projectRoot: cwd, feature: target.featureName)}.'
            : 'add at least one assertion on the observable outcome named by '
                  'the behavior description ("$description"), remove the '
                  '$vacuousGuardMarker marker if present, and re-run make.';
        print(
          'zfa tdd make: behavior "${record.behaviorId}" test is '
          'VACUOUS-GREEN — its assertion set is only the UnimplementedError '
          'guard (issue ${acceptanceLane ? '#1488' : '#1259'}). A green here '
          'proves nothing about the behavior: the guard passes on any '
          'non-throwing body (${acceptanceLane ? 'an empty scenario-runner '
                    'body' : 'a dummy `return 0;`'} flips it green with zero '
          'declared-contract code).',
        );
        print('   --> fix: $remedy');
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.vacuousGreen,
          feature: target.featureName,
        );
        exitCode = 1;
        return null;
      }
    }

    // ---------------------------------------------------------------
    // 4. Drift check: re-run target test BEFORE generation (FR-003).
    //    If it passes, the behavior is already satisfied (a prior make
    //    run or an equivalent implementation): SKIP transition (issue
    //    #694). Generation never runs; the full suite is re-certified
    //    with no NEW failures below, a green evidence entry with an
    //    explicitly empty generation block is appended, and the summary
    //    reports `outcome=skipped` with exit 0 so `zfa tdd run`
    //    proceeds past already-completed behaviors instead of stopping.
    //    Issue #1323 (spec 991 FR-005): this re-run is ALSO the
    //    re-certification after a hand-delta — when the user applied
    //    the `_argN()` remedy by hand-editing the generated test, the
    //    certified-red entry in the cycle-log NEVER short-circuits this
    //    verification: the UPDATED test is re-run right here and the
    //    cycle is re-certified red (proceed to generation) or green
    //    (the skip transition) from it.
    //    Issue #1587: in the COMMON no-drift path the re-run is pure
    //    redundancy — verify-red just certified the same test against
    //    the same subject shape seconds earlier. When the certification
    //    is the behavior's LAST evidence entry, carries a subject hash,
    //    and the current subject hash matches, the precondition is
    //    satisfied FROM THE CERTIFICATION (the recorded red verdict
    //    stands) and the live re-run is skipped. Every other shape —
    //    hashless legacy entries, a drifted subject, or any green/
    //    refactor evidence after the red — fails open to the live
    //    re-run below, so the #694 skip transition, the #1036 drift
    //    refusal, and the #1323 hand-delta re-certification all keep
    //    their contracts. The post-generation green-evidence run stays
    //    live regardless (issue #1587: "only (3) must be live").
    // ---------------------------------------------------------------
    final dedupCertificate = await drift.driftRunDedupCertificate(
      cwd: cwd,
      featureDir: target.featureDir,
      record: record,
    );
    final RunRecord driftRun;
    if (dedupCertificate != null) {
      print(
        '   drift check satisfied from the certified red evidence — '
        'subject hash matches, target test not re-run (issue #1587).',
      );
      driftRun = dedupCertificate;
    } else {
      driftRun = await testRunner.runTargetTest(
        runner: runner,
        singleTemplate: singleTemplate,
        fileTemplate: fileTemplate,
        testPath: testPath,
        testName: testName,
        workingDirectory: cwd,
        timeout: timeoutOverride,
      );
    }
    if (driftRun.timedOut) {
      // Bug #742: the drift-check child outlived the deadline and was
      // killed — misfire-stop naming behavior, step, and command.
      print(
        'zfa tdd make: behavior "${record.behaviorId}" — drift check '
        '(target test re-run before generation) timed out: '
        '${driftRun.output}',
      );
      print(
        '   re-run with a larger --timeout <minutes> if this step '
        'legitimately needs longer.',
      );
      summaryPrinter.printSummary(
        behavior: record.behaviorId,
        outcome: MakeOutcome.runnerError,
        feature: target.featureName,
      );
      exitCode = 1;
      return null;
    }
    // Issue #1402: a STILL-zero-match drift record means the whole-file
    // fallback could not produce observable evidence either (or the
    // profile carries no `file:` template) — the targeted remedy is
    // already printed. Misfire-stop NOW, the same no-signal contract as
    // the #742 timeout stop above: spending generation on a behavior no
    // runner invocation can observe dead-ends in the same phantom at the
    // post-generation re-run, one wasted pipeline later.
    if (singleTemplate.contains('--plain-name') &&
        MakeTestRunner.noTestsRan(driftRun)) {
      print(
        'zfa tdd make: behavior "${record.behaviorId}" — the drift check '
        '(target test re-run before generation) ran zero tests; the cycle '
        'cannot be re-certified from this transcript.',
      );
      summaryPrinter.printSummary(
        behavior: record.behaviorId,
        outcome: MakeOutcome.runnerError,
        feature: target.featureName,
      );
      exitCode = 1;
      return null;
    }
    // Issue #1345: the placeholder re-drive re-entry demotes this to
    // false so the make falls through to generation planning — the
    // composition fallback re-enters the acceptance pipeline at
    // compose/make phase-2 (the same path a first drive runs).
    var alreadyGreen = driftRun.exitCode == 0 && driftRun.startedProcess;
    // Issue #1331: the complete-but-unowned re-drive class. When the
    // behavior's surviving certification was invalidated by the LAST
    // reset tombstone (the registry was dropped, the behavior re-driven
    // from gen), the certified-hash basis of the #1036 subject-drift
    // guard is stale by decree — the re-drive adopts the passing subject
    // (the EXPLICIT `adopted` outcome) instead of dead-ending the
    // documented reset → run recovery loop. Every other class — a
    // green-basis drift whose evidence postdates the reset, a feature
    // with no tombstone, the born-green placeholders — keeps refusing.
    var adoptedReDrive = false;
    // Issue #1398: WHICH adoption applies — the #1331 tombstone re-drive
    // or the crash-interrupt recovery — decides the EXPLICIT outcome
    // token the summary prints (accounting stays distinguishable).
    var adoptedReDriveFlavor = MakeOutcome.adopted;
    // Issue #1345: the placeholder re-drive class — a tombstoned
    // ACCEPTANCE-kind re-drive whose on-disk subject IS the born-green
    // compose-pipeline placeholder (the exact bytes gen emits, the input
    // shape compose rewrites). Neither the #1331 adoption (it would
    // certify green on a vacuous subject — the #1036 guard's exact
    // refusal class) nor the #1036 refusal (it dead-ends the documented
    // reset → doctor → run recovery loop) applies: the make RE-ENTERS
    // the acceptance pipeline at compose/make phase-2 by falling through
    // to generation planning, and the outcome is the EXPLICIT
    // `adopted-placeholder`.
    var placeholderReDrive = false;
    if (alreadyGreen) {
      final reDrive = await drift.tombstonedReDrive(target.featureDir, record);
      // Issue #1398: the crash-interrupt recovery class — the write-ahead
      // marker proves the PREVIOUS make of this behavior died mid-flight
      // (process death: external timeout SIGKILL, OOM) with the subject
      // already mutated to its green shape and no green evidence written.
      // The resumed make adopts the passing subject through the SAME
      // #1331 adoption mechanics (green evidence binding the CURRENT
      // subject hash — any post-adoption drift still refuses) instead of
      // dead-ending the resume at the #1036 subject-drift refusal, and
      // the outcome is EXPLICITLY `adopted-interrupted`.
      final interruptRecovery = interruptedRecovery;
      // A tombstone or a crash marker invalidates the certified HASH
      // basis, but neither invalidates the #1036 subject-shape guard: a
      // born-green placeholder subject (scaffolded marker, still-throwing
      // stubs) must never be adopted into green — the passing test would
      // be vacuous against it. Placeholders keep the refusal below (the
      // #1345 compose re-entry for the tombstoned acceptance class is
      // untouched).
      final placeholderOnDisk = (reDrive || interruptRecovery)
          ? await drift.subjectIsBornGreenPlaceholderOnDisk(cwd, record)
          : false;
      if (interruptRecovery && !placeholderOnDisk) {
        adoptedReDrive = true;
        adoptedReDriveFlavor = MakeOutcome.adoptedInterrupted;
        print(
          '   resume-after-interruption adoption (issue #1398): the '
          'interrupt marker proves the previous make died mid-flight — '
          'the passing target test re-certifies green against the '
          'subject it mutated (outcome=adopted-interrupted); the '
          'appended evidence binds the current subject shape, so any '
          'post-adoption drift still refuses.',
        );
        if (reDrive) {
          // Accounting note (issue #1398 review): when a crash marker AND
          // a #1331 reset tombstone are both present, the interrupt arm
          // wins the outcome label — the same adoption legitimizes the
          // tombstone re-drive, so the accounting says so out loud.
          print(
            '   note: a reset tombstone for this behavior is also present '
            '(issue #1331) — the crash-interrupt signal wins the outcome '
            'label (adopted-interrupted); the same adoption covers the '
            'tombstone re-drive.',
          );
        }
      } else if (reDrive && !placeholderOnDisk) {
        adoptedReDrive = true;
        print(
          '   re-drive adoption (issue #1331): the last reset tombstone '
          'invalidated the surviving certification for '
          '"${record.behaviorId}" — the passing target test re-certifies '
          'green against the on-disk subject (outcome=adopted); the '
          'appended evidence binds the current subject shape, so any '
          'post-adoption drift still refuses.',
        );
      } else if (reDrive &&
          placeholderOnDisk &&
          await evidence.rowKindQuiet(target.featureDir, record.behaviorId) ==
              BehaviorKind.acceptance) {
        // Issue #1345: the placeholder re-drive class — the re-entry.
        // The subject on disk is the compose pipeline's OWN placeholder
        // for a behavior the last reset tombstoned, so the make runs the
        // SAME acceptance pipeline a first drive runs (the composition
        // fallback re-enters compose → build; compose re-implements the
        // stub against the feature's green unit anchors, or reports
        // already-composed for a surviving composed product) and the
        // cycle re-certifies from the pipeline's actual output with the
        // EXPLICIT `adopted-placeholder` outcome — never from the
        // vacuous pass itself. Zero composable anchors disengages the
        // fallback at the honest `unexpressible` stop (FR-009,
        // unchanged).
        placeholderReDrive = true;
        alreadyGreen = false; // issue #1345: fall through to generation
        print(
          '   re-drive compose re-entry (issue #1345): the on-disk '
          'subject is the compose pipeline\'s own placeholder for a '
          'tombstoned re-drive, so neither adoption (issue #1331) nor '
          'the subject-drift refusal (issue #1036) applies — '
          're-entering the acceptance pipeline at compose/make phase-2 '
          '(outcome=adopted-placeholder).',
        );
      } else {
        if (reDrive) {
          print(
            '   re-drive adoption withheld: the on-disk subject is a '
            'born-green placeholder, so the passing target test proves '
            'nothing (issue #1036) — the subject-drift refusal stands.',
          );
        } else if (interruptRecovery) {
          print(
            '   resume-after-interruption adoption withheld (issue '
            '#1398): the interrupt marker proves the previous make died '
            'mid-flight, but the on-disk subject is a born-green '
            'placeholder — a marker never legitimizes a vacuous subject '
            '(issue #1036) — the subject-drift refusal stands.',
          );
        }
        // Issue #1036: the skip transition must verify the subject under
        // test is the SAME shape the certified evidence captured. A make
        // that rewrote the subject (the acceptance func-scaffold rewrite
        // class) and then failed leaves a placeholder whose vacuous test
        // passes — the drift check alone would certify green on a subject
        // the red evidence never exercised. Refuse with the remedy
        // instead; legacy hashless entries fail open (the pre-#1036
        // behavior stands), so unit skip semantics are unchanged.
        final driftRefusal = await drift.subjectDriftRefusal(
          cwd,
          target.featureDir,
          record,
        );
        if (driftRefusal != null) {
          print(driftRefusal);
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.subjectDrift,
            feature: target.featureName,
          );
          exitCode = 1;
          return null;
        }
        print(
          '   target test already passes — skipping generation (issue #694 '
          'skip transition); the suite is not re-run (issue #741)',
        );
      }
    }

    // ---------------------------------------------------------------
    // 5. Pre-run suite baseline (FR-007 / US3.AC3). Issue #741: the
    //    already-green skip transition runs no suite at all, and a
    //    run-cached baseline (`--suite-baseline`, written once per
    //    `tdd run` by the driver) replaces the per-behavior suite run.
    //    The live suite runs only for a standalone make (no flag) or
    //    when the cache is missing/corrupt/unparseable — the same
    //    safe fallback as before this fix.
    // ---------------------------------------------------------------
    SuiteSnapshot? baseline;
    var baselineFromCache = false;
    // Spec 1529 (FR-9a): the baseline's dependency fingerprint — the
    // recorded corpus fingerprint for a cached baseline (the one the
    // driver computed at capture time), a fresh computation for a live
    // one. The guard's untouched-rest proof compares it against a fresh
    // computation at guard time.
    String? baselineFingerprint;
    if (!alreadyGreen) {
      SuiteSnapshot? cached;
      if (suiteBaselinePath != null) {
        cached = await const RunBaselineCache().read(suiteBaselinePath);
        if (cached == null || !cached.parseable) {
          print(
            '   suite baseline cache unreadable — falling back to the '
            'live suite',
          );
        }
      }
      if (cached != null && cached.parseable) {
        baseline = cached;
        baselineFromCache = true;
        print(
          '   suite baseline: cached (${baseline.capturedAt}) — '
          '${baseline.failedTests.length} pre-existing failure(s) '
          '(issue #741)',
        );
      } else {
        // Issue #1374: the constrained-agent escape hatch — scope the
        // baseline suite command to a path.
        final scopedTemplate = baselineScope == null
            ? suiteTemplate
            : '$suiteTemplate $baselineScope';
        print('   suite baseline: $scopedTemplate');
        final baselineRun = await runner.runSuite(
          suiteTemplate: scopedTemplate,
          workingDirectory: cwd,
          // Issue #1159: the --timeout override is ONE uniform deadline
          // (bug #742 contract) — the fallback live baseline included.
          // Without it the hardcoded 10-minute defaultSuite killed the
          // baseline on repos whose fast suite runs long, and make refused.
          timeout: timeoutOverride,
        );
        final live = guard.fromRunRecord(
          record: baselineRun,
          capturedAt: DateTime.now().toUtc().toIso8601String(),
        );
        print(
          '   baseline exit: ${live.exitCode}, failed: ${live.failedTests.length}',
        );
        if (!baselineRun.startedProcess ||
            !live.parseable ||
            live.exitCode != 0 && live.failedTests.isEmpty) {
          print(
            'zfa tdd make: the suite baseline did not produce a usable snapshot. '
            'Refusing to generate without a trustworthy pre-run failure set.',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.runnerError,
            feature: target.featureName,
          );
          exitCode = 1;
          return null;
        }
        baseline = live;
      }
      baselineFingerprint = baselineFromCache && suiteBaselinePath != null
          ? await const RunBaselineCache().readFingerprint(suiteBaselinePath)
          : await const CorpusBaselineCache().dependencyFingerprint(cwd);
    }
    return MakeDriverResult(
      cwd: cwd,
      target: target,
      record: record,
      testPath: testPath,
      testName: testName,
      singleTemplate: singleTemplate,
      suiteTemplate: suiteTemplate,
      fileTemplate: fileTemplate,
      runner: runner,
      planner: planner,
      pipelineRunner: pipelineRunner,
      guard: guard,
      timeoutOverride: timeoutOverride,
      zfaBinFlag: zfaBinFlag,
      featureRef: featureRef,
      featureLabel: featureLabel,
      suiteBaselinePath: suiteBaselinePath,
      baselineScope: baselineScope,
      vacuousRowKind: vacuousRowKind,
      driftRun: driftRun,
      alreadyGreen: alreadyGreen,
      adoptedReDrive: adoptedReDrive,
      adoptedReDriveFlavor: adoptedReDriveFlavor,
      placeholderReDrive: placeholderReDrive,
      baseline: baseline,
      baselineFromCache: baselineFromCache,
      baselineFingerprint: baselineFingerprint,
    );
  }
}

/// `--feature` lands in a filesystem path: accept exactly the shapes
/// [TddFeaturePaths] resolves and refuse the rest (issue #1471).
void _validateFeatureSegment(String feature) {
  if (TddFeaturePaths.isSupportedRef(feature) &&
      !feature.endsWith('/') &&
      !feature.endsWith(r'\')) {
    return;
  }
  throw UsageException(
    'invalid --feature "$feature": expected a single spec directory name '
        'such as 047-tdd-make, not a path.',
    'zfa tdd make [<behavior-id>] [--feature <name>]',
  );
}
