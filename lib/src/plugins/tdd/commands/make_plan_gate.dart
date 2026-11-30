// Generation-plan gates + composition fallback for `zfa tdd make` (issue #2250).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/generation_plan.dart';
import '../services/composition_planner.dart';
import '../services/composition_targets.dart';
import '../services/subject_provenance.dart';
import '../services/entity_lookup.dart';
import '../services/generation_planner.dart';
import '../services/test_list_reader.dart';
import '../services/scaffold_attempt_forecast.dart';
import '../tdd_plugin.dart';
import '../../../cli/plugin_loader.dart';
import '../../../config/zfa_config.dart';
import '../../../core/plugin_system/plugin_manager.dart';
import '../../../core/plugin_system/plugin_registry.dart';
import '../../../utils/entity_field_resolver.dart';
import 'make_test_runner.dart';

class MakePlanGate {
  MakePlanGate({required this.testRunner});

  final MakeTestRunner testRunner;

  /// Issue #1565: whether the behavior's subject is gen's CONTRACT-DERIVED
  /// stub func would REFUSE — the provenance markers (GENERATED STUB zfa
  /// tdd gen + CONTRACT-DERIVED SUBJECT) with an actual
  /// `throw UnimplementedError` whose signature func's bounded rewrite set
  /// does not cover. Computed BEFORE the plan is built so the planner can
  /// skip the doomed func step instead of dead-ending the make in a
  /// generation-error on a subject that is already what the behavior needs.
  /// Best-effort by contract: a missing or unreadable subject returns
  /// false (nothing to skip; func's own missing-file error surfaces).
  Future<bool> subjectWouldMakeFuncRefuse({
    required String cwd,
    required ArtifactRecord record,
  }) async {
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(cwd, record.subjectPath);
    try {
      final file = File(subjectPath);
      if (!await file.exists()) return false;
      return SubjectProvenance.funcWouldRefuseContractDerivedStub(
        await file.readAsString(),
      );
    } on FileSystemException {
      return false;
    }
  }

  /// Issue #1689: the pre-flight forecast for the plan's func pass —
  /// what it will scaffold for this behavior, and the paired test's
  /// first value assertion that scaffold provably cannot satisfy. Null
  /// (the attempt runs exactly as before) when the pair is NOT the
  /// scenario-assertion × zero-scaffold intersection: a missing or
  /// unreadable subject/test (fail-open — the gate never refuses on
  /// absence of evidence), a foreign stub shape, a non-literal scaffold,
  /// or no discriminating value assertion. The predicate itself is
  /// single-sourced in [forecastMakeAttempt]; this wrapper owns only the
  /// best-effort file reads (the `subjectWouldMakeFuncRefuse`
  /// convention).
  Future<ScaffoldAttemptForecast?> wouldNeverPassForecast({
    required String cwd,
    required ArtifactRecord record,
  }) async {
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(cwd, record.subjectPath);
    final testPath = p.isAbsolute(record.testPath)
        ? record.testPath
        : p.join(cwd, record.testPath);
    try {
      final subjectFile = File(subjectPath);
      final testFile = File(testPath);
      if (!await subjectFile.exists() || !await testFile.exists()) {
        return null;
      }
      return forecastMakeAttempt(
        subjectSource: await subjectFile.readAsString(),
        testSource: await testFile.readAsString(),
      );
    } on FileSystemException {
      return null;
    }
  }

