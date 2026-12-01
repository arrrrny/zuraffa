/// Shared helpers for the `zfa tdd gen` flow (issue #2250 decomposition):
/// the kind-selected writer dispatch, the platform/scenario/i18n resolvers,
/// the pubspec probes, and the wall-clock deadline + timeout types the
/// generation flow and the staleness re-render share.
///
/// Pure mechanical extraction from `gen_command.dart` — no behavior change.
/// The members are public statics because more than one gen library
/// (`GenGenerator`, `GenAuditor`, `GenCommand`) calls them.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../../../config/zfa_config.dart';

import '../models/behavior.dart';
import '../models/channel_scenario.dart';
import '../models/routing.dart';
import '../services/behavior_test_writer.dart';
import '../services/contract_test_writer.dart';
import '../services/declared_routing.dart';
import '../services/feature_path_resolver.dart';
import '../services/i18n_key_contract.dart';
import '../services/platform_harness_context.dart';
import '../services/platform_harness_subject_writer.dart';
import '../services/platform_harness_test_writer.dart';
import '../services/scenario_example.dart';
import '../services/spec_parser.dart';
import '../services/subject_writer.dart';
import '../services/theme_harness_subject_writer.dart';
import '../services/theme_harness_test_writer.dart';
import '../services/unit_contract_shape.dart';
import '../services/widget_scaffold.dart';

/// Writer selection by behavior kind (issue #841, issue #831, issue
/// #1007): theme-kind behaviors get the theme-harness pair
/// (`ThemeHarnessTestWriter` emitting the four-proof widget test —
/// ZfaTheme assertions under both ThemeModes, hardcoded-color audit,
/// golden baselines, switch latency — and `ThemeHarnessSubjectWriter`
/// emitting the subject contract); platform-kind behaviors (issue
/// #831) get the platform-harness pair (certified-fake channel test +
/// platform-channel subject stub) built from the resolved
/// [PlatformHarnessContext]; contract-kind behaviors (issue #1007) get
/// the CONTRACT pair — `ContractTestWriter` emitting the contract test
/// scaffold that enumerates the contract's cases and
/// `ContractSubjectWriter` emitting the contract seam (NOT an
/// implementation test); every other kind gets the plain-function pair
/// (spec 044). All pairs share the same `write` signatures so the
/// transactional flow and the staleness re-render treat them
/// identically.
class GenSupport {
  const GenSupport._();

  static GenWriterPair writersFor(
    Behavior behavior, {
    PlatformHarnessContext? platformContext,
    WidgetAppShell widgetShell = WidgetAppShell.zuraffaapp,
    I18nKeyTable i18nKeys = I18nKeyTable.empty,
    String? i18nImport,
    List<String> i18nExpansion = const [],
    UnitContractShape? contractShape,
    ScenarioExample? scenarioExample,
    bool flutterTest = false,
    String? projectRoot,
    String? featureDir,
    bool omitVacuousMarker = false,
    List<String> adaptiveSlots = const <String>[],
  }) {
    if (behavior.kind == BehaviorKind.theme) {
      return (
        writeTest: const ThemeHarnessTestWriter().write,
        writeSubject: const ThemeHarnessSubjectWriter().write,
      );
    }
    if (behavior.kind == BehaviorKind.platform && platformContext != null) {
      return (
        writeTest: PlatformHarnessTestWriter(context: platformContext).write,
        writeSubject: PlatformHarnessSubjectWriter(
          context: platformContext,
        ).write,
      );
    }
    if (behavior.kind == BehaviorKind.contract) {
      // Issue #1513: the contract lane honors the host runner like the
      // unit/acceptance lanes do (#1351) — a `const ContractTestWriter()`
      // here hardcoded `package:test`, dead at `verify-red` on Flutter
      // hosts (`Couldn't resolve the package 'test'`). The stale-stub
      // re-render path inherits the fix: it threads the same flag into
      // this dispatch.
      //
      // Issue #1751: both contract writers resolve the declared entity
      // return against the registry at `projectRoot` — the SAME lift the
      // unit lane's `UnitContractShape.ofResolved` applies — so a
      // declared entity/collection return renders verbatim (import
      // included) and the paired test asserts it, instead of the pair
      // asserting nothing about the declared outcome.
      return (
        writeTest: ContractTestWriter(
          flutterTest: flutterTest,
          cwd: projectRoot,
        ).write,
        writeSubject: ContractSubjectWriter(cwd: projectRoot).write,
      );
    }
    return (
      writeTest: BehaviorTestWriter(
        widgetShell: widgetShell,
        i18nKeys: i18nKeys,
        i18nImport: i18nImport,
        i18nExpansion: i18nExpansion,
        flutterTest: flutterTest,
        // Issue #1259: the contract-derived shape rides ONLY the
        // plain-function pair (unit lane); every other lane keeps its
        // own subject contract.
        contractShape: contractShape,
        // Issue #1651: the scenario-derived assertions ride the same
        // unit-lane surface — every other kind ignores the example.
        scenarioExample: behavior.kind == BehaviorKind.unit
            ? scenarioExample
            : null,
        // Issue #1518: the seam context the gen-time guard-only
        // warning's branched remedy resolves the hand-delta seam from
        // (the real write AND the staleness mirror print the SAME
        // wording).
        projectRoot: projectRoot,
        featureDir: featureDir,
        omitVacuousMarker: omitVacuousMarker,
        // Issue #1920: a SKIN lane declaring adaptive_slots gives the
        // widget template its per-slot harness (foundation import,
        // skin-event print, in-body release).
        adaptiveSlots: adaptiveSlots,
      ).write,
      writeSubject: SubjectWriter(contractShape: contractShape).write,
    );
  }

