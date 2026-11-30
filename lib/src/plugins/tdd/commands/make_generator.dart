// Second half of the `zfa tdd make` run (issue #2250 decomposition):
// plan, pipeline execution, post-generation re-run, suite guard, and the
// green-evidence append. Consumes the state produced by make_driver.dart.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../../../utils/id_gate_diagnostic.dart';

import '../models/generation_plan.dart';
import '../models/routing.dart';
import '../services/arg_placeholder.dart';
import '../services/cycle_log.dart';
import '../services/feature_path_resolver.dart';
import '../services/generation_planner.dart';
import '../services/hand_delta_receipt.dart';
import '../services/pipeline_runner.dart';
import '../services/recert_scope.dart';
import '../services/corpus_baseline_cache.dart';
import '../services/tdd_generation_receipt.dart';
import '../services/suite_guard.dart';
import '../services/tdd_profile_keys.dart';
import '../services/vacuous_guard.dart';
import '../services/scalar_dummy_subject.dart';
import '../services/scaffold_attempt_forecast.dart';
import '../tdd_plugin.dart';
import '../../../commands/build_command.dart' show BuildCommand;
import '../../../core/dependencies/builder_dependency_preflight.dart';
import 'make_drift_checker.dart';
import 'make_evidence_checker.dart';
import 'make_plan_gate.dart';
import 'make_summary_printer.dart';
import 'make_test_runner.dart';
import 'make_driver_result.dart';

class MakeGenerator {
  MakeGenerator({
    required this.plugin,
    required this.summaryPrinter,
    required this.argResults,
  });

  final TddPlugin plugin;
  final ArgResults? argResults;
  final MakeSummaryPrinter summaryPrinter;
  final MakeEvidenceChecker evidence = MakeEvidenceChecker();
  final MakeDriftChecker drift = MakeDriftChecker();
  final MakeTestRunner testRunner = MakeTestRunner();
  late final MakePlanGate planGate = MakePlanGate(testRunner: testRunner);

