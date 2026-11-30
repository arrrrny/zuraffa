/// `zfa tdd view <behavior-id>` — the deterministic view-builder generator
/// surface for widget-kind behaviors (issue #939).
///
/// Bug #939: the widget lane (bug #830) drives a UI behavior to an honest
/// RED and then DEAD-ENDS — `zfa tdd make` reports `unexpressible` for
/// every widget-kind behavior because the planner is description-keyed
/// (by design) and UI prose never maps to `entity create`/`make`/`build`,
/// while the composition fallback gated on acceptance-kind rows only. A
/// UI-rich spec could never complete the loop: it always stopped at
/// `<id>:make` on the first widget behavior.
///
/// This command is the missing widget make path, scoped to the tdd plugin
/// for the same reason `zfa tdd func`/`tdd wire` are (bug #610 design
/// decision): the subject contract (`SubjectWriter` stubs, registry
/// artifacts, test lists) is owned by the tdd plugin, and a core command
/// would need a core→plugin dependency the architecture forbids.
///
/// The command:
///   1. Resolves the behavior's registry record (same resolution rules
///      as `func`/`wire`/`make`) and its `subject_path` artifact.
///   2. Parses the gen'd view-builder stub — the
///      `Widget <name>() => throw UnimplementedError(...);` shape
///      (bug #830) OR the `Widget <name>() => const SizedBox.shrink();`
///      INERT shape (issue #959) SubjectWriter emits for widget-kind
///      rows — the view step rewrites either red surface to the
///      composed view (issue #1141: the regeneration loop must run
///      gen → view end-to-end on fresh stubs).
///   3. Derives the minimal view composition from two DECLARED sources,
///      never from the test (044 ownership contract):
///        - the behavior description's scenario assertions (issue #964
///          finder-kind taxonomy — the same classification
///          `behavior_test_writer.dart` uses for the paired test's
///          verb-matched assertions): presence literals render one
///          `Text` each so the paired test can actually flip green;
///          route/enabled-state literals render a labeled button
///          affordance; absence literals render nothing;
///        - the spec's declared Presentation layer contract (the
///          zuraffa-1.0 template's `### Layer Contracts → **Presentation**`
///          section, read back through `TestListReader.readLayerContracts`,
///          the same information `zfa make --with=vpc` uses for
///          presenters): each declared component token maps to a
///          deterministic always-compiling core-Flutter stand-in.
///   3b. Issue #1141 — the localization audit: the RENDERED view is
///      audited BEFORE any write (errors-are-an-API). Every quoted
///      user-facing string must trace to a ledger surface (derived from
///      the declared test list rows + Presentation contract + key
///      table); a declared key's anchor may never render as a quoted
///      literal (the key is the contract). Violations refuse the write
///      with `--> fix:` lines — a machine-generated view that would
///      fail the host's 100% localization gate never lands.
///   4. Replaces ONLY the stub declaration with the minimal view: a
///      private-ish `StatelessWidget` skeleton plus the view-builder
///      returning it. Scenario-specific behavior inside the view
///      (navigation, validation, state) is the sanctioned handcraft seam
///      — the loop only needs to REACH green through a generated
///      skeleton, exactly as func subjects do (issue #939 remediation).
///   5. Is idempotent: a subject with no `UnimplementedError` left is
///      reported `already-implemented` and exits 0, so a resumed
///      pipeline re-running the step stays green.
///
/// Determinism: the same registry record + test list + stub always render
/// the same bytes (no timestamps, no ordering hazards — component tokens
/// are de-duplicated order-preservingly). This is a hard constraint of
/// the widget make path (VISION §4 determinism, issue #939).
///
/// The machine contract is the summary line
/// `view: behavior=<id> outcome=<label> feature=<feature>` as the final
/// stdout line on every code path; exit 0 means exactly "scaffolded (or
/// already implemented)".
library;

import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../services/artifact_registry.dart';
import '../services/behavior_test_writer.dart' show BehaviorTestWriter;
import '../services/feature_path_resolver.dart';
import '../services/finder_taxonomy.dart';
import '../services/i18n_key_contract.dart';
import '../services/nuance_receipts.dart';
import '../services/path_canonicalizer.dart';
import '../services/platform_layout_contract.dart';
import '../services/spec_parser.dart' show LayerContract;
import '../../../skin/contract/adaptive_skin_contract.dart';
import '../../../skin/contract/adaptive_skin_contract_parser.dart';
import '../services/tdd_generation_receipt.dart';
import '../services/test_list_reader.dart';
import '../services/ui_ledger_projection.dart';
import '../services/widget_vocabulary_gate.dart';
import '../../skin/vocabulary/ui_node_registry.dart';
import '../../../tdd/services/ui_ledger_builder.dart';
import '../services/verdict_emitter.dart';
import '../models/verdict_envelope.dart';
import '../tdd_plugin.dart';
import '../../../config/zfa_config.dart';
import '../../../core/project/project_root.dart';

/// Outcome labels for the machine-readable summary line.
enum ViewOutcome {
  scaffolded('scaffolded'),
  alreadyImplemented('already-implemented'),
  runnerError('runner-error');

  const ViewOutcome(this.label);
  final String label;
}