  /// Issue #1920: the SKIN lane's declared `adaptive_slots` for
  /// [behaviorId], resolved from the feature's `spec.md`.
  ///
  /// Only a SKIN lane that lists the behavior contributes — a slot
  /// declaration on some other lane's row never leaks into this pair.
  /// Fail-open (empty list) on a missing/unreadable/malformed spec: the
  /// conformance gate re-surfaces the real declaration problem, and gen
  /// keeps emitting the legacy template exactly as before (the same
  /// best-effort posture `run_command.dart` applies to conformance-mode
  /// detection).
  static Future<List<String>> adaptiveSlotsFor({
    required String featureDir,
    required String behaviorId,
  }) async {
    try {
      final specFile = File(p.join(featureDir, 'spec.md'));
      if (!await specFile.exists()) return const <String>[];
      final lanes = SpecParser().parseLanes(await specFile.readAsString());
      final slots = <String>[];
      for (final lane in lanes) {
        if (lane.lane.trim().toUpperCase() != 'SKIN') continue;
        if (!lane.behaviorIds.contains(behaviorId)) continue;
        for (final slot in lane.adaptiveSlots) {
          if (!slots.contains(slot)) slots.add(slot);
        }
      }
      return slots;
    } catch (_) {
      return const <String>[];
    }
  }

  /// The acceptance scenario example the declared unit contract's test
  /// derives its assertions from (issue #1651): the FIRST scenario in
  /// the feature's spec whose prose names the declared method. Fail-open
  /// — an unreadable spec or an unparsable shape keeps the legacy
  /// declared surface (the typed `isA<T>()` fallback); the read rides
  /// the shared [DeclaredRouting.scenariosFailOpen] shim (review fix:
  /// one fail-open posture for gen, make, and the driver).
  static ScenarioExample? scenarioExampleFor({
    required String cwd,
    required String featureName,
    required String? featureDir,
    required Signature signature,
  }) {
    final dir = featureDir ?? p.join(cwd, 'specs', featureName);
    return ScenarioResolver.firstForTarget(
      DeclaredRouting.scenariosFailOpen(dir),
      target: signature.name,
    );
  }

  /// Whether the host project runs on the Flutter test runner (issue
  /// #1351): a pubspec with a `flutter:` dependency means the plain
  /// `test` package is not resolvable and generated tests must import
  /// `flutter_test`. Parses the pubspec YAML and checks the
  /// `dependencies: flutter:` key directly instead of substring-matching,
  /// which avoids false positives from "flutter" appearing in comments
  /// (issue #1458) while still surfacing malformed pubspecs to the caller.
  static Future<bool> isFlutterProject(String cwd) async {
    final pubspec = File(p.join(cwd, 'pubspec.yaml'));
    if (!await pubspec.exists()) return false;
    dynamic doc;
    try {
      doc = loadYaml(await pubspec.readAsString());
    } on YamlException catch (e) {
      throw FormatException(
        'pubspec.yaml at ${pubspec.path} is not valid YAML: $e',
      );
    }
    if (doc is! YamlMap) {
      throw FormatException(
        'pubspec.yaml at ${pubspec.path} did not parse to a Map',
      );
    }
    final dependencies = doc['dependencies'];
    if (dependencies == null) return false;
    if (dependencies is! YamlMap) {
      throw FormatException(
        'pubspec.yaml at ${pubspec.path} has a non-map dependencies value',
      );
    }
    return dependencies.containsKey('flutter');
  }