  Future<void> run(MakeDriverResult ctx) async {
    final cwd = ctx.cwd;
    final target = ctx.target;
    final record = ctx.record;
    final testPath = ctx.testPath;
    final testName = ctx.testName;
    final singleTemplate = ctx.singleTemplate;
    final suiteTemplate = ctx.suiteTemplate;
    final fileTemplate = ctx.fileTemplate;
    final runner = ctx.runner;
    final planner = ctx.planner;
    final pipelineRunner = ctx.pipelineRunner;
    final guard = ctx.guard;
    final timeoutOverride = ctx.timeoutOverride;
    final zfaBinFlag = ctx.zfaBinFlag;
    final featureRef = ctx.featureRef;
    final vacuousRowKind = ctx.vacuousRowKind;
    final driftRun = ctx.driftRun;
    final alreadyGreen = ctx.alreadyGreen;
    final adoptedReDrive = ctx.adoptedReDrive;
    final adoptedReDriveFlavor = ctx.adoptedReDriveFlavor;
    final placeholderReDrive = ctx.placeholderReDrive;
    final baseline = ctx.baseline;
    final baselineFromCache = ctx.baselineFromCache;
    final baselineFingerprint = ctx.baselineFingerprint;
    // ---------------------------------------------------------------
    // 6-8. Plan, pipeline, and post-generation re-run — the generation
    //      path only. An already-green target (issue #694 skip
    //      transition) never plans or generates; its evidence command is
    //      the drift re-run itself and its generation block is empty.
    // ---------------------------------------------------------------
    PipelineResult? pipelineResult;
    var postRun = driftRun;
    // Spec 1529 (FR-9b): the source write probe — a stat-only snapshot of
    // every project .dart file under lib/ and test/, taken BEFORE the
    // pipeline runs; the guard-time diff proves what make actually
    // wrote. The declared write set is the registered pair (subject +
    // test) in the same normalized project-relative POSIX form the probe
    // reports. Null when the generation path does not run (the guard
    // does not either).
    Map<String, SourceStamp>? writeProbe;
    Set<String>? declaredWriteSet;
    // Issue #737: set when the plan's terminal `build` step failed but
    // the per-behavior guard tolerated it (the behavior's own test
    // passes, and the failed build's output carried no analyzer errors
    // — the issue #942 gate) — the make then records the honest
    // `green-with-failed-build` outcome instead of conflating the
    // failure with real green.
    var buildStepTolerated = false;
    if (!alreadyGreen) {
      // 6. Plan the minimal generation (FR-005). The row's loop kind
      // rides along (bug #835): an ffi-kind row must route to the
      // honest unexpressible plan, never to the id-prefix dispatch that
      // would send a U<n> ffi behavior into `tdd func` (whose scaffold
      // refuses the harness shape) and dead-end the run in a
      // generation-error. The reader is the single format contract; an
      // unreadable list degrades to kindless routing (exactly the
      // pre-#835 behavior) with a note instead of a silent guess.
      final rowKind = await evidence.rowKind(
        target.featureDir,
        record.behaviorId,
      );
      final isStub = argResults?['stub'] as bool? ?? false;
      final strictRouting = argResults?['strict-routing'] as bool? ?? false;
      // Round-2 review fix 3b: a MALFORMED spec (the parser's
      // StateError refusals) refuses the make — the same surfacing
      // path as a pipeline resolution error — instead of silently
      // routing on empty declarations (the #920 regression class).
      final SpecDeclarations declarations;
      try {
        declarations = await evidence.declarationsFor(target.featureDir);
      } on StateError catch (e) {
        print('zfa tdd make: declaration refused — ${e.message}');
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return;
      }
      final summary = BehaviorSummary.fromRecord(
        record,
        description: testRunner.descriptionFor(record),
        target: testRunner.targetFor(record),
        entityTraced: await planGate.tracedEntityFor(
          record: record,
          featureDir: target.featureDir,
        ),
        kind: rowKind,
        stub: isStub,
        strictRouting: strictRouting,
        traces: await evidence.rowTraces(target.featureDir, record.behaviorId),
        declarations: declarations,
        // Issue #1565: the plan must not schedule `tdd func` for a subject
        // func would refuse — gen's CONTRACT-DERIVED stub whose declared
        // signature rides entity types (SPEC 1489 verbatim rendering) is
        // outside func's bounded rewrite set, and scheduling the step
        // dead-ends the make in a generation-error ON A SUBJECT THAT IS
        // ALREADY WHAT THE BEHAVIOR NEEDS. The fact is computed from the
        // subject's provenance header via the SAME predicate func refuses
        // on (SubjectProvenance — the single source of truth), BEFORE the
        // plan is built. Scalar contract-derived subjects and every legacy
        // subject keep the func step. Best-effort: a missing/unreadable
        // subject skips nothing (func's own missing-file error surfaces).
        skipFuncScaffold: await planGate.subjectWouldMakeFuncRefuse(
          cwd: cwd,
          record: record,
        ),
      );
      final plan = planner.plan(summary);
      GenerationPlan effectivePlan;
      if (plan.isExpressible) {
        effectivePlan = await planGate.gateExistingEntityCreateSteps(
          plan,
          workingDirectory: cwd,
        );
        // Issue #1590: the plan line names the steps (the pre-#1590 line
        // carried only a count).
        print(PipelineRunner.planSummaryLine(effectivePlan.steps));
        if (effectivePlan.funcStepSkipped) {
          print(
            '   plan: func step skipped — the subject is gen\'s '
            'contract-derived stub func would refuse to rewrite '
            '(issue #1565); the subject file is left untouched.',
          );
        }
      } else {
        // ---------------------------------------------------------
        // Composition fallback (issue #642, spec 052): the planner is
        // pure and description-keyed, so an acceptance behavior's
        // prose stays unexpressible to it BY DESIGN —
        // deterministically across run phases. When the target's
        // test-list row is acceptance-kind and the feature holds
        // composable green unit subjects, offer the composition plan
        // (compose → build) that wires the acceptance subject against
        // them, so a deferred phase-2 acceptance make can actually
        // flip green.
        //
        // Issue #939 (the widget make path): a WIDGET-kind row — the
        // bug #830 testWidgets lane — dead-ended here forever (the
        // gate refused it, mislabeled as unit-kind). It now routes to
        // the view-builder lane: a deterministic minimal view
        // generated from the spec's declared Presentation layer
        // contract + the behavior's scenario literals, then build —
        // the loop REACHES green through a generated skeleton, exactly
        // as func subjects do. Everything else keeps the honest stop:
        // unit-kind behaviors and unknown rows (fail-closed), and
        // acceptance prose with zero composable anchors (FR-009),
        // report `unexpressible` exactly as before.
        // ---------------------------------------------------------
        // Feature 071 strict gate: under --strict-routing a resolver
        // refusal (errors-are-an-API: the reason carries `--> fix:`) is
        // the honest stop — the composition fallback (legacy lanes)
        // must not engage. Declared widget rows still route to the view
        // lane: their unexpressible plan is the ROUTING (the #950/#939
        // contract), not a strict failure.
        if (summary.strictRouting &&
            (plan.unexpressibleReason ?? '').contains('--> fix:')) {
          print(
            'zfa tdd make: cannot plan a generation for behavior '
            '"${record.behaviorId}". ${plan.unexpressibleReason}',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.unexpressible,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
        final composed = await planGate.compositionFallback(
          cwd: cwd,
          record: record,
          featureDir: target.featureDir,
          featureName: target.featureName,
          featureRef: featureRef ?? target.featureName,
          summary: summary,
        );
        if (composed == null) {
          print(
            'zfa tdd make: cannot plan a generation for behavior '
            '"${record.behaviorId}". ${plan.unexpressibleReason}',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.unexpressible,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
        effectivePlan = composed;
        print(
          PipelineRunner.planSummaryLine(
            effectivePlan.steps,
            compositionFallback: true,
          ),
        );
      }

      // Bug #826 remediation (3): an inner `zfa make <name>` whose own
      // plan resolves to ZERO active plugins ("❌ No active plugins to
      // run.") is a no-op, not a generation. Resolve the child's plan
      // in-process — the same cheap PlanResolver the real `zfa make` runs
      // before any analyzer load — and record the no-op WITHOUT spawning
      // the heavy subprocess at all. Fail-open: when the plan shape is not
      // the default make invocation, or the in-process resolution errors,
      // the subprocess path runs exactly as before.
      if (zfaBinFlag == null || zfaBinFlag.isEmpty) {
        final makeName = planGate.bareMakeName(effectivePlan);
        if (makeName != null && planGate.innerMakePlanIsEmpty(cwd, makeName)) {
          // Issue #1330: the #829 entity gate turns a sibling acceptance
          // behavior's plan into [make <E>, tdd wire ..., build] when the
          // contract-row entity ALREADY exists. The one-shot `zfa make <E>`
          // scaffold has nothing to generate on that already-generated
          // entity — but the plan still carries the subject-edit step that
          // turned the earlier siblings green. When such a step remains,
          // drop the dead make step (the entity is reused AS-IS — hand-
          // tuned fields preserved, the #829 contract) and let the pipeline
          // reach the subject edit instead of hard-stopping in a no-op
          // that phase 2 would re-attempt identically forever.
          final fallbackPlan = planGate.subjectEditFallbackPlan(effectivePlan);
          if (fallbackPlan != null) {
            print(
              '   plan: `zfa make $makeName` resolves to no active plugins '
              '— nothing to generate on the already-generated entity '
              '(issue #1330).',
            );
            print(
              '   falling back to the subject edit (issue #1330): the '
              'entity is reused as-is (hand-tuned fields preserved) — '
              'dropping the no-op make step.',
            );
            effectivePlan = fallbackPlan;
          } else {
            print(
              '   plan: `zfa make $makeName` resolves to no active plugins '
              '— nothing to generate (bug #826).',
            );
            print('   verdict: no-op');
            print(
              '--> fix: enable generator plugins for this project in '
              '.zfa.json (e.g. "usecase": true) or implement the subject '
              'manually, then re-run; no subprocess was attempted.',
            );
            summaryPrinter.printSummary(
              behavior: record.behaviorId,
              outcome: MakeOutcome.noOp,
              feature: target.featureName,
            );
            exitCode = 1;
            return;
          }
        }
      }

      // Spec 1692: the 016 id-gate on the tdd make path. The #307 gate
      // lives in the main `zfa make` entity-resolution step, but the unit
      // entity pipeline never drives that surface for the CRUD stack — it
      // goes straight to `mock create` / `make <Entity>` steps, so an
      // id-less traced entity produced id-assuming code (`item.id ==
      // params.id`) that only the mock certification backstop caught
      // downstream (outcome=generation-error AFTER generation ran). Consult
      // the SAME 016 id-check here and refuse BEFORE the first pipeline
      // step spawns. The backstop stays armed (FR-4 of spec 1692); every
      // other shape keeps today's behavior byte-for-byte. Ordered BEFORE
      // the #1689 forecast: an id-less entity is a structural
      // impossibility, so its refusal wins over the attempt-level
      // would-never-pass forecast.
      final idGateRefusal = planGate.spec016IdGateRefusal(
        effectivePlan: effectivePlan,
        entityTraced: summary.entityTraced,
        workingDirectory: cwd,
      );
      if (idGateRefusal != null) {
        print(
          'zfa tdd make: refusing BEFORE generation — the traced entity '
          '"$idGateRefusal" has no id field (spec 016 id-gate on the tdd '
          'make path, issue #307).',
        );
        printIdGateDiagnostic(
          idGateRefusal,
          extraLines: [
            '   or narrow the traced contract to id-neutral methods (no '
                'repository/datasource/mock CRUD surface), then re-run.',
            '--> fix: add `id: String` to $idGateRefusal, or narrow the '
                'traced contract to id-neutral methods, then re-run.',
          ],
        );
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.unexpressible,
          feature: target.featureName,
        );
        exitCode = 1;
        return;
      }

      // -------------------------------------------------------------
      // 6b. The #1689 pre-flight: the func pass's #1517 zero-value
      //     scaffold can never satisfy the paired test's scenario-
      //     derived value assertion (#1679). When the plan schedules a
      //     func step for gen's parametrized scalar stub whose declared
      //     return scaffolds a literal dummy, and the paired test
      //     asserts a DIFFERENT concrete outcome, the attempt (func
      //     write + target test + restore) is provably guaranteed-
      //     failing work — stop at the hand step BEFORE spending it:
      //     the same honest stop the post-generation failure prescribed
      //     (outcome=generation-error, recovery = hand-implement),
      //     minus the 30–40s. Position: AFTER the drift check (the #694
      //     skip transition must keep its chance to certify a hand-
      //     implemented subject — a gate before the drift run would
      //     refuse makes that should have been skips) and AFTER the
      //     plan (the gate needs the plan's func fact, and the #1565
      //     skip must win first) and BEFORE the #1036 snapshot /
      //     SourceWriteProbe / runPlan (nothing has been mutated here,
      //     so no restore machinery is needed). Fail-open on every
      //     unreadable/foreign shape; the gate keys on the scaffold
      //     being a zero-value literal, so it goes silent by itself
      //     when func grows real generation (the issue's constraint 4).
      //     Non-scenaried behaviors (guard-only, type-only + marker)
      //     carry no equals(<literal>) value assertion and are never
      //     skipped by it — their fast refusals (3c/9b) stand unchanged.
      // -------------------------------------------------------------
      if (vacuousRowKind == BehaviorKind.unit &&
          !effectivePlan.funcStepSkipped &&
          effectivePlan.steps.any(
            (step) =>
                step.args.length >= 2 &&
                step.args[0] == 'tdd' &&
                step.args[1] == 'func',
          )) {
        final forecast = await planGate.wouldNeverPassForecast(
          cwd: cwd,
          record: record,
        );
        if (forecast != null) {
          print(
            'zfa tdd make: behavior "${record.behaviorId}" make attempt '
            'would never pass (issue #1689): the func pass scaffolds the '
            '#1517 zero-value dummy (`return ${forecast.dummyLiteral};`) '
            'for the declared `${forecast.returnType}` return, but the '
            'paired test asserts a different concrete outcome '
            '(equals(${forecast.expectedLiteral})) — a zero-value scaffold '
            'can never satisfy a value assertion naming another literal, '
            'so the attempt is guaranteed-failing work.',
          );
          print(
            '   --> fix: ${wouldNeverPassRemedy(behaviorId: record.behaviorId, subjectPath: record.subjectPath, testPath: record.testPath)}',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.wouldNeverPass,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
      }

      // 7. Execute the plan via the pipeline (FR-006, US1 / U8-U13).
      //     Issue #1036: snapshot the subject first — a FAILED make must
      //     leave the subject byte-identical to what it found, so the
      //     throwing stub survives a generation-error untouched and the
      //     retry fails honestly instead of skipping green on a
      //     placeholder the red evidence never exercised.
      final subjectPath = p.isAbsolute(record.subjectPath)
          ? record.subjectPath
          : p.join(cwd, record.subjectPath);
      final subjectFile = File(subjectPath);
      final subjectSnapshot = await subjectFile.exists()
          ? await subjectFile.readAsString()
          : null;
      // Spec 1529 (FR-9b): the BEFORE snapshot — taken after the plan is
      // known, before the first generation step spawns.
      writeProbe = await SourceWriteProbe.capture(projectRoot: cwd);
      declaredWriteSet = {
        MakeTestRunner.relPosix(record.testPath, cwd),
        MakeTestRunner.relPosix(record.subjectPath, cwd),
      };
      try {
        pipelineResult = await pipelineRunner.runPlan(
          plan: effectivePlan,
          workingDirectory: cwd,
          zfaBinOverride: zfaBinFlag,
          feature: target.featureName,
          timeout: timeoutOverride,
          // Issue #1587: schedule the terminal `build` step — skip the
          // whole-project build_runner + analyze child when the plan's
          // generation wrote nothing a builder consumes. The build
          // command, the analyze gate, and every downstream failed-build
          // guard (#737/#942/#1407) are untouched: a REAL build runs
          // exactly as before whenever anything builder-facing changed.
          skipUnchangedBuild: true,
        );
      } on PipelineResolutionError catch (e) {
        print('zfa tdd make: ${e.message}');
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.runnerError,
          feature: target.featureName,
        );
        exitCode = 1;
        return;
      }
      // Issue #1587: surface the scheduling decisions — each skipped
      // terminal build names itself in the run log (the synthetic audit
      // step's output carries the note verbatim).
      for (final step in pipelineResult.steps) {
        if (step.buildSkipped) print('   ${step.output}');
      }

      // Misfire-stop on generation failure (FR-004, US4.AC2) — with the
      // issue #737 per-behavior guard for the plan's terminal build
      // step.
      if (!pipelineResult.completed) {
        final idx = pipelineResult.firstFailureIndex;
        final failed = idx >= 0 && idx < pipelineResult.steps.length
            ? pipelineResult.steps[idx]
            : null;
        // Bug #826: a step that died by KILL is not a generation failure.
        // The subprocess was killed — by the OS under memory pressure
        // (the SIGKILL/OOM class, exit < 0) or by our own deadline
        // (timeout, bug #742 path). Grading either as a bare
        // `generation-error` is what made the run loop's stop
        // indistinguishable from a genuine red. Emit the classified
        // verdict — class + exit code + `--> fix:` line + the telemetry
        // JSON — and surface it in the summary's outcome token so corpus
        // drivers can tell a transient, re-runnable kill from a real red.
        final killOutcome = switch (failed?.killClass) {
          GenerationKillClass.resourceLimit => MakeOutcome.resourceLimit,
          GenerationKillClass.timeout => MakeOutcome.timeout,
          _ => null,
        };
        if (killOutcome != null && failed != null) {
          print(
            'zfa tdd make: generation step killed at index $idx '
            '(${failed.purpose}):',
          );
          print('   command: `${failed.command}`');
          print('   verdict: ${failed.verdictLabel} (exit ${failed.exitCode})');
          print(
            failed.killClass == GenerationKillClass.timeout
                ? '--> fix: the step outlived its deadline — raise '
                      '--timeout (minutes) on slower machines, or investigate '
                      'the step for a hang.'
                : '--> fix: transient resource kill (SIGKILL/OOM class) — '
                      'free memory or raise ZFA_TDD_STEP_MEMORY_KB headroom, '
                      'then re-run this step; no state changed.',
          );
          print('   telemetry json: ${jsonEncode(failed.verdictJson())}');
          await drift.restoreSubjectIfMutated(
            subjectFile,
            subjectSnapshot,
            reason: 'the generation step was killed',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: killOutcome,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
        // Issue #1551 — the compose step's no-green-units precondition is
        // a DEFERRAL, not a generation defect. fix(1512) gave every
        // acceptance row without an entity signal the spec-052
        // composition plan (`tdd compose <id> --feature <f>` → build);
        // on a FRESH project the run driver walks behaviors in id order
        // (A1 before any U*), so the compose step's anchor precondition
        // ("at least one green/wired unit subject") is unmet at the
        // FIRST behavior. Grading that unmet precondition as a bare
        // `generation-error` made the run hard-stop at A1:make — and
        // every resume re-stopped identically (the deadlock), because
        // the driver's deferral arm (`unexpressible`/`no-op` → deferred
        // (phase 2), the bug #625/#826 contract) can never match the
        // token. When the failed step IS the plan's composition step and
        // the child's own summary line names `no-green-units`, grade the
        // make `unexpressible` — the exact token the pre-#1512
        // zero-anchor shape produced — so the driver's EXISTING deferral
        // arm defers the behavior to phase 2, where the units are
        // green/wired and the composition succeeds (phase 2a re-attempts
        // it; a still-unmet precondition there honest-stops as before).
        // ONLY the no-green-units token routes here: a compose failure
        // carrying any other outcome (a misfire, a missing anchor
        // artifact) keeps the honest `generation-error` stop, and a
        // compose that SUCCEEDS (green/wired anchors — the #1512
        // surface) never enters this block. The compose command's own
        // surface, the state machine, and the loop semantics are
        // untouched — this is only how the make grades the child's
        // precondition verdict.
        if (failed != null &&
            idx >= 0 &&
            idx < effectivePlan.steps.length &&
            MakeTestRunner.isCompositionStepArgs(
              effectivePlan.steps[idx].args,
            ) &&
            MakeTestRunner.composeOutputReportsNoGreenUnits(
              failed.output,
              record.behaviorId,
            )) {
          print(
            'zfa tdd make: the composition step reports no composable '
            'unit anchors yet (issue #1551) — the anchor behaviors are '
            'driven later in the run.',
          );
          print(
            "--> fix: nothing to hand-edit — the run driver defers this "
            'behavior to phase 2 (the `make -> unexpressible -> deferred '
            '(phase 2)` contract), where the units are green/wired and '
            'the composition re-runs; a direct `zfa tdd compose` caller '
            'can wire a unit first (`zfa tdd wire <id> --entity <Name>`).',
          );
          // The failed-make contract holds (issue #1036): the
          // certified-red subject shape survives the failed make.
          // (compose failed BEFORE any subject write, so this is a no-op
          // guard — kept for the same safety contract as the arm below.)
          await drift.restoreSubjectIfMutated(
            subjectFile,
            subjectSnapshot,
            reason:
                'the make stopped with an unmet compose anchor '
                'precondition (deferred, issue #1551)',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.unexpressible,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
        // Issue #1407 — the make's analyze gate is ERRORS-ONLY. The plan's
        // terminal `build` step runs `zfa build`, whose analyze stage
        // (issues #395/#1035) refuses the tree on errors OR warnings; a
        // pre-existing engine-lane warning (0 errors + N warnings) then
        // failed the skin lane's make while the engine lane's own green
        // receipt had accepted the same warning — cross-lane warning
        // coupling, and 0 errors means the tree compiles. When the failed
        // step IS the plan's terminal build step (the same per-behavior
        // precondition the #737 guard uses) and its output proves the
        // refusal was the gate's own verdict with 0 error(s) and >=1
        // warning(s) (cross-checked through the shared
        // `BuildCommand.countAnalyzerIssues` parser — the single #1035
        // line-format contract), the warnings are LOGGED as non-blocking
        // findings and the make PROCEEDS through its normal flow: the
        // post-generation target test and the suite guard decide the
        // outcome, never the warning. A build verdict carrying analyzer
        // errors never reaches this arm — the #942 refusal below keeps
        // the honest `generation-error` stop byte-identically. A project
        // that relies on warnings being blocking opts back in via the
        // TDD profile's machine-readable Keys block
        // (`analyze-gate: warnings-blocking`), which skips this arm and
        // restores the pre-#1407 grading unchanged. The dart analyze
        // invocation, the build command, and the pipeline runner are
        // untouched — this is only how the make interprets the verdict.
        final warningsOnlyGateRefusal =
            failed != null &&
            idx == effectivePlan.steps.length - 1 &&
            effectivePlan.steps[idx].args.isNotEmpty &&
            effectivePlan.steps[idx].args.first == 'build' &&
            !(await TddProfileKeys.warningsBlocking(cwd)) &&
            BuildCommand.analyzeGateWarningsOnlyRefusal(failed.output);
        if (warningsOnlyGateRefusal) {
          BuildCommand.logAnalyzeGateRefusal(
            failed.output,
            policy: '(issue #1407, errors-only gate)',
            next: 'the make proceeds.',
          );
        }
        // Issue #737: the plan's terminal `build` step validates the
        // WHOLE project (build_runner + analyze over the full tree), so
        // it can exit non-zero for reasons this behavior's generation
        // is not responsible for — e.g. a pre-existing red suite (the
        // pending U* stubs) or build-config noise. The pipeline
        // (FR-006) treats any non-zero exit as a plan failure; grading
        // that failure as `generation-error` is a false negative when
        // the generation steps themselves succeeded and the CURRENT
        // behavior's test passes. The guard is per-behavior BY
        // CONSTRUCTION: only the terminal `build` step qualifies (an
        // earlier failure means real generation work never ran), and
        // the behavior's own test must pass right now. Anything else
        // keeps the honest `generation-error` stop (safe-failure,
        // never a silent pass).
        final toleratedRun = warningsOnlyGateRefusal
            ? null
            : await testRunner.toleratedTerminalBuildFailure(
                runner: runner,
                plan: effectivePlan,
                result: pipelineResult,
                singleTemplate: singleTemplate,
                fileTemplate: fileTemplate,
                testPath: testPath,
                testName: testName,
                workingDirectory: cwd,
              );
        if (toleratedRun != null) {
          print(
            '   terminal build step failed: `${failed!.command}` '
            '(exit ${failed.exitCode}).',
          );
          print(
            "   per-behavior check: the behavior's own test passes — the "
            'build failure is not attributable to this make (issue #737 '
            'per-behavior guard); recording it as green-with-failed-build '
            '(issue #942).',
          );
          // Issue #1530 (FR-008): the tolerated class must never be a
          // quiet default — surface the failed build's analyzer warnings
          // verbatim in the receipt so the drift is visible per step.
          MakeTestRunner.printToleratedBuildWarnings(failed.output);
          postRun = toleratedRun;
          buildStepTolerated = true;
        } else if (!warningsOnlyGateRefusal) {
          // Issue #1322: a failed BUILD step whose output carries the
          // missing-builder-dependency class is corrupt project state, not
          // generation noise — grade it with the distinct outcome naming
          // the package + the exact fix, NOT the generic generation-error.
          final missingBuilders = idx >= 0 && idx < effectivePlan.steps.length
              ? MakeTestRunner.missingBuildersForBuildStep(
                  step: failed!,
                  stepArgs: effectivePlan.steps[idx].args,
                  projectRoot: cwd,
                )
              : null;
          if (missingBuilders != null) {
            print(
              BuilderDependencyPreflight.missingBuilderStopMessage(
                missing: missingBuilders,
                context: 'the make plan\'s `zfa build` step',
              ),
            );
            // Issue #1036: same failed-make contract as the
            // generation-error path — the certified-red subject shape
            // survives the failed make and the retry fails honestly.
            await drift.restoreSubjectIfMutated(
              subjectFile,
              subjectSnapshot,
              reason: 'the make stopped with a missing-builder-dependency',
            );
            summaryPrinter.printSummary(
              behavior: record.behaviorId,
              outcome: MakeOutcome.missingBuilderDependency,
              feature: target.featureName,
            );
            exitCode = 1;
            return;
          }
          print(
            'zfa tdd make: generation step failed at index $idx'
            '${failed != null ? ' (${failed.purpose})' : ''}:',
          );
          if (failed != null) {
            print('   command: `${failed.command}`');
            print('   exit: ${failed.exitCode}');
            print('   output (tail):');
            final tail = failed.output.length > 800
                ? failed.output.substring(failed.output.length - 800)
                : failed.output;
            print(tail.split('\n').take(20).join('\n'));
          }
          // Issue #1036: the make stops with a failure outcome — restore
          // the subject so the certified-red shape survives the failed
          // make and the retry fails honestly. (The #737/#942-tolerated
          // path above keeps the generated implementation: that make
          // completes green-with-failed-build; the `regression` guard
          // below deliberately leaves generated source in place for
          // inspection.)
          await drift.restoreSubjectIfMutated(
            subjectFile,
            subjectSnapshot,
            reason: 'the make stopped with a generation-error',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.generationError,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
      }

      // 8. Target test post-generation (FR-007). When the terminal
      //    build step was tolerated (issue #737) the per-behavior
      //    guard's passing run IS the post-generation target run.
      if (!buildStepTolerated) {
        postRun = await testRunner.runTargetTest(
          runner: runner,
          singleTemplate: singleTemplate,
          fileTemplate: fileTemplate,
          testPath: testPath,
          testName: testName,
          workingDirectory: cwd,
          timeout: timeoutOverride,
        );
        print('   target test exit: ${postRun.exitCode}');
        if (postRun.exitCode != 0) {
          print(
            'zfa tdd make: target test still fails after generation '
            '(exit ${postRun.exitCode}).',
          );
          // Issue #1323 (spec 991): diagnose the GENERATED `_argN()`
          // placeholder BEFORE the generic stop. A declared contract
          // param the writer cannot scalar-literalize emits the
          // placeholder helper; a still-failing red whose transcript
          // names that helper IS the designed hand-delta seam, and
          // grading it as a bare `generation-error` dead-ended the
          // two-cycle run with a stop output that never named the
          // remedy (it only existed inside a thrown exception message
          // mid-test-output). Two signals must agree (FR-001): the
          // test file carries the marker helper AND the transcript
          // carries the message token — an unrelated red keeps the
          // honest generic stop.
          final handDelta = await drift.argPlaceholderDiagnosis(
            testPath: testPath,
            runOutput: postRun.output,
          );
          if (handDelta != null) {
            final relativeTest = p.isAbsolute(testPath)
                ? p.relative(testPath, from: cwd)
                : testPath;
            final remedy = argPlaceholderRemedy(
              index: handDelta.index,
              testPath: relativeTest.replaceAll('\\', '/'),
              declaredType: handDelta.declaredType,
              behaviorId: record.behaviorId,
            );
            print(
              'zfa tdd make: the failure is the GENERATED '
              "_arg${handDelta.index}() placeholder for a non-scalar "
              'declared param (issue #1323).',
            );
            print('   --> fix: $remedy.');
            print(
              '   the placeholder is the designed hand-delta seam: apply '
              'the edit to the generated test, then re-run make — the '
              're-run re-verifies the updated test before generating '
              '(the drift check, FR-005) and certifies the cycle from '
              'it.',
            );
            // The failed-make contract holds for the seam too (issue
            // #1036): the certified-red subject shape survives
            // untouched.
            await drift.restoreSubjectIfMutated(
              subjectFile,
              subjectSnapshot,
              reason: 'the make stopped with a hand-delta-required',
            );
            summaryPrinter.printSummary(
              behavior: record.behaviorId,
              outcome: MakeOutcome.handDeltaRequired,
              feature: target.featureName,
            );
            exitCode = 1;
            return;
          }
          // Issue #1036: same failed-make contract as the step-failure
          // path — the certified-red subject shape survives untouched.
          await drift.restoreSubjectIfMutated(
            subjectFile,
            subjectSnapshot,
            reason: 'the make stopped with a generation-error',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.generationError,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
      }
    }

    // ---------------------------------------------------------------
    // 9. Suite guard (FR-007, US3). Issue #741: the skip transition
    //    runs no guard (nothing was generated, so no NEW failure is
    //    attributable to this make); with a run-cached baseline the
    //    guard is certified from the scoped single-test result, falling
    //    back to the live full-suite guard only when that transcript is
    //    unusable (safe failure — never a silent pass).
    // ---------------------------------------------------------------
    SuiteSnapshot? guardSnap;
    var regressed = const <String>[];
    if (!alreadyGreen) {
      // -------------------------------------------------------------
      // Spec 1529 (US3, FR-9/FR-10/FR-11): the trimmed re-certification
      // decision. The guard certifies only the behavior's own test plus
      // the tests whose import closure reaches the declared write set —
      // and ONLY under the untouched-rest proof: a provable dependency
      // fingerprint and a write probe showing make changed no .dart file
      // outside the declared set. Every unmet condition — and every
      // probe failure — keeps the EXISTING paths below (fail-closed,
      // never a silent pass).
      // -------------------------------------------------------------
      RecertGuardPlan? recert;
      // Spec 1529 / CodeRabbit finding on this head: the cached post-run
      // transcript is the behavior's OWN test only. Reusing it is sound
      // exactly when the guard would otherwise run nothing beyond that
      // test — the `postRunTranscript` plan, or a whole-tree scope whose
      // entire tree IS the own test (a single test file). A `fullSuite`
      // plan that covers OTHER tests (a shared write, an unprovable
      // fingerprint, or a whole-tree scope over many files) must run the
      // live suite so a previously-green neighbor failure is observed.
      var wholeTreeIsOwnTestOnly = false;
      try {
        if (writeProbe != null && declaredWriteSet != null) {
          final changed = await SourceWriteProbe.changedSince(
            projectRoot: cwd,
            before: writeProbe,
          );
          final sharedWrites = changed.difference(declaredWriteSet).toList();
          final scope = await RecertScope.compute(
            projectRoot: cwd,
            writtenFiles: declaredWriteSet,
            ownTestPath: MakeTestRunner.relPosix(testPath, cwd),
          );
          wholeTreeIsOwnTestOnly =
              scope.coversWholeTree && scope.inScope.length <= 1;
          final fingerprintNow = await const CorpusBaselineCache()
              .dependencyFingerprint(cwd);
          recert = planGuardRecert(
            fingerprintProven:
                baselineFingerprint != null &&
                baselineFingerprint == fingerprintNow,
            writesDeclaredOnly: sharedWrites.isEmpty,
            scope: scope,
            ownTestPath: MakeTestRunner.relPosix(testPath, cwd),
            suiteTemplate: suiteTemplate,
          );
          if (sharedWrites.isNotEmpty &&
              recert.mode == RecertGuardMode.fullSuite) {
            print(
              '   trimmed re-certification declined: ${recert.reason} '
              '(${sharedWrites.length} file(s): '
              '${sharedWrites.take(3).join(', ')}...) — the existing '
              'full-suite guard runs (the declared set is the registered '
              'subject + test pair; a generation that emits sources '
              'elsewhere declines the trim by design, spec 1529 FR-8)',
            );
          } else if (recert.mode == RecertGuardMode.postRunTranscript) {
            print('   trimmed re-certification: ${recert.reason}');
          }
        }
      } on Exception catch (e) {
        // The trim is an optimization: a probe failure keeps the existing
        // certification paths (safe failure, never a silent pass).
        print(
          '   note: the trimmed re-certification probe failed ($e) — the '
          'existing guard path applies',
        );
        recert = null;
      }
      if (baselineFromCache) {
        final scopedGuard = guard.parse(
          command: postRun.command,
          exitCode: postRun.exitCode,
          output: postRun.output,
          capturedAt: DateTime.now().toUtc().toIso8601String(),
        );
        if (scopedGuard.parseable &&
            (recert?.mode == RecertGuardMode.postRunTranscript ||
                wholeTreeIsOwnTestOnly)) {
          print(
            '   suite guard: scoped single-test result (issue #741 '
            'baseline cache)',
          );
          guardSnap = scopedGuard;
        } else if (scopedGuard.parseable) {
          // The transcript is parseable but the plan does NOT authorize
          // reusing it (a `fullSuite` proof, a `scopedRun` over importers,
          // or an uncomputable plan): fall through to the live suite /
          // scoped run so a previously-green test outside the target is
          // still observed (CodeRabbit finding on this head).
          print(
            '   suite guard: the scoped single-test transcript is '
            'superseded — the re-certification plan requires a live run '
            '(spec 1529)',
          );
        } else {
          print(
            '   scoped guard transcript unusable — falling back to the '
            'live suite',
          );
        }
      }
      // The trimmed run: ONE scoped suite invocation over {own test +
      // importers}, replacing the full-suite guard on BOTH the cached-
      // baseline and the live-baseline paths (FR-10: the #1374
      // template-append pattern; an unusable transcript falls through to
      // the full-suite safe failure).
      if (guardSnap == null &&
          recert != null &&
          recert.mode == RecertGuardMode.scopedRun) {
        print(
          '   suite guard: trimmed re-certification set — '
          '${recert.files.length} file(s) (spec 1529)',
        );
        final scopedRun = await runner.runSuite(
          suiteTemplate: recert.command!,
          workingDirectory: cwd,
          timeout: timeoutOverride,
        );
        final scopedSnap = guard.fromRunRecord(
          record: scopedRun,
          capturedAt: DateTime.now().toUtc().toIso8601String(),
        );
        if (scopedRun.startedProcess &&
            scopedSnap.parseable &&
            !(scopedSnap.exitCode != 0 && scopedSnap.failedTests.isEmpty)) {
          guardSnap = scopedSnap;
        } else {
          print(
            '   trimmed guard transcript unusable — falling back to the '
            'live suite',
          );
        }
      }
      if (guardSnap == null) {
        final guardRun = await runner.runSuite(
          suiteTemplate: suiteTemplate,
          workingDirectory: cwd,
          timeout: timeoutOverride,
        );
        final liveGuard = guard.fromRunRecord(
          record: guardRun,
          capturedAt: DateTime.now().toUtc().toIso8601String(),
        );
        if (!guardRun.startedProcess ||
            !liveGuard.parseable ||
            liveGuard.exitCode != 0 && liveGuard.failedTests.isEmpty) {
          print(
            'zfa tdd make: cannot parse the suite output to identify failing '
            'tests. Refusing to certify — the suite guard is a safe-failure '
            '(never a silent pass).',
          );
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.runnerError,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
        guardSnap = liveGuard;
      }
      final baselineSnapshot = baseline!;
      final diff = guard.diff(baseline: baselineSnapshot, guard: guardSnap);
      // Issue #731: scope the regression verdict to failures THIS make
      // could have caused. The name-diff alone false-positives when the
      // suite already carries pre-existing red behaviors (e.g. deferred
      // acceptance tests): a red test's failing-test IDENTIFIER may vary
      // between the baseline and guard runs (dynamic test names), so the
      // guard sees a "new" failure that is really the same pre-existing
      // red behavior — and an already-green target's make reported
      // `regression` instead of `skipped`, deadlocking `tdd run`.
      regressed = testRunner.regressionsAttributableToThisMake(
        baseline: baselineSnapshot,
        newFailures: diff.newFailures,
        testPath: testPath,
      );
      if (regressed.length < diff.newFailures.length) {
        final tolerated = diff.newFailures
            .where((id) => !regressed.contains(id))
            .toList();
        print(
          '   suite guard: ${tolerated.length} failing id(s) belong to files '
          'already red at baseline — pre-existing red behaviors, tolerated '
          '(issue #731):',
        );
        for (final id in tolerated) {
          print('   - $id');
        }
      }
      if (regressed.isNotEmpty) {
        print(
          'zfa tdd make: regression detected — ${regressed.length} '
          'NEW failure(s) introduced by the generation:',
        );
        for (final id in regressed) {
          print('   - $id');
        }
        print('   generated source left in place for inspection.');
        summaryPrinter.printSummary(
          behavior: record.behaviorId,
          outcome: MakeOutcome.regression,
          feature: target.featureName,
        );
        exitCode = 1;
        return;
      }
    }

    // ---------------------------------------------------------------
    // 9b. Placeholder subjects cannot certify green (issue #1651 — the
    //     successor to the #1259 gate at 3c). A unit subject whose body
    //     is a scalar dummy (`int add(int a, int b) { return 0; }`, the
    //     #1517 func scaffold) satisfies every TYPE-only assertion — the
    //     post-#1259 generated shape (`expect(result, isA<int>())`) — so
    //     the test passes, green certifies, and the receipt reports
    //     complete with zero declared-contract code on disk. The gate
    //     pairs the SUBJECT-side dummy detector with the TEST-side
    //     type-only classifier: a test that asserts at least one VALUE
    //     (a scenario literal, `equals(5)`) fails the dummy at runtime
    //     (the honest red, remediation 1), so only the type-only class
    //     can reach this point GREEN — and that green proves nothing.
    //     Scoped to UNIT rows (the acceptance lane's contract is
    //     untouched; its void scenario runner has no value to assert).
    //     The refusal reuses the #1259 outcome class (`vacuous-green`) —
    //     the run driver's stop arms own the loop semantics and the
    //     receipt schema is unchanged. The skip transition (#694: the
    //     drift re-run already passed) reaches the same gate — a
    //     placeholder green cannot sneak in through re-makes either.
    //
    //     Merge reconciliation (review of the #1679 merge): the #1310
    //     floor exemption is GONE — master's #1667 (step 3c's type-only
    //     strip, the marker contract) and this pair probe agree on the
    //     verdict for every placeholder pair, and master's pins flipped
    //     the old certify-over-dummy expectations to refusals. The pair
    //     is refused regardless of declared routing or scenario
    //     derivability; when the spec carries no derivable example, the
    //     author writes the outcome-VALUE assertion by hand (the refusal
    //     names the marker and both artifact paths). This gate stays the
    //     SECOND line for the class 3c defers here — the pair probe
    //     yields the accurate placeholder wording where 3c's blunt rule
    //     would misname a type-only test as "only the guard".
    // ---------------------------------------------------------------
    if (vacuousRowKind == BehaviorKind.unit) {
      final subjectFilePath = p.isAbsolute(record.subjectPath)
          ? record.subjectPath
          : p.join(cwd, record.subjectPath);
      final subjectFileForGate = File(subjectFilePath);
      if (await subjectFileForGate.exists()) {
        final subjectContent = await subjectFileForGate.readAsString();
        final gateTestFile = File(testPath);
        final gateTestContent = gateTestFile.existsSync()
            ? await gateTestFile.readAsString()
            : '';
        final mustRefuse = scalarDummyGreenMustRefuse(
          subjectSource: subjectContent,
          testSource: gateTestContent,
        );
        if (mustRefuse) {
          final remedy = scalarDummyGreenRemedy(
            behaviorId: record.behaviorId,
            testPath: record.testPath,
            subjectPath: record.subjectPath,
          );
          // Master's #1667 marker contract: a generated type-only
          // scalar test carries the marker, and the refusal must name
          // it (the marker is the machine-readable seam the author
          // removes with the value assertion).
          final markerNote = gateTestContent.contains(vacuousGuardMarker)
              ? ' Remove the $vacuousGuardMarker marker once the value '
                    'assertion lands.'
              : '';
          print(
            'zfa tdd make: behavior "${record.behaviorId}" test is '
            'VACUOUS-GREEN over a PLACEHOLDER subject — the subject body '
            'is a scalar dummy (${record.subjectPath}) and the test\'s '
            'assertion set is type-only (issue #1651). A green here '
            'proves nothing about the behavior: the dummy satisfies any '
            '`isA<T>()` check with zero declared-contract code.',
          );
          print('   --> fix: $remedy$markerNote');
          summaryPrinter.printSummary(
            behavior: record.behaviorId,
            outcome: MakeOutcome.vacuousGreen,
            feature: target.featureName,
          );
          exitCode = 1;
          return;
        }
      }
    }

    // ---------------------------------------------------------------
    // 10. Green evidence append (FR-008). For the issue #694 skip
    //     transition the generation block is explicitly empty and the
    //     evidence command is the drift re-run. Issue #741: on the skip
    //     transition no suite ran, so the suite numbers record the
    //     honest zeros (nothing generated → no suite risk taken); with
    //     a run-cached baseline the baseline number is the cached
    //     snapshot's and the guard number is the scoped single-test
    //     result's. Every number is real, from the run that produced it.
    // ---------------------------------------------------------------
    final log = CycleLog(target.featureDir);
    await log.append(
      CycleLogEntry(
        behaviorId: record.behaviorId,
        kind: CycleEntryKind.green,
        runnerCommand: postRun.command,
        exitCode: postRun.exitCode,
        capturedOutput: postRun.output,
        sourceCriterion: record.sourceCriterion,
        testPath: record.testPath,
        timestamp: DateTime.now().toUtc().toIso8601String(),
        subjectHash: await drift.subjectHashAt(cwd, record),
        generationSteps: pipelineResult?.steps ?? const [],
        suiteBaselineFailures: baseline?.failedTests.length ?? 0,
        suiteGuardFailures: guardSnap?.failedTests.length ?? 0,
        suiteNewFailures: regressed,
      ),
    );
    // Issue #969 T003: the green evidence becomes self-certifying.
    await TddGenerationReceipts.writeBestEffort(
      projectRoot: cwd,
      command: 'tdd make',
      target: record.behaviorId,
      feature: target.featureName,
      files: {p.join(target.featureDir, 'tdd', 'cycle-log.md'): 'update'},
    );
    // Spec 1423: the SKIP TRANSITION certifies the designed hand-delta —
    // the drifted receipted test/subject paths are re-hashed from the
    // current bytes (action: update) so the verify proof preflight
    // validates the certified hand-delta instead of demanding `zfa tdd
    // gen` (issue #1375), which would destroy the hand work. Only the
    // skip transition re-receipts: the generation path's writes are
    // receipted by their own verbs, and the #1331 adoption is a
    // re-drive class, not a hand-delta certification. The id-bearing
    // command becomes the event's runnable `repro` (`zfa tdd make <id>`),
    // the remedy a later drift on the same file prints.
    if (alreadyGreen && !adoptedReDrive) {
      await HandDeltaReceipts.refreshBestEffort(
        projectRoot: cwd,
        feature: target.featureName,
        behaviorId: record.behaviorId,
        command: 'tdd make ${record.behaviorId}',
        transition: 'skip',
        artifactPaths: [record.testPath, record.subjectPath],
      );
    }
    print(
      '   green evidence appended to ${TddFeaturePaths.displayDir(cwd: cwd, dir: target.featureDir)}/tdd/'
      'cycle-log.md',
    );
    summaryPrinter.printSummary(
      behavior: record.behaviorId,
      outcome: buildStepTolerated
          ? MakeOutcome.greenWithFailedBuild
          : alreadyGreen
          ? (adoptedReDrive ? adoptedReDriveFlavor : MakeOutcome.skipped)
          : placeholderReDrive
          ? MakeOutcome.adoptedPlaceholder
          : MakeOutcome.green,
      feature: target.featureName,
    );
    exitCode = 0;
  }
}