  /// The composition fallback for an unexpressible plan (issue #642, spec
  /// 052). Returns the composition plan (`compose <id>` → `build`) when
  /// the fallback engages, or null when the honest `unexpressible` stop
  /// stands:
  ///
  /// - the behavior has no test-list row, or the list is unreadable —
  ///   fail-closed (the fallback never guesses kinds);
  /// - the row is unit-kind (a unit subject implements its own logic);
  /// - the feature has zero composable green unit subjects (nothing to
  ///   wire against — the acceptance prose remains uncomposable).
  ///
  /// Issue #939 — the WIDGET lane engages BEFORE all of the above: a
  /// widget-kind row's make path is the deterministic view-builder
  /// generation (`tdd view <id>` → `build`), shaped without anchor
  /// discovery because the minimal view is driven by the spec's declared
  /// Presentation layer contract + the behavior's scenario literals, not
  /// by the feature's green unit subjects (no anchor precondition — the
  /// loop must reach green through a generated skeleton exactly as func
  /// subjects do). Scenario-specific behavior inside the emitted view
  /// stays the sanctioned handcraft seam.
  ///
  /// The fallback shapes the acceptance plan through the pure
  /// `CompositionPlanner`; the planner itself (FR-008, SC-006) stays
  /// untouched and unaware of phases, run state, or subjects.
  Future<GenerationPlan?> compositionFallback({
    required String cwd,
    required ArtifactRecord record,
    required String featureDir,
    required String featureName,
    // Issue #1471: the canonical reference a spawned child re-resolves —
    // for a bug directory this is `.specify/bugs/<slug>`, never the plain
    // slug (which would resolve to `specs/<slug>`). Non-nullable: the only
    // call site passes `featureRef ?? target.featureName`, and
    // `target.featureName` is itself non-nullable.
    required String featureRef,
    required BehaviorSummary summary,
  }) async {
    // Issue #939 — the widget lane: a widget-kind target's make path is
    // the deterministic view-builder generation, shaped BEFORE anchor
    // discovery. The minimal view is driven by the spec's declared
    // Presentation layer contract + the behavior's scenario literals
    // (the same finders the paired widget test asserts), not by the
    // feature's green unit subjects, so no anchor precondition applies
    // (unlike the acceptance composition below). The generation step is
    // `zfa tdd view <id>` (registered alongside func/compose); the
    // composition gate's kind fix (widget treated like acceptance,
    // issue #939) governs the shared discovery surface for direct
    // `zfa tdd compose` callers.
    if (summary.kind == BehaviorKind.widget) {
      print(
        '   widget lane: view-builder generation (issue #939) — '
        'deterministic minimal view from the declared Presentation '
        'contract',
      );
      return GenerationPlan(
        behaviorId: summary.behaviorId,
        feature: summary.feature,
        sourceCriterion: summary.sourceCriterion,
        steps: [
          GenerationStepSpec(
            args: [
              'tdd',
              'view',
              summary.behaviorId,
              '--feature',
              // Issue #1471: hand the child the reference that resolves to
              // the REAL feature directory (a plain name for a specs
              // feature, `.specify/bugs/<slug>` for a bug directory).
              featureRef,
            ],
            purpose:
                'generate the minimal view for behavior '
                '${summary.behaviorId} from the declared Presentation '
                'layer contract (issue #939)',
          ),
          GenerationStepSpec(
            args: ['build'],
            purpose: 'build generated code for behavior ${summary.behaviorId}',
          ),
        ],
      );
    }
    final discovery = await const CompositionTargets().discover(
      projectRoot: cwd,
      featureDir: featureDir,
      behaviorId: record.behaviorId,
      // Issue #1162: bug features may compose against stub-only unit
      // subjects — the bug extension's sanctioned path from a prose
      // scenario's unexpressible plan to green. Non-bug features keep
      // the strict no-green-units stop (unchanged).
      allowStubAnchors: CompositionTargets.isBugFeatureDir(featureDir),
    );
    if (discovery is CompositionTargetFailure) {
      // Fail-closed: name the disengagement reason, keep the honest stop.
      print('   composition fallback disengaged: ${discovery.message}');
      return null;
    }
    final anchors = (discovery as CompositionTargetResolved).anchors;
    // Issue #923: the anchors may mix green subjects with entity-wired
    // stubs — name both so the fallback's report stays honest. Issue
    // #1162: they may also include stub-only subjects (bug features).
    final wiredCount = anchors.where((a) => a.entityWired).length;
    final stubCount = anchors.where((a) => a.stubOnly).length;
    final greenCount = anchors.length - wiredCount - stubCount;
    final anchorSummary =
        '${greenCount > 0 ? '$greenCount green' : ''}'
        '${wiredCount > 0 ? '${greenCount > 0 ? ', ' : ''}$wiredCount entity-wired' : ''}'
        '${stubCount > 0 ? '${greenCount > 0 || wiredCount > 0 ? ', ' : ''}$stubCount stub-only' : ''}'
        ' unit subject(s)';
    print(
      '   composition fallback: $anchorSummary '
      '(${anchors.map((a) => a.behaviorId).join(', ')})',
    );
    return const CompositionPlanner().plan(summary, anchors);
  }

  // -------------------------------------------------------------------
  // Per-behavior guard for the make plan's terminal build step
  // (issue #737).
  // -------------------------------------------------------------------

  /// Bug #829: the spec Key Entity this UNIT behavior's FR traces to —
  /// the first declared entity (from the test list's Key entities
  /// section, which plan extracted from the spec) named in the
  /// behavior's description. Null for non-unit behaviors and when
  /// nothing traces (no declared entities / no name match): those keep
  /// their existing routing unchanged.
  Future<String?> tracedEntityFor({
    required ArtifactRecord record,
    required String featureDir,
  }) async {
    if (!GenerationPlanner.isUnitBehaviorId(record.behaviorId)) return null;
    final List<DeclaredEntity> declared;
    try {
      declared = await TestListReader(featureDir).readEntities();
    } on TestListReadException {
      return null;
    }
    if (declared.isEmpty) return null;
    final desc = testRunner.descriptionFor(record);
    for (final entity in declared) {
      final m = RegExp('\\b${RegExp.escape(entity.name)}\\b').firstMatch(desc);
      if (m != null) return entity.name;
    }
    return null;
  }