  /// The enclosing project's `pubspec.yaml` for [fromPath], or null when no
  /// ancestor carries one (fixture trees). The stale-stub mirror seeds its
  /// root with this file so the render there resolves the same `package:`
  /// subject import the real `gen` writes (issue #1513 follow-up).
  static File? enclosingPubspec(String fromPath) {
    var dir = p.dirname(fromPath);
    for (var i = 0; i < 24; i++) {
      final candidate = File(p.join(dir, 'pubspec.yaml'));
      if (candidate.existsSync()) return candidate;
      final parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }
    return null;
  }

  /// Resolves the widget template's app shell (issue #912 defect 2):
  /// the explicit `--widget-shell` flag wins over the `.zfa.json`
  /// `tdd.widgetShell` project default; the fallback is ZuraffaApp.
  static WidgetAppShell resolveWidgetShell(dynamic args, String cwd) {
    final flag = args?['widget-shell'] as String?;
    if (flag != null && flag.isNotEmpty) {
      return WidgetAppShell.parse(flag);
    }
    final config = ZfaConfig.load(projectRoot: cwd);
    final configured = config?.tddWidgetShell;
    if (configured != null) return WidgetAppShell.parse(configured);
    return WidgetAppShell.zuraffaapp;
  }

  /// Resolves the expansion locales for the optional i18n tier (issue
  /// #965): the explicit `--i18n-expansion` flag wins over the `.zfa.json`
  /// `tdd.i18nExpansion` project default; the fallback is no tier.
  static List<String> resolveI18nExpansion(dynamic args, String cwd) {
    final flag = args?['i18n-expansion'] as String?;
    final raw = (flag != null && flag.isNotEmpty)
        ? flag
        : ZfaConfig.load(projectRoot: cwd)?.tddI18nExpansion;
    if (raw == null || raw.trim().isEmpty) return const [];
    return raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
  }

  /// Resolve the platform-harness context for a platform-kind behavior
  /// (issue #831): the committed scenario + certified fake written by
  /// `zfa tdd fake <channel> --behavior <id>` must BOTH exist. A missing
  /// artifact or a schema violation is an honest refusal BEFORE any gen
  /// artifact is written, naming the exact remedy command.
  static PlatformHarnessContext resolvePlatformContext({
    required String cwd,
    required String featureDir,
    required String featureName,
    required String featureRef,
    required String snakeId,
    required String behaviorId,
  }) {
    // Issue #1471: the REAL relative location of the feature directory —
    // the runtime path the generated test loads the scenario from, and
    // the location the refusal messages must name.
    final featureDisplay = TddFeaturePaths.displayDir(
      cwd: cwd,
      dir: featureDir,
    );
    final scenarioDisplay = p.join(
      featureDisplay,
      'tdd',
      'scenarios',
      '$snakeId.json',
    );
    final scenarioPath = p.join(
      featureDir,
      'tdd',
      'scenarios',
      '$snakeId.json',
    );
    final scenarioFile = File(scenarioPath);
    if (!scenarioFile.existsSync()) {
      stderr.writeln(
        'zfa tdd gen: platform behavior "$behaviorId" has no committed '
        'scenario at $scenarioDisplay. Generate the scenario + certified fake '
        'with `zfa tdd fake <channel> --behavior $behaviorId --feature '
        '$featureRef`, commit the scenario as intent, then re-run gen '
        '(issue #831 — fakes replay committed intent, they are not '
        'agent-written).',
      );
      throw StateError(
        'zfa tdd gen: platform behavior "$behaviorId" has no committed '
        'scenario — run `zfa tdd fake <channel> --behavior $behaviorId '
        '--feature $featureRef` first (issue #831)',
      );
    }
    final ChannelScenario scenario;
    try {
      final decoded =
          jsonDecode(scenarioFile.readAsStringSync()) as Map<String, Object?>;
      scenario = ChannelScenario.fromJson(decoded);
    } on ChannelScenarioException catch (e) {
      stderr.writeln(
        'zfa tdd gen: scenario at $scenarioPath violates the schema: $e '
        '(issue #831).',
      );
      throw StateError('zfa tdd gen: scenario schema violation — $e');
    } on FormatException catch (e) {
      stderr.writeln(
        'zfa tdd gen: scenario at $scenarioPath is not valid JSON: $e',
      );
      throw StateError('zfa tdd gen: scenario is not valid JSON — $e');
    }
    final fakePath = '$cwd/test/tdd/$featureName/fakes/${snakeId}_fake.dart';
    if (!File(fakePath).existsSync()) {
      stderr.writeln(
        'zfa tdd gen: platform behavior "$behaviorId" has a committed '
        'scenario but no certified fake at test/tdd/$featureName/fakes/'
        '${snakeId}_fake.dart. Re-run `zfa tdd fake <channel> --behavior '
        '$behaviorId --feature $featureRef` to regenerate it (issue '
        '#831).',
      );
      throw StateError(
        'zfa tdd gen: platform behavior "$behaviorId" has no certified '
        'fake — run `zfa tdd fake <channel> --behavior $behaviorId '
        '--feature $featureRef` first (issue #831)',
      );
    }
    return PlatformHarnessContext(
      scenario: scenario,
      slug: snakeId,
      fakeImport: 'fakes/${snakeId}_fake.dart',
      scenarioRef: scenarioDisplay,
    );
  }