class ViewCommand extends Command<void> {
  ViewCommand(this.plugin) {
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
          'Feature name (e.g. 002-login). Restricts target resolution '
          'to specs/<feature>/tdd/artifacts.json. When omitted, every '
          'feature registry is scanned.',
    );
    argParser.addOption(
      'project',
      aliases: const ['project-root'],
      help:
          'Project root containing specs/, test/, and lib/. When omitted, '
          'the current working directory is used.',
    );
    argParser.addOption(
      'i18n-expansion',
      help:
          'Comma-separated expansion locales for the optional i18n tier '
          '(issue #965), e.g. "de". Each locale\'s strings_<loc>.i18n.json '
          'is scaffolded alongside the base locale. Overrides the '
          '.zfa.json `tdd.i18nExpansion` default.',
    );
  }

  final TddPlugin plugin;

  /// Issue #969: the envelope carrier the wrapper reads on exit.
  final VerdictContext _verdict = VerdictContext();

  @override
  String get name => 'view';

  @override
  String get description =>
      'Generate the deterministic minimal view for a widget-kind behavior '
      'from its declared Presentation layer contract and scenario literals '
      '— the view-builder generation surface of the pipeline (issue #939).';

  @override
  String get invocation =>
      'zfa tdd view <behavior-id> [--feature <name>] [--project <path>]';

  @override
  Future<void> run() => runWithVerdictEnvelope(this, _verdict, _run);

  Future<void> _run() async {
    final rest = argResults?.rest ?? const <String>[];
    final behaviorId = rest.isNotEmpty ? rest.first : null;
    if (behaviorId == null || behaviorId.isEmpty) {
      print('zfa tdd view: behavior id is required. Usage: $invocation');
      _printSummary(
        behavior: '-',
        outcome: ViewOutcome.runnerError,
        feature: 'unknown',
      );
      exitCode = 1;
      return;
    }
    final featureFlag = argResults?['feature'] as String?;
    final projectFlag = argResults?['project'] as String?;
    final cwd = projectFlag != null && projectFlag.isNotEmpty
        ? p.absolute(projectFlag)
        : ProjectRoot.find(anchorDir: 'specs');

    // -------------------------------------------------------------
    // 1. Resolve the behavior's registry record (FR-001/FR-002 shape).
    // -------------------------------------------------------------
    _Resolved? resolved;
    try {
      resolved = await _resolve(cwd, behaviorId, featureFlag);
    } on _ViewResolutionError catch (e, st) {
      st.toString();

      print('zfa tdd view: ${e.message}');
      _printSummary(
        behavior: behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: featureFlag ?? 'unknown',
      );
      exitCode = 1;
      return;
    }
    if (resolved == null) {
      print(
        'zfa tdd view: unknown behavior id "$behaviorId". No matching '
        'record in any specs/<feature>/tdd/artifacts.json'
        '${featureFlag != null && featureFlag.isNotEmpty ? ' for feature $featureFlag' : ''}. Run `zfa tdd gen $behaviorId` first.',
      );
      _printSummary(
        behavior: behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: featureFlag ?? 'unknown',
      );
      exitCode = 1;
      return;
    }
    final record = resolved.record;
    final description = record.descriptionSegment;
    print('zfa tdd view: behavior ${record.behaviorId}');
    print('   feature: ${resolved.featureName}');
    print('   description: $description');

    // -------------------------------------------------------------
    // 2. The subject artifact must exist (gen wrote it).
    // -------------------------------------------------------------
    final recordedSubject = record.subjectPath;
    final normalizedCwd = p.normalize(p.absolute(cwd));
    final subjectPath = p.normalize(
      p.isAbsolute(recordedSubject)
          ? recordedSubject
          : p.join(normalizedCwd, recordedSubject),
    );
    // macOS (and any symlinked temp root): the recorded path may come
    // through one side of a symlink (`/var/...`) while the project root
    // resolves through the other (`/private/var/...`). Compare CANONICAL
    // forms — an unresolved comparison misreads the project's own
    // subject as "outside the project root".
    String canonicalRoot;
    try {
      canonicalRoot = await Directory(normalizedCwd).resolveSymbolicLinks();
    } on FileSystemException {
      // Symmetric with the subject side below: a root that cannot resolve
      // is canonicalized through its nearest EXISTING ancestor, never left
      // raw (review of #1611).
      canonicalRoot = await canonicalizeMissingPath(normalizedCwd);
    }
    String canonicalSubject;
    try {
      canonicalSubject = await File(subjectPath).resolveSymbolicLinks();
    } on FileSystemException {
      // A missing subject file (the U-V3 artifact case) has nothing to
      // resolve: canonicalize through its nearest EXISTING ancestor and
      // re-append the remaining segments. Taking the raw path here made
      // a symlinked temp root (`/var/folders` → `/private/var/folders`
      // on macOS) read the project's own recorded path as "outside the
      // project root" — the wrong refusal branch (issue #1603; the same
      // fix wire carries since pull/1516 review, c1e287da).
      canonicalSubject = await canonicalizeMissingPath(subjectPath);
    }
    if (!p.equals(canonicalRoot, canonicalSubject) &&
        !p.isWithin(canonicalRoot, canonicalSubject)) {
      print(
        'zfa tdd view: the registry record for behavior '
        '"${record.behaviorId}" points outside the project root at '
        '"$recordedSubject". Run `zfa tdd gen ${record.behaviorId}` to '
        'restore its artifacts.',
      );
      _printSummary(
        behavior: record.behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: resolved.featureName,
      );
      exitCode = 1;
      return;
    }
    final subjectFile = File(subjectPath);
    if (!await subjectFile.exists()) {
      print(
        'zfa tdd view: the registry record for behavior '
        '"${record.behaviorId}" points to a missing subject file at '
        '"$recordedSubject". Run `zfa tdd gen ${record.behaviorId}` to '
        'restore its artifacts.',
      );
      _printSummary(
        behavior: record.behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: resolved.featureName,
      );
      exitCode = 1;
      return;
    }

    // -------------------------------------------------------------
    // 3. Parse the stub and gather the declared composition inputs.
    // -------------------------------------------------------------
    final raw = await subjectFile.readAsString();
    // Issue #1141: SubjectWriter emits TWO red shapes for widget-kind
    // rows — the throwing stub (bug #830) and, since issue #959, the
    // INERT stub (`Widget <name>() => const SizedBox.shrink();`). The
    // view step rewrites either; anything else is a hand-written file
    // this command refuses to guess at (or an already-implemented view
    // on a resumed pipeline).
    final stub =
        _stubSignature.firstMatch(raw) ?? _inertStubSignature.firstMatch(raw);
    if (stub == null) {
      final hasUnimplementedError = raw.contains('UnimplementedError');
      if (hasUnimplementedError) {
        print(
          'zfa tdd view: subject at "$recordedSubject" carries an '
          'UnimplementedError in an unrecognized shape — refusing to '
          'rewrite a file this command did not generate.',
        );
        _printSummary(
          behavior: record.behaviorId,
          outcome: ViewOutcome.runnerError,
          feature: resolved.featureName,
        );
        exitCode = 1;
      } else {
        // Idempotent re-run (resumed pipeline): nothing to do.
        print(
          'zfa tdd view: subject at "$recordedSubject" is already '
          'implemented — nothing to scaffold.',
        );
        _printSummary(
          behavior: record.behaviorId,
          outcome: ViewOutcome.alreadyImplemented,
          feature: resolved.featureName,
        );
      }
      return;
    }
    // The stub's function NAME is preserved: the paired (immutable)
    // test calls `subject.<name>()` and must keep compiling against
    // the scaffolded signature (044 ownership contract).
    final functionName = stub.group(2)!;

    // Declared source 1 — the scenario assertions the paired widget test
    // emits (issue #964 finder-kind taxonomy: the same classification
    // behavior_test_writer applies when deriving the test's assertions,
    // issue #912 defect 3). Presence literals render as Text; route
    // literals render as a navigation affordance (never the route name
    // as on-screen text — that was the certified lie of issue #964);
    // absence literals render nothing.
    final analysis = FinderTaxonomy.analyze(description);

    // Declared source 2 — the Presentation layer contract (the
    // zuraffa-1.0 template's `### Layer Contracts → **Presentation**`
    // section, written by plan into the test list).
    final featureDir = resolved.featureDir;
    final components = await _presentationComponents(featureDir);
    if (components.isEmpty) {
      print(
        '   contract: no Presentation layer contract declared — '
        'composing the scenario literals only',
      );
    } else {
      print('   contract: ${components.join(', ')}');
    }

    // EPIC 3 / issue #1134, lane 4 — the widget vocabulary gate (the
    // same gate `zfa tdd plan` enforces, defense in depth): every
    // declared component token is validated against the `zfa ui
    // schema` vocabulary — the built-ins MERGED with the project's
    // registered composites (`.zfa/ui/components/`, the same merge
    // `zfa ui schema` exports) — BEFORE any write. An out-of-vocabulary
    // reference (grid/table — not implemented, the #1149 removal)
    // refuses the view: no unchecked layout code is ever emitted
    // (exit criterion 3).
    final vocabularyViolations = WidgetVocabularyGate.validate(
      components,
      vocabulary: NodeRegistry.load(projectRoot: normalizedCwd).allNames,
    );
    if (vocabularyViolations.isNotEmpty) {
      print(
        'zfa tdd view: widget vocabulary gate FAILED — '
        '${vocabularyViolations.length} out-of-vocabulary component '
        'token(s); no artifacts written:',
      );
      for (final violation in vocabularyViolations) {
        print('   - ${violation.message}');
      }
      _printSummary(
        behavior: record.behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: resolved.featureName,
      );
      exitCode = 1;
      return;
    }

    // Declared source 4 — the platform layout contract (issue #1142,
    // extending #1004's adaptive slots and #1102's runtime auditor):
    // the Presentation table declares the platform layout slots per
    // feature with an `adaptive_layouts` bullet. A feature that declares
    // no slots keeps the single-layout skeleton (zero drift); a feature
    // that declares slots gets the AdaptiveViewState skeleton with one
    // layout stub per slot, each traced independently in the coverage
    // ledger. A malformed declaration refuses BEFORE any write
    // (errors-are-an-API).
    List<String> layoutSlots;
    try {
      layoutSlots =
          (await _platformLayoutContract(featureDir))?.slots ?? const [];
    } on PlatformLayoutContractException catch (error) {
      print('zfa tdd view: ${error.message}');
      _printSummary(
        behavior: record.behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: resolved.featureName,
      );
      exitCode = 1;
      return;
    }
    if (layoutSlots.isEmpty) {
      print('   layouts: no platform slots declared — single-layout view');
    } else {
      print(
        '   layouts: ${layoutSlots.join(', ')} — AdaptiveViewState with '
        'one layout stub per slot (issue #1142)',
      );
    }

    // Declared source 3 — the i18n key contract (issue #965): the key is
    // the contract, the literal is the anchor. Anchored scenario literals
    // render the slang accessor `t.<key>`; missing declared keys are
    // scaffolded into lib/i18n so the host's localization gate passes
    // mechanically. A malformed `key:` token refuses BEFORE any write.
    final I18nKeyTable i18nKeys;
    try {
      i18nKeys = await _loadI18nKeys(featureDir);
    } on I18nKeyContractParseException catch (error) {
      print('zfa tdd view: ${error.message}');
      _printSummary(
        behavior: record.behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: resolved.featureName,
      );
      exitCode = 1;
      return;
    }
    final keyedAnalysis = FinderTaxonomy.resolveKeys(analysis, i18nKeys);
    final keyedSurfaces = keyedAnalysis.assertions
        .where((a) => a.kind == LiteralKind.key)
        .toList(growable: false);
    if (i18nKeys.isEmpty) {
      print('   i18n: no keys declared — EN-literal fallback (issue #965)');
    } else if (keyedSurfaces.isEmpty) {
      print(
        '   i18n: ${i18nKeys.contracts.length} key(s) declared, none '
        'anchored to this behavior\'s literals',
      );
    } else {
      print(
        '   i18n: ${keyedSurfaces.length} keyed surface(s) '
        '(${keyedSurfaces.map((a) => a.literal).join(', ')})',
      );
    }
    // Scaffold missing declared keys (merge; existing values never
    // clobbered) even when THIS behavior's literals are unkeyed — the
    // localization gate needs every declared key present. Expansion
    // locales (issue #965 optional tier) scaffold alongside the base.
    // Issue #1141: the scaffold runs only AFTER the pre-write audit
    // passes (errors-are-an-API — a refused view writes nothing).

    // -------------------------------------------------------------
    // 4. Emit the deterministic minimal view (issue #939 remediation).
    // -------------------------------------------------------------
    final viewClass = _viewClassName(record.behaviorId);
    final scaffolded = _renderView(
      behaviorId: record.behaviorId,
      criterion: record.sourceCriterion,
      description: description,
      functionName: functionName,
      viewClass: viewClass,
      analysis: keyedAnalysis,
      components: components,
      layoutSlots: layoutSlots,
    );
    // The gen'd stub carries a doc-comment block immediately above the
    // declaration ("Throws [UnimplementedError] until the real
    // implementation lands.", the bug #830 shape). It documents the
    // STUB, not the implementation — include it in the replacement so
    // the scaffolded file neither keeps a stale throw-contract nor
    // trips the idempotency probe on a resumed pipeline's re-run.
    var blockStart = stub.start;
    while (true) {
      final lineStart = raw.lastIndexOf('\n', blockStart - 2) + 1;
      final line = raw.substring(lineStart, blockStart);
      if (RegExp(r'^\s*///').hasMatch(line)) {
        blockStart = lineStart;
      } else {
        break;
      }
    }
    final updated = raw.replaceRange(blockStart, stub.end, scaffolded);
    // Issue #965: keyed surfaces need the host's generated slang accessor.
    // The import lands after the last existing top-level import (or after
    // `library;`) — exactly once, only when a keyed surface is emitted.
    final updatedWithImport = keyedSurfaces.isEmpty
        ? updated
        : _withI18nImport(
            updated,
            I18nScaffold.accessorImport(
              projectRoot: normalizedCwd,
              fromDir: p.dirname(subjectPath),
            ),
          );

    // -------------------------------------------------------------
    // 4b. Issue #1141 — the localization audit (BEFORE any write).
    // -------------------------------------------------------------
    // Every quoted user-facing string in the rendered view must trace
    // to a ledger surface (the declared test list rows + Presentation
    // contract + key table), and a declared key's anchor may never
    // render as a quoted literal. A violation refuses the write with
    // per-violation `--> fix:` lines — the machine-generated view that
    // would fail the host's 100% localization gate never lands.
    final auditLedger = await _auditLedger(
      featureDir: featureDir,
      fallbackBehaviorId: record.behaviorId,
      fallbackDescription: description,
      components: components,
      keys: i18nKeys,
    );
    final audit = UiViewAudit.audit(
      viewSource: updatedWithImport,
      ledger: auditLedger,
      anchorToKey: i18nKeys.anchorToKey,
      // The behavior-id marker (#939) plus the #1142 per-platform TODO
      // placeholders — the adaptive_layout_scaffold_builder seam markers
      // are generator identity, never user-facing copy.
      markerLiterals: [
        record.behaviorId,
        ..._todoMarkers(viewClass: viewClass, slots: layoutSlots),
      ],
    );
    if (!audit.isClean) {
      print(
        'zfa tdd view: i18n audit FAILED — '
        '${audit.violations.length} violation(s); no artifacts written:',
      );
      for (final violation in audit.violations) {
        print('   - ${violation.message}');
      }
      _printSummary(
        behavior: record.behaviorId,
        outcome: ViewOutcome.runnerError,
        feature: resolved.featureName,
      );
      exitCode = 1;
      return;
    }
    print(
      '   i18n audit: clean — ${audit.ledgerRowCount} surface(s) '
      'declared, 0 violation(s) (issue #1141)',
    );

    // The scaffold (post-audit): missing declared keys land in lib/i18n.
    if (i18nKeys.isNotEmpty) {
      final scaffolded = I18nScaffold.ensure(
        I18nScaffold.baseFilePath(normalizedCwd),
        i18nKeys.contracts,
      );
      print(
        '   scaffold: lib/i18n/strings.i18n.json '
        '(${scaffolded ? 'missing keys scaffolded' : 'already complete'})',
      );
      final expansionLocales = _resolveI18nExpansion(argResults, normalizedCwd);
      for (final locale in expansionLocales) {
        final expanded = I18nScaffold.ensure(
          I18nScaffold.expansionFilePath(normalizedCwd, locale),
          i18nKeys.contracts,
        );
        print(
          '   scaffold: lib/i18n/strings_$locale.i18n.json '
          '(${expanded ? 'missing keys scaffolded' : 'already complete'})',
        );
      }
    }

    await subjectFile.writeAsString(updatedWithImport);
    // Issue #969 T003: the scaffolded subject becomes self-certifying.
    await TddGenerationReceipts.writeBestEffort(
      projectRoot: normalizedCwd,
      command: 'tdd view',
      target: record.behaviorId,
      feature: resolved.featureName,
      files: {subjectPath: 'update'},
    );
    // #807 receipt: record the scaffolded file for the provenance
    // ledger so `zfa proof check` recognises it.
    try {
      final receipts = NuanceReceipts(
        featureDir: resolved.featureDir,
        projectRoot: normalizedCwd,
      );
      await receipts.record(
        file: p.relative(subjectPath, from: normalizedCwd),
        reason: 'generated by zfa tdd view',
        adapter: 'view',
      );
    } catch (_) {
      // receipt recording is best-effort; don't break the main flow
    }
    print('   scaffolded: $recordedSubject (view: $viewClass)');
    _printSummary(
      behavior: record.behaviorId,
      outcome: ViewOutcome.scaffolded,
      feature: resolved.featureName,
    );
  }

  // -------------------------------------------------------------------
  // Resolution + rendering helpers (mirror func_command.dart).
  // -------------------------------------------------------------------

  /// The gen'd widget-stub shape SubjectWriter emits for widget-kind
  /// rows (bug #830): `Widget <name>() => throw UnimplementedError(...);`
  static final RegExp _stubSignature = RegExp(
    r'^(Widget)[ \t]+([A-Za-z_][A-Za-z0-9_]*)\(\)[ \t]*=>[ \t]*'
    r'throw[ \t]+UnimplementedError\([^;\r\n]*\);[ \t]*$',
    multiLine: true,
  );

  /// The INERT widget-stub shape SubjectWriter emits since issue #959:
  /// `Widget <name>() => const SizedBox.shrink();` — a valid widget that
  /// displays nothing (red is certified on the authored assertions, not
  /// the guard). Issue #1141: the view step rewrites this shape too, so
  /// the regeneration loop runs gen → view end-to-end on fresh stubs.
  static final RegExp _inertStubSignature = RegExp(
    r'^(Widget)[ \t]+([A-Za-z_][A-Za-z0-9_]*)\(\)[ \t]*=>[ \t]*'
    r'const[ \t]+SizedBox\.shrink\(\);[ \t]*$',
    multiLine: true,
  );

  /// The declared component tokens of the feature's Presentation layer
  /// contract, de-duplicated order-preservingly. `key:` tokens (issue
  /// #965) are i18n SURFACES, not components — they never render as
  /// labeled stand-ins. The #1142 platform-slot declaration bullets
  /// (`adaptive_layouts` and aliases) are SLOT declarations, not
  /// components — their tokens never render as stand-ins either.
  /// Empty when the feature's test list declares no
  /// `Presentation` section (the view then composes the scenario
  /// assertions only — still deterministic).
  static Future<List<String>> _presentationComponents(String featureDir) async {
    try {
      final contracts = await TestListReader(featureDir).readLayerContracts();
      // The single derivation (issue #1142): the same component-token
      // extraction plan's ledger projection uses, so the skeleton and
      // the ledger can never disagree on what a component IS.
      return UiLedgerProjection.componentTokensOf(contracts);
    } on TestListReadException {
      // An unreadable list degrades to the literal-only composition —
      // the same fail-open note discipline _rowKind applies to kinds
      // (the kind/contract is an optimization over the deterministic
      // default; other steps re-surface malformation honestly).
      return const [];
    }
  }

  /// The declared i18n key table of the feature's Presentation layer
  /// contract (issue #965). A malformed `key:` token THROWS — the caller
  /// refuses before any write (errors-are-an-API); an unreadable list
  /// degrades to the empty table (the same fail-open note discipline as
  /// the component tokens above).
  static Future<I18nKeyTable> _loadI18nKeys(String featureDir) =>
      I18nKeyTable.loadForFeature(featureDir);

  /// Issue #1141: the audit's ledger rows — derived from the DECLARED
  /// test list rows (the plan artifact is the ledger of record; a view
  /// whose literals drift from the declared rows surfaces as untraced)
  /// plus the Presentation component tokens and the key table. When no
  /// list is readable (a fixture, or a pre-plan edge), the composition's
  /// own record is the fallback source — the non-i18n zero-drift world
  /// (a behavior's own scenario literals are always declared rows of
  /// their view).
  static Future<List<UiSurfaceRow>> _auditLedger({
    required String featureDir,
    required String fallbackBehaviorId,
    required String fallbackDescription,
    required List<String> components,
    required I18nKeyTable keys,
  }) async {
    List<LedgerBehaviorInput> behaviors;
    try {
      behaviors = [
        for (final row in await TestListReader(featureDir).read())
          LedgerBehaviorInput(id: row.id, description: row.description),
      ];
    } on TestListReadException {
      behaviors = [
        LedgerBehaviorInput(
          id: fallbackBehaviorId,
          description: fallbackDescription,
        ),
      ];
    }
    return UiLedgerProjection.rows(
      behaviors: behaviors,
      keys: keys,
      componentTokens: components,
    );
  }

  /// Resolves the expansion locales for the optional i18n tier (issue
  /// #965): the explicit `--i18n-expansion` flag wins over the `.zfa.json`
  /// `tdd.i18nExpansion` project default; the fallback is no tier.
  static List<String> _resolveI18nExpansion(dynamic args, String cwd) {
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

  /// Insert `import '<uri>';` after the last top-level import of [source]
  /// (or after `library;` when no imports exist). Idempotent.
  static String _withI18nImport(String source, String uri) {
    if (source.contains("import '$uri';")) return source;
    final importLine = "import '$uri';";
    final imports = RegExp(
      r'^[ \t]*import\b.*;[ \t]*$',
      multiLine: true,
    ).allMatches(source).toList();
    if (imports.isNotEmpty) {
      final last = imports.last;
      return source.replaceRange(last.end, last.end, '\n$importLine');
    }
    final libIndex = source.indexOf('library;');
    if (libIndex >= 0) {
      final lineEnd = source.indexOf('\n', libIndex);
      final at = lineEnd >= 0 ? lineEnd : source.length;
      return source.replaceRange(at, at, '\n$importLine');
    }
    return '$importLine\n$source';
  }

  /// The deterministic view class name for a behavior id: the id's
  /// alphanumeric characters, Pascal-cased, suffixed `View` (e.g.
  /// `A1` → `A1View`, `B-042` → `B042View`). A leading digit prefixes
  /// `Behavior` so the identifier always compiles.
  static String _viewClassName(String behaviorId) {
    final sanitized = behaviorId.replaceAll(RegExp(r'[^0-9a-zA-Z]'), '');
    if (sanitized.isEmpty) return 'BehaviorView';
    final first = sanitized.substring(0, 1).toUpperCase();
    final rest = sanitized.substring(1);
    final pascal = RegExp(r'^[0-9]').hasMatch(sanitized)
        ? 'Behavior$first$rest'
        : '$first$rest';
    return '${pascal}View';
  }

  /// Render the view-builder implementation that replaces the stub
  /// declaration (issue #939 remediation 1). The composition is:
  ///   1. one surface per scenario assertion (issue #964 finder-kind
  ///      taxonomy): a presence literal renders a `Text` (satisfying the
  ///      paired test's presence assertions); a route or enabled-state
  ///      literal renders a labeled `ElevatedButton` affordance — never
  ///      the route name as on-screen text, which was the certified lie
  ///      of issue #964; an absence literal renders nothing (rendering
  ///      it would honestly fail the paired absence assertion);
  ///   2. one deterministic stand-in per declared Presentation component
  ///      (composes the declared contract; unknown components render as
  ///      labeled placeholders — never invented semantics).
  ///
  /// A view with NEITHER assertions nor components carries the behavior
  /// id as a traceable marker text. Scenario-specific behavior
  /// (navigation, validation, state) is the sanctioned handcraft seam —
  /// the header comment names it, the loop only certifies compile +
  /// verb-matched assertions.
  ///
  /// Issue #1142: a feature whose Presentation contract declares
  /// platform layout slots renders the ADAPTIVE shape — an
  /// `AdaptiveViewState` skeleton with one layout stub per declared
  /// slot (the production ZikZak login shape), each stub carrying the
  /// composed surfaces plus the adaptive_layout_scaffold_builder TODO
  /// placeholder. An empty [layoutSlots] keeps the single-layout
  /// skeleton (zero drift for features that never declare slots).
  static String _renderView({
    required String behaviorId,
    required String criterion,
    required String description,
    required String functionName,
    required String viewClass,
    required ScenarioAnalysis analysis,
    required List<String> components,
    List<String> layoutSlots = const [],
  }) {
    final children = _composedChildren(
      behaviorId: behaviorId,
      analysis: analysis,
      components: components,
    );
    final body = children.join('\n');
    final header = _commentSafe(description);
    if (layoutSlots.isEmpty) {
      return '''
/// View-builder subject for behavior $behaviorId (issue #939): returns
/// the deterministic minimal view composed from the declared Presentation
/// layer contract and the scenario assertions of the behavior description
/// (issue #964 finder-kind taxonomy: presence literals render as Text,
/// route/enabled-state literals as a labeled affordance, absence literals
/// render nothing). Scenario-specific behavior (navigation, validation,
/// state) is the sanctioned handcraft seam — implement it in [$viewClass].
Widget $functionName() => $viewClass();

/// The minimal view for behavior $behaviorId (issue #939 skeleton).
///
/// $header
class $viewClass extends StatelessWidget {
  const $viewClass({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
$body
      ],
    );
  }
}''';
    }
    return _renderAdaptiveView(
      behaviorId: behaviorId,
      description: description,
      functionName: functionName,
      viewClass: viewClass,
      header: header,
      body: body,
      slots: layoutSlots,
    );
  }

  /// The composed child lines of the minimal view — the shared
  /// derivation the single-layout (#939) and adaptive (#1142) shapes
  /// both render, so a slot's layout stub satisfies the SAME declared
  /// surfaces the paired widget test asserts.
  static List<String> _composedChildren({
    required String behaviorId,
    required ScenarioAnalysis analysis,
    required List<String> components,
  }) {
    final children = <String>[
      for (final assertion in analysis.assertions)
        if (assertion.assertionClass == ScenarioAssertionClass.presence)
          // Issue #965: keyed surfaces render the slang accessor — code
          // identity, never a quoted EN literal (the host's localization
          // gate hard-fails quoted user-facing strings).
          assertion.kind == LiteralKind.key
              ? '            Text(${assertion.literal}),'
              : "            Text('${BehaviorTestWriter.escapeDartString(assertion.literal)}'),"
        else if (assertion.assertionClass != ScenarioAssertionClass.absence)
          assertion.kind == LiteralKind.key
              ? '            ElevatedButton(\n'
                    '              onPressed: () {},\n'
                    '              child: Text(${assertion.literal}),\n'
                    '            ),'
              : '            ElevatedButton(\n'
                    '              onPressed: () {},\n'
                    "              child: Text('${BehaviorTestWriter.escapeDartString(assertion.literal)}'),\n"
                    '            ),',
      for (final component in components) _standIn(component),
    ];
    if (children.isEmpty) {
      children.add(
        "            Text('${BehaviorTestWriter.escapeDartString(behaviorId)}'),",
      );
    }
    return children;
  }

  /// The per-platform TODO placeholder literals (#1142): the
  /// adaptive_layout_scaffold_builder seam marker per declared slot —
  /// `TODO: Implement <view> <slot> layout`. Generator identity, allow-
  /// listed in the localization audit and emitted inside every layout
  /// stub.
  static List<String> _todoMarkers({
    required String viewClass,
    required List<String> slots,
  }) => [for (final slot in slots) 'TODO: Implement $viewClass $slot layout'];

  /// The snake identifier the per-slot keys use (`A001View` → `a001`,
  /// the same `View`-suffix strip the adaptive_layout_scaffold_builder
  /// applies to the view name).
  static String _slotKeyPrefix(String viewClass) =>
      viewClass.replaceAll('View', '').toLowerCase();

  /// The AdaptiveViewState skeleton (issue #1142): a StatefulWidget whose
  /// state resolves the declared platform slot in build (the production
  /// login's `_resolveSlot` shape) and renders THAT slot's layout stub,
  /// one per declared slot, each carrying the composed surfaces plus the
  /// adaptive_layout_scaffold_builder TODO placeholder. The per-slot key
  /// (`<snake>-slot-<slot>`) is the branch identity the paired test and
  /// the #1102 runtime auditor resolve — a layout that never renders is
  /// a coverage gap the ledger names per platform.
  static String _renderAdaptiveView({
    required String behaviorId,
    required String description,
    required String functionName,
    required String viewClass,
    required String header,
    required String body,
    required List<String> slots,
  }) {
    final snake = _slotKeyPrefix(viewClass);
    final narrowSlot = slots.first;
    // The wide-surface branch cases: the host-platform mappings the
    // production login resolves (ios/android/macos), emitted ONLY for
    // declared slots, in the canonical TargetPlatform order.
    final platformCases = <String>[
      if (slots.contains('ios'))
        "      case TargetPlatform.iOS:\n        return 'ios';",
      if (slots.contains('android'))
        "      case TargetPlatform.android:\n        return 'android';",
      if (slots.contains('macos'))
        "      case TargetPlatform.macOS:\n        return 'macos';",
    ];
    // EPIC 3 / issue #1134 review — the WIDTH-defined slots (the
    // adaptive_layout_scaffold_builder targets: tablet, desktop) are
    // reachable in the generated resolver too. Without these branches a
    // declared tablet/desktop stub could never render — the resolver
    // knew only the host-platform slots — so the contract's accepted
    // vocabulary emitted dead layouts.
    final widthBranches = <String>[
      if (slots.contains('tablet')) "    if (width < 1024) return 'tablet';",
      if (slots.contains('desktop')) "    if (width >= 1024) return 'desktop';",
    ];
    final resolveSwitch = platformCases.isEmpty
        ? "    return '$narrowSlot';"
        : '    switch (Theme.of(context).platform) {\n'
              '${platformCases.join('\n')}\n'
              "      default:\n        return '$narrowSlot';\n    }";
    // The build switch: one case per non-default slot (declaration
    // order), the FIRST declared slot as the `_` fallback — the branch
    // the test environment resolves when no platform case matches.
    String layoutClassOf(String slot) =>
        '$viewClass${PlatformLayoutContract.classSuffix(slot)}Layout';
    final cases = <String>[
      for (final slot in slots.skip(1))
        "        '$slot' => const ${layoutClassOf(slot)}("
            "slotKey: Key('$snake-slot-$slot')),",
    ];
    final buildSwitch =
        '        ${cases.isEmpty ? '' : '${cases.join('\n')}\n'}'
        '_ => const ${layoutClassOf(narrowSlot)}('
        "slotKey: Key('$snake-slot-$narrowSlot')),";

    final layoutStubs = [
      for (final slot in slots)
        '''
/// The `$slot` slot layout stub for behavior $behaviorId (issue #1142):
/// the platform layout the skin fills — the TODO placeholder follows the
/// adaptive_layout_scaffold_builder pattern (spec 1004's platform
/// matrix; the #1102 runtime auditor reads the live branch through the
/// slot key). Traced independently in the coverage ledger: a slot no
/// green behavior exercised stays NOT-DONE there.
class ${layoutClassOf(slot)} extends StatelessWidget {
  const ${layoutClassOf(slot)}({super.key, required this.slotKey});

  /// The slot-identifying key (`$snake-slot-$slot`).
  final Key slotKey;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // TODO: Implement $viewClass $slot layout — the sanctioned
          // handcraft seam (the loop certifies compile + assertions).
          Text('TODO: Implement $viewClass $slot layout',
              textAlign: TextAlign.center),
$body
        ],
      ),
    );
  }
}''',
    ].join('\n\n');

    return '''
/// View-builder subject for behavior $behaviorId (issue #939): returns
/// the deterministic minimal view composed from the declared Presentation
/// layer contract and the scenario assertions of the behavior description
/// (issue #964 finder-kind taxonomy). Scenario-specific behavior
/// (navigation, validation, state) is the sanctioned handcraft seam —
/// implement it in [$viewClass] and its per-slot layouts.
Widget $functionName() => $viewClass();

/// The minimal adaptive view for behavior $behaviorId (issue #1142
/// skeleton): an AdaptiveViewState with one layout stub per declared
/// platform slot — the production shape the single-layout Column could
/// never be.
///
/// $header
class $viewClass extends StatefulWidget {
  const $viewClass({super.key});

  @override
  State<$viewClass> createState() => _${viewClass}State();
}

/// The AdaptiveViewState (issue #1142): platform slot resolution in
/// build, one branch per declared slot.
class _${viewClass}State extends State<$viewClass> {
  /// Resolves the platform slot for the current build: a phone-width
  /// surface is the `$narrowSlot` slot on every platform; wider surfaces
  /// branch on the declared width-defined slots (tablet/desktop) and
  /// then on the host platform (declared slots only).
  String _resolveSlot(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width < 600) return '$narrowSlot';
${widthBranches.isEmpty ? '' : '${widthBranches.join('\n')}\n'}$resolveSwitch
  }

  @override
  Widget build(BuildContext context) {
    final slot = _resolveSlot(context);
    return Scaffold(
      body: switch (slot) {
$buildSwitch
      },
    );
  }
}

$layoutStubs''';
  }

  /// The declared platform layout contract of the feature (issue
  /// #1142): the Presentation table's `adaptive_layouts` bullet, parsed
  /// through [PlatformLayoutContract]. EPIC 3 / issue #1134 lane 1
  /// (extending #1004): when no Presentation bullet declares slots, the
  /// feature's `## Skin Contract` `adaptive_slots` drive the skeleton
  /// (the contract drives generation) — resolved through
  /// [PlatformLayoutContract.resolve], the single derivation the plan
  /// ledger shares. Null when the feature declares no slots anywhere.
  ///
  /// A malformed Skin Contract slot THROWS
  /// [PlatformLayoutContractException] (errors-are-an-API — the plan
  /// refuses the same declaration); a MISSING spec.md or a contract-less
  /// spec degrades to no declaration (the fail-open discipline
  /// _presentationComponents applies — the contract is a declaration
  /// the deterministic default optimizes over, and the plan re-surfaces
  /// malformation honestly).
  static Future<PlatformLayoutContract?> _platformLayoutContract(
    String featureDir,
  ) async {
    final contracts = <LayerContract>[];
    try {
      contracts.addAll(await TestListReader(featureDir).readLayerContracts());
    } on TestListReadException {
      // An unreadable list degrades to no declaration — the same
      // fail-open note discipline _presentationComponents applies (the
      // kind/contract is an optimization over the deterministic default;
      // other steps re-surface malformation honestly).
      return null;
    }
    AdaptiveSkinContract? skinContract;
    final specFile = File(p.join(featureDir, 'spec.md'));
    if (await specFile.exists()) {
      try {
        skinContract = parseAdaptiveSkinContract(await specFile.readAsString());
      } on AdaptiveSkinContractParseException catch (error) {
        // A malformed Skin Contract SHAPE (an unknown field, a bad
        // nesting) is a declared-contract refusal like an unknown slot:
        // translate it so the caller's named refusal + machine-summary
        // path fires (errors-are-an-API) instead of the generic handler.
        throw PlatformLayoutContractException(
          'skin contract: ${error.message}',
        );
      }
    }
    return PlatformLayoutContract.resolve(
      contracts: contracts,
      skinContract: skinContract,
    );
  }

  /// The deterministic always-compiling core-Flutter stand-in for a
  /// declared Presentation component token (issue #939: the same
  /// information `zfa make --with=vpc` uses for presenters, composed
  /// into a compiling skeleton). Mapping table on the lowercased token;
  /// unknown tokens render as a labeled placeholder so every declared
  /// component surfaces in the skeleton without inventing semantics.
  static String _standIn(String component) {
    final label = BehaviorTestWriter.escapeDartString(component);
    final lower = component.toLowerCase();
    // NOTE: stand-ins are deliberately NON-const — the callback shapes
    // carry closures, which cannot sit inside a const list.
    if (lower.contains('input') || lower.contains('field')) {
      return '            TextField(),';
    }
    if (lower.contains('button')) {
      return "            ElevatedButton(onPressed: () {}, child: Text('$label')),";
    }
    if (lower.contains('checkbox')) {
      return '            Checkbox(value: false, onChanged: (_) {}),';
    }
    if (lower.contains('switch')) {
      return '            Switch(value: false, onChanged: (_) {}),';
    }
    if (lower.contains('slider')) {
      return '            Slider(value: 0, onChanged: (_) {}),';
    }
    if (lower.contains('progress') ||
        lower.contains('indicator') ||
        lower.contains('loading')) {
      return '            SizedBox(width: 24, height: 24, child: CircularProgressIndicator()),';
    }
    if (lower.contains('image') || lower.contains('avatar')) {
      return '            CircleAvatar(child: Icon(Icons.person)),';
    }
    if (lower.contains('icon')) {
      return '            Icon(Icons.circle),';
    }
    // Unknown component: a labeled placeholder (deterministic, compiling).
    return "            Text('$label'),";
  }

  /// Strip newlines from a description for safe single-line comment use.
  static String _commentSafe(String description) =>
      description.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();

  Future<_Resolved?> _resolve(
    String cwd,
    String behaviorId,
    String? featureFlag,
  ) async {
    final matches = <_Resolved>[];
    for (final entry in await _scanRegistries(cwd, featureFlag)) {
      final record = await entry.registry.findRecord(behaviorId);
      if (record != null) {
        matches.add(_Resolved(record, entry.featureName, entry.featureDir));
      }
    }
    if (matches.length > 1) {
      final list = matches.map((m) => m.featureName).join(', ');
      throw _ViewResolutionError(
        'ambiguous behavior id "$behaviorId" registered in multiple '
        'features: $list. Use --feature to disambiguate.',
      );
    }
    return matches.isEmpty ? null : matches.single;
  }

  Future<List<_RegistryEntry>> _scanRegistries(
    String cwd,
    String? featureFlag,
  ) async {
    if (featureFlag != null && featureFlag.isNotEmpty) {
      final resolved = TddFeaturePaths.resolveWithPin(
        projectRoot: cwd,
        featureRef: featureFlag,
      );
      return [
        _RegistryEntry(
          resolved.name,
          resolved.dir,
          ArtifactRegistry(featureDir: resolved.dir),
        ),
      ];
    }
    final specsDir = Directory(p.join(cwd, 'specs'));
    if (!await specsDir.exists()) return const [];
    final dirs = specsDir.listSync().whereType<Directory>().toList()
      ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    final entries = <_RegistryEntry>[];
    for (final dir in dirs) {
      final registryFile = File(p.join(dir.path, 'tdd', 'artifacts.json'));
      if (await registryFile.exists()) {
        entries.add(
          _RegistryEntry(
            p.basename(dir.path),
            dir.path,
            ArtifactRegistry(featureDir: dir.path),
          ),
        );
      }
    }
    return entries;
  }

  void _printSummary({
    required String behavior,
    required ViewOutcome outcome,
    required String feature,
  }) {
    print('view: behavior=$behavior outcome=${outcome.label} feature=$feature');
    // Issue #969: the outcome label IS the exit class.
    _verdict
      ..exitClass = outcome.label
      ..outcome = switch (outcome) {
        ViewOutcome.scaffolded => VerdictOutcome.pass,
        ViewOutcome.alreadyImplemented => VerdictOutcome.stopped,
        ViewOutcome.runnerError => VerdictOutcome.fail,
      }
      ..details['behavior'] = behavior
      ..feature = feature == 'unknown' ? null : feature;
  }
}

class _ViewResolutionError implements Exception {
  _ViewResolutionError(this.message);
  final String message;
  @override
  String toString() => message;
}

class _RegistryEntry {
  const _RegistryEntry(this.featureName, this.featureDir, this.registry);
  final String featureName;
  final String featureDir;
  final ArtifactRegistry registry;
}

class _Resolved {
  const _Resolved(this.record, this.featureName, this.featureDir);
  final ArtifactRecord record;
  final String featureName;
  final String featureDir;
}