  /// Bug #829: realize `entity create` steps idempotently. The core
  /// command regenerates the entity file unconditionally, so re-running
  /// it over an existing entity would silently destroy hand-tuned
  /// fields. Any `entity create -n <Name>` step whose entity file
  /// already exists is dropped from the effective plan (printed, never
  /// silent); the rest of the pipeline generates against the existing
  /// entity. Applies to every branch that emits the step (the bug-829
  /// unit entity pipeline and the issue-#758 acceptance branch alike).
  Future<GenerationPlan> gateExistingEntityCreateSteps(
    GenerationPlan plan, {
    required String workingDirectory,
  }) async {
    final kept = <GenerationStepSpec>[];
    var gated = false;
    for (final step in plan.steps) {
      final name = entityCreateStepName(step.args);
      if (name != null &&
          await locateEntityFile(workingDirectory, name) != null) {
        print(
          '   entity $name already exists — reuse (never overwrite '
          'hand-tuned fields)',
        );
        gated = true;
        continue;
      }
      kept.add(step);
    }
    if (!gated) return plan;
    return GenerationPlan(
      behaviorId: plan.behaviorId,
      feature: plan.feature,
      sourceCriterion: plan.sourceCriterion,
      steps: kept,
      unexpressibleReason: plan.unexpressibleReason,
      funcStepSkipped: plan.funcStepSkipped,
    );
  }

  /// The `-n <Name>` of an `entity create` step's args, or null when the
  /// step creates no entity (or carries an unexpected argv shape — left
  /// untouched, fail-open to the un-gated step). Both the two-token
  /// (`-n Name`) and joined (`-n=Name`) argv shapes the real CLI parses
  /// are recognized ([flagValue]).
  String? entityCreateStepName(List<String> args) {
    if (args.length < 4) return null;
    if (args[0] != 'entity' || args[1] != 'create') return null;
    return flagValue(args, '-n');
  }

  /// The value of [flag] in [args], accepting both the two-token
  /// (`--name <value>`) and joined (`--name=<value>`) argv shapes the
  /// real CLI parses. A joined form the lookup missed would make the 016
  /// id-gate fail open silently (never refuse), with no test failing —
  /// so both shapes are understood here.
  String? flagValue(List<String> args, String flag) {
    final idx = args.indexOf(flag);
    if (idx >= 0 && idx + 1 < args.length) return args[idx + 1];
    final prefix = '$flag=';
    for (final arg in args) {
      if (arg.startsWith(prefix)) return arg.substring(prefix.length);
    }
    return null;
  }

  /// Spec 1692: the traced entity this make's plan would generate an
  /// id-DEPENDENT surface against, or null when the 016 id-gate does not
  /// apply (no traced entity, no id-dependent step, entity missing,
  /// value object, or id-bearing) and generation may proceed.
  ///
  /// The 016 id-check is the SAME resolution the main `zfa make` entity-
  /// resolution step consults ([EntityFieldResolver.resolveIdField]): the
  /// `principalKey` field, a literal `id`, or a `*Id`-suffixed field
  /// counts as an identity; a value object is the loud-failure carve-out;
  /// a MISSING
  /// entity file stays the #496 fail-fast / mock-cert-backstop territory
  /// (fail-open here — the gate refuses only on positive id-less
  /// resolution, never on resolution absence).
  ///
  /// Id-dependent surfaces on the tdd plan (spec 1692):
  ///   - `mock create --name <Traced> ...` — the id-keyed CRUD mock
  ///     datasource (`UpdateParams<IdT, ...>`, `item.id == params.id`);
  ///   - `make <Traced>` (without `--no-entity`) — the repository/usecase
  ///     stack whose signatures embed the id.
  String? spec016IdGateRefusal({
    required GenerationPlan effectivePlan,
    required String? entityTraced,
    required String workingDirectory,
  }) {
    final traced = entityTraced;
    if (traced == null || traced.isEmpty) return null;
    final hasIdDependentStep = effectivePlan.steps.any((step) {
      final args = step.args;
      if (args.length < 2) return false;
      // `mock create --name <Traced> ...` (both `--name <v>` and
      // `--name=<v>` argv shapes).
      if (args[0] == 'mock' && args[1] == 'create') {
        final name = flagValue(args, '--name');
        return name != null && name == traced;
      }
      // `make <Traced>` — a real entity generation step (the
      // `--no-entity` shape names no resolvable entity and keeps the
      // main make's own skip).
      if (args[0] == 'make' && args.length >= 2 && args[1] == traced) {
        return !args.contains('--no-entity');
      }
      return false;
    });
    if (!hasIdDependentStep) return null;
    final resolution = EntityFieldResolver.resolveIdField(
      entityName: traced,
      projectRoot: workingDirectory,
    );
    if (resolution == null) return null; // missing / field-less: fail-open
    if (resolution.isValueObject) return null; // the 016 value-object carve-out
    if (resolution.hasId) return null; // id-bearing: unchanged behavior
    return traced;
  }