  /// Issue #1420: the signature gen derives from the declared routing
  /// decision — the resolved signature verbatim when the decision carries
  /// one (the contract lane, byte-identical to the pre-#1420 seam), or the
  /// synthesized declared ENTITY-surface signature `<Entity>() -> <Entity>`
  /// when the decision is the row-only entity class: surface
  /// `entityPipeline`, an entity name, no signature (a Key Entities trace —
  /// entity rows declare no methods, `_qualifiedTraces` passes them through
  /// row-only by design). Null for every other decision (undeclared rows,
  /// storage/dependency surfaces): the legacy prose fallback keeps them.
  ///
  /// The synthesized signature is a DECLARATION, not an invention (#920):
  /// the spec declares the entity as the behavior's surface, and the
  /// contract-shape machinery (SPEC 1489) serves the mechanically
  /// assertable declared surface — `isA<Entity>()` when the entity exists
  /// on disk, the traced `zfa:tdd: vacuous-guard` hand-delta seam (the
  /// #1308/#1320 entity path) when it does not. Richer entity-VALUE
  /// assertions are the author's hand step; gen never invents them.
  static Signature? declaredSignatureForGen(RoutingDecision? decision) {
    if (decision == null) return null;
    final signature = decision.signature;
    if (signature != null) return signature;
    final entity = decision.entityName;
    if (decision.surface == GenerationSurface.entityPipeline &&
        entity != null &&
        entity.isNotEmpty &&
        // The spec's Key Entities name must be a Dart identifier for the
        // synthesized `<Entity>() -> <Entity>` to be well-formed (`Share
        // Attachment`, `Shared-Attachment` are not) — [Signature._shape]
        // requires the identifier grammar for parsed rows, which this
        // direct construction would otherwise bypass. A non-identifier
        // name returns null: the legacy prose fallback keeps the row
        // (same degradation class as an entity absent from disk) instead
        // of a silently malformed signature.
        Signature.isValidIdentifierName(entity)) {
      return Signature(name: entity, parameters: const [], returnType: entity);
    }
    return null;
  }