  // -----------------------------------------------------------------
  // Suite-guard regression scoping (issue #731).
  // -----------------------------------------------------------------

  /// Issue #1330 — the subject-edit fallback plan for a gated plan whose
  /// FIRST step is the bare `make <name>` that resolves to nothing, or
  /// null when the shape offers no subject-edit step to fall back to.
  ///
  /// After the bug-#829 entity gate drops an `entity create` step for an
  /// already-generated entity, a sibling acceptance behavior's plan starts
  /// with the bare `make <Entity>` — the one-shot scaffold with nothing to
  /// generate — followed by the subject-edit step that turned the earlier
  /// siblings green. Aborting the whole make as `no-op` (the bug #826
  /// verdict) wastes that subject-edit path and dead-ends the run: phase 2
  /// re-plans the identical steps and no-ops identically (issue #1330).
  /// When the remaining steps still carry a subject-edit step (`tdd wire`
  /// / `tdd func`), the caller drops the no-op make step and runs the
  /// reduced plan — the entity is reused AS-IS (never regenerated,
  /// hand-tuned fields preserved) and the subject edit proceeds. Plans
  /// without a subject-edit step keep the bug #826 verdict (fail-closed
  /// backward compatibility — nothing to fall back TO).
  GenerationPlan? subjectEditFallbackPlan(GenerationPlan plan) {
    if (plan.steps.length < 2) return null;
    final first = plan.steps.first.args;
    if (first.length < 2 || first.first != 'make') return null;
    final rest = plan.steps.sublist(1);
    if (!rest.any(isSubjectEditStep)) return null;
    return GenerationPlan(
      behaviorId: plan.behaviorId,
      feature: plan.feature,
      sourceCriterion: plan.sourceCriterion,
      steps: rest,
      unexpressibleReason: plan.unexpressibleReason,
    );
  }

  /// Whether a pipeline step edits the behavior's subject stub in place —
  /// the `tdd wire` / `tdd func` subject-edit surfaces (the path that
  /// turned the earlier sibling behaviors green in the issue #1330 repro).
  bool isSubjectEditStep(GenerationStepSpec step) {
    final args = step.args;
    return args.length >= 2 &&
        args[0] == 'tdd' &&
        (args[1] == 'wire' || args[1] == 'func');
  }

  /// The entity/slug name when [plan]'s FIRST step is a bare
  /// `zfa make <name>` invocation — no explicit plugin ids after the name
  /// — i.e. the default-resolution shape whose active-plugin set the
  /// empty-plan pre-flight can mirror in-process. Null for every other
  /// plan shape (entity create, tdd func, tdd wire, composition, or a
  /// make step with explicit plugin ids), so the pre-flight never
  /// short-circuits a plan it cannot model.
  String? bareMakeName(GenerationPlan plan) {
    if (plan.steps.isEmpty) return null;
    final first = plan.steps.first.args;
    if (first.length < 2 || first.first != 'make') return null;
    // Anything positional after the name is an explicit plugin id — the
    // child plan would not be the default-resolution shape.
    final explicitIds = first
        .skip(2)
        .where((a) => !a.startsWith('-'))
        .toList(growable: false);
    if (explicitIds.isNotEmpty) return null;
    return first[1];
  }

  /// Whether a real `zfa make <name>` child in [projectRoot] would resolve
  /// to zero active plugins — the "❌ No active plugins to run." branch of
  /// the make command. Mirrors the child's own resolution: same process
  /// registry, same project config, no explicit plugin ids, no preset.
  /// Any resolution error fails OPEN (the subprocess path runs as before).
  bool innerMakePlanIsEmpty(String projectRoot, String name) {
    try {
      final manager = PluginManager(
        registry: PluginRegistry.instance,
        config: ZfaConfig.load(projectRoot: projectRoot),
        pluginConfig: PluginConfig.load(projectRoot: projectRoot),
        projectRoot: projectRoot,
      );
      return manager.resolvePlan(name: name).activePlugins.isEmpty;
    } catch (_) {
      return false;
    }
  }
}