  /// Bug #1272 — the test-list resolution contract: [featureRef] must
  /// resolve to `<projectRoot>/specs/<feature>/tdd/test-list.md` INSIDE
  /// the resolved project root. Returns the rejection message, or null
  /// when the reference is acceptable.
  ///
  /// Two rejections, both BEFORE any test-list read:
  ///
  /// 1. CONTAINMENT (the remediation's letter): the reference's
  ///    normalization must stay inside `<projectRoot>/specs` — the
  ///    parser never walks above the project root and never reads a
  ///    sibling directory (`example/specs/`, `.worktrees/`, `corpus/`).
  ///    Issue #1471: the bug extension's `.specify/bugs/<slug>` pin is the
  ///    exception — its test list lives OUTSIDE `specs/`, so containment is
  ///    checked against the PROJECT ROOT instead.
  /// 2. SEGMENT SHAPE (the house contract): a path-shaped reference that
  ///    stays inside the root (`specs/001-login-ui`) is still rejected —
  ///    a feature reference is ONE spec directory name, the same
  ///    contract verify/make/refactor/compose/verify-red and the run
  ///    driver already enforce. The bug pin shape above is the sole
  ///    exemption.
  static String? testListScopeRejection(String projectRoot, String featureRef) {
    // Issue #1471: a bug feature's canonical reference is its REAL
    // directory (`.specify/bugs/<slug>`), which the shared resolver maps to
    // that same directory. Only this pin shape is exempt from the
    // single-segment contract, and its containment is checked against the
    // PROJECT ROOT (the bug tree), not `<root>/specs`.
    final isBugRef =
        featureRef.startsWith('.specify/bugs/') &&
        TddFeaturePaths.isSupportedRef(featureRef);
    final boundary = isBugRef
        ? p.normalize(projectRoot)
        : p.normalize(p.join(projectRoot, 'specs'));
    final resolved = isBugRef
        ? p.normalize(
            TddFeaturePaths.resolve(
              projectRoot: projectRoot,
              featureRef: featureRef,
            ).dir,
          )
        : p.normalize(p.join(projectRoot, 'specs', featureRef));
    if (resolved != boundary && !resolved.startsWith('$boundary/')) {
      return '--feature "$featureRef" resolves outside the project root '
          '($projectRoot): $resolved — the test list is read strictly '
          'from <project>/specs/<feature>/tdd/test-list.md, never a '
          'test-list.md outside the project root.';
    }
    final pathShaped =
        featureRef.contains('/') ||
        featureRef.contains(r'\') ||
        featureRef == '.' ||
        featureRef == '..' ||
        featureRef.isEmpty;
    if (!isBugRef && pathShaped) {
      return 'invalid --feature "$featureRef": expected a single spec '
          'directory name such as 001-login-ui, not a path.';
    }
    return null;
  }
}

/// The wall-clock deadline shared by every awaited stage of one gen flow
/// (bug #744 — the budget, enforced INSIDE the flow so the transactional
/// cleanup and the stage-boundary aborts work as designed).
class FlowDeadline {
  FlowDeadline(this.budget) : _startedAt = DateTime.now();

  /// The total budget the flow was given.
  final Duration budget;

  final DateTime _startedAt;

  /// Time left before the budget expires (never negative). A zero
  /// remaining budget makes [Future.timeout] fire immediately, so an
  /// abandoned continuation aborts at its next stage boundary.
  Duration remaining() {
    final left = budget - DateTime.now().difference(_startedAt);
    return left.isNegative ? Duration.zero : left;
  }

  /// Whether the budget has already been exhausted.
  bool get expired => remaining() == Duration.zero;
}

/// Thrown from INSIDE the gen flow when a stage outlives the shared
/// deadline (bug #744 hardening). Throwing inside — not from a wrapper —
/// is the point: the flow's transactional cleanup (remove what this
/// attempt created) runs before the classification surfaces, so a
/// timed-out gen cannot leave an orphan artifact that would poison the
/// next run with an FR-008 ownership conflict.
class GenFlowTimeout implements Exception {
  GenFlowTimeout(this.stage);

  /// The flow stage that outlived the budget.
  final String stage;

  @override
  String toString() => 'gen flow timed out at the "$stage" stage';
}

/// The kind-selected writer pair for one gen flow (issue #841): the two
/// writer tear-offs, so the write path and the staleness re-render share
/// one dispatch decision. Both theme-harness writers expose the same
/// `write` signatures as the plain-function pair.
typedef GenWriterPair = ({
  Future<void> Function({
    required Behavior behavior,
    required String testPath,
    required String subjectPath,
    bool golden,
  })
  writeTest,
  Future<void> Function({
    required Behavior behavior,
    required String subjectPath,
  })
  writeSubject,
});
