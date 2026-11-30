/// `zfa tdd gen <behavior-id>` — materializes a planned behavior into
/// exactly ONE test + ONE compilable subject (spec 044-test-tdd-generation,
/// FR-001..011).
///
/// The command:
///   1. Loads `specs/<feature>/tdd/test-list.md` through the SHARED
///      [TestListReader] (bug #617: gen previously carried a private
///      6-column parser that silently skipped the 4-column rows plan
///      writes, so every planned behavior was "unknown" to gen and the
///      full loop stopped at its first step). Looks up the behavior row
///      by id; the target defaults in the reader. If the id is unknown
///      or the row is malformed, exits non-zero BEFORE any file is
///      written (FR-002).
///   2. Computes the test path + subject path + runnable test name for the
///      behavior. Path convention (bug #827): the artifacts are namespaced
///      by feature-slug — `test/tdd/<feature-slug>/<snake-id>_test.dart` and
///      `lib/tdd/<feature-slug>/<snake-id>_subject.dart` — so two features
///      that plan the same behavior id never map to the same file (the flat
///      pre-#827 layout made feature N+1 unstartable while feature N's
///      artifacts existed; registries are per-feature, so the second
///      feature's gen was refused by the FR-008 guardrail for a file it did
///      not own). Legacy flat projects migrate via `zfa tdd migrate-paths`.
///   3. Delegates test file writing to [BehaviorTestWriter] and subject
///      file writing to [SubjectWriter].
///   4. Persists an [ArtifactRecord] via [ArtifactRegistry] (FR-007).
///   5. Prints a structured result with the six required fields (FR-005):
///      behavior_id, source_criterion, test_path, subject_path,
///      runnable_test_name, ownership.
///
/// Idempotent: a repeat `gen` for the same behavior is a no-op that returns
/// `Ownership.reused` for both artifacts (FR-006) — with one exception
/// (bug #683): when the stub on disk was written by an OLDER binary (its
/// content no longer matches what the current binary would render) and is
/// still an `UnimplementedError` stub, the pair is regenerated with a
/// `binary updated, stub regenerated` note so a rebuilt binary cannot
/// silently leave a stale stub behind. A progressed subject (no
/// `UnimplementedError` left) is never clobbered.
///
/// Ownership conflict (FR-008): if a file exists on disk but the registry
/// has no record for it, exits non-zero WITHOUT modifying the file (FR-008)
/// — the refusal names `--adopt` as the resolving command (bug #840). The
/// opposite drift direction (issue #1495) — the registry RECORDS a file
/// that is missing from disk — refuses with the `--repair` remedy: nothing
/// is on disk to clobber, so dropping the stale record and regenerating is
/// safe once explicitly requested (audit-logged, adopt discipline for
/// surviving halves).
///
/// `--dry-run`: plans the pair without writing anything (FR-009) — the
/// issue-#1528 entry preflight probes the TDD profile but never
/// initializes it, so a missing profile fails closed as `setup-error`
/// instead of scaffolding a baseline the invocation was told to plan
/// only.
///
/// Issue #1528 ordering: the behavior/test-list row is resolved BEFORE
/// the entry preflight, so a caller-level error (`unknown behavior id`,
/// a malformed test list) is reported without baseline side effects
/// (`tdd run` orders its preflight the same way, after feature
/// resolution).
///
/// Bounded flow (bug #744): every awaited stage of the flow — behavior
/// resolution, ownership preflight, the two writer writes, the registry
/// append, and the staleness re-render — runs under ONE wall-clock
/// deadline (`--timeout`, minutes with fractions allowed, default
/// 0.5 = 30s: the same acceptance budget the #744 records name, and the
/// same unit/format as every other TDD command's `--timeout` per #742).
/// The deadline is enforced INSIDE the flow — hardening over the merged
/// #748 wrapper-level budget: a fired deadline surfaces from the flow
/// body itself, so the transactional cleanup removes whatever THIS
/// attempt created before the misfire-stop classification prints (a
/// timed-out gen can no longer leave an orphan pair file with no
/// registry record, which preflight reports as an FR-008 ownership
/// conflict and which would poison the next run). Because Dart futures
/// cannot be cancelled, every stage re-checks the expired deadline
/// BEFORE it starts, so an abandoned continuation aborts at its next
/// stage boundary instead of silently completing writes or the registry
/// append after the command has already reported the timeout. The
/// misfire-stop follows the #742 house pattern: one classification line
/// naming behavior, step, and `outcome=timeout`, exit 1 — no exception
/// noise. The flow spawns NO subprocess of its own (test execution is
/// verify-red/make's contract, not gen's), so the deadline needs no
/// process-kill side effects. The flow also depends only on the
/// test-list row, the registry, and the pair on disk — never on
/// run-state or suite health — so a DEFERRED/unexpressible predecessor
/// (A1 red at its phase-2 make, bug #625/#657) cannot block a later gen
/// (A2): the #738-era deadlock inspection found no cross-behavior wait
/// in this flow, and the deadline caps whatever could stall.
///
/// Issue #2250: the flow body lives in [GenGenerator], the verdict
/// printers in [GenVerdictPrinter], the audit/staleness helpers in
/// [GenAuditor], behavior resolution in [GenBehaviorResolver], path
/// validation in [GenValidator], and the shared statics + deadline types
/// in [GenSupport]. This command owns argument parsing, the `--all` batch
/// orchestration, and the per-row delegation.
library;

import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../../../core/project/project_root.dart';

import '../services/feature_path_resolver.dart';
import '../services/tdd_timeout.dart';
import '../services/test_list_reader.dart';
import '../services/verdict_emitter.dart';
import '../services/widget_scaffold.dart';
import '../tdd_plugin.dart';
import 'gen_generator.dart';
import 'gen_support.dart';
import 'gen_verdict_printer.dart';

class GenCommand extends Command<void> {
  GenCommand(this.plugin) {
    argParser.addFlag(
      'json',
      help:
          'Emit a versioned verdict.v1 JSON envelope as the final stdout '
          'line (VISION §5, issue #964).',
      negatable: false,
    );
    argParser.addFlag(
      'dry-run',
      abbr: 'n',
      help: 'Plan the test+subject pair without writing anything (FR-009).',
      defaultsTo: false,
      negatable: false,
    );
    argParser.addOption(
      'kind',
      allowed: ['acceptance', 'unit', 'widget', 'contract'],
      help:
          'Override the subject kind taken from the test-list row (bug '
          '#830). `widget` emits a testWidgets pair: a view-builder subject '
          'stub plus a widget test that pumps the view inside an app shell '
          'and asserts the acceptance scenario. `contract` (issue #1007) '
          'emits the contract pair: a contract test scaffold that '
          'enumerates the contract\'s cases plus a contract seam subject. '
          'Unknown values are a usage error.',
    );
    argParser.addOption(
      'widget-shell',
      allowed: ['zuraffaapp', 'materialapp'],
      help:
          'Widget kind only (issue #912 defect 2): the app shell the '
          'generated widget test pumps the view in. Defaults to zuraffaapp '
          '(zuraffa apps are zuraffa_ui apps); `.zfa.json` `tdd.widgetShell` '
          'sets the project default, this flag wins over it.',
    );
    argParser.addFlag(
      'golden',
      help:
          'Widget kind only (bug #830): append a matchesGoldenFile baseline '
          'hook to the generated widget test. Baselines are committed per '
          'platform under test/tdd/goldens/ and refreshed with `flutter test '
          '--update-goldens`.',
      defaultsTo: false,
      negatable: false,
    );
    argParser.addFlag(
      'adopt',
      help:
          'Recovery mode (bug #840): when files exist on disk unowned by the '
          'registry (post-crash, post-merge), verify their content matches '
          'the generated artifact shape (provenance header + behavior id), '
          'then register ownership and audit-log the adoption instead of '
          'refusing. Files that do not match the shape are never adopted; '
          'missing halves are generated.',
      defaultsTo: false,
      negatable: false,
    );
    argParser.addFlag(
      'repair',
      help:
          'Recovery mode (issue #1495): when the registry RECORDS a file '
          'that is missing from disk (the opposite drift direction of '
          '--adopt), drop the stale record and regenerate. Surviving '
          'halves are kept only after the same generated-shape '
          'verification --adopt uses; the repair is audit-logged '
          '(action "repair"). Owned-and-missing has nothing to clobber, '
          'so regenerating is safe once explicitly requested.',
      defaultsTo: false,
      negatable: false,
    );
    argParser.addFlag(
      'all',
      negatable: false,
      help:
          'Batch generation (spec 069 T002): generate EVERY pending row '
          'of the feature\'s test list — or every feature\'s rows when '
          '--feature is omitted — in ONE invocation (one process, one '
          'registry pass per feature). Pairs with `zfa tdd verify-red '
          '--all` to collapse the per-behavior test spawns of the '
          'batched lineage. A refusing row stops ITS FEATURE\'s rows '
          'honestly at that row (already-written pairs stay registered; a '
          're-run is idempotent) and the batch keeps driving the other '
          'features — a refusal in an unrelated feature never starves the '
          'pending pairs of the feature under repair (issue #1975). In '
          'an unscoped batch the refusing row names the scoping lever '
          '(`--feature <feature>`), never a destructive reset of a '
          'feature the caller may not be repairing (issue #1975).',
    );
    argParser.addOption(
      'feature',
      help:
          'Feature name (e.g. 044-test-tdd-generation). When set, only '
          'specs/<feature>/tdd/test-list.md is scanned for the behavior id. '
          'When omitted, all feature dirs are scanned and the first match '
          'wins (with a preference for the cwd-matching feature).',
    );
    argParser.addOption(
      'project',
      aliases: const ['project-root'],
      help:
          'Project root containing specs/, test/, and lib/. When omitted, the '
          'current working directory is used. Tests pass the temp fixture '
          'root here instead of mutating Directory.current.',
    );
    argParser.addOption(
      'timeout',
      help:
          'Wall-clock budget for the whole gen flow, in MINUTES — fractions '
          'allowed (0.5 = 30 seconds, the default), the same unit and '
          'format as every other TDD command\'s --timeout (bug #742). On '
          'expiry the flow stops with outcome=timeout and a non-zero exit '
          'instead of hanging indefinitely (bug #744).',
      defaultsTo: '$defaultTimeoutMinutes',
    );
    argParser.addOption(
      'i18n-expansion',
      help:
          'Comma-separated expansion locales for the widget lane\'s '
          'optional i18n tier (issue #965), e.g. "de" or "de,fr". The '
          'generated widget test gains one expansion testWidgets per '
          'locale re-asserting keyed surfaces under that locale. Overrides '
          'the .zfa.json `tdd.i18nExpansion` default.',
    );
  }

  final TddPlugin plugin;

  /// Issue #969: the envelope carrier the wrapper reads on exit (the
  /// batch verdict folds into it — ONE final envelope, never two).
  final VerdictContext _verdict = VerdictContext();

  late GenVerdictPrinter _printer;
  late GenGenerator _generator;

  @override
  String get name => 'gen';

  @override
  String get description =>
      'Generate a failing test + compiling source stub for a behavior '
      '(spec 044-test-tdd-generation, FR-001..011).';

  @override
  String get invocation =>
      'zfa tdd gen <behavior-id> [--dry-run] [--kind widget] [--golden] '
      '[--adopt] [--repair]';

  /// The default wall-clock budget for the whole gen flow: 0.5 minutes =
  /// 30 seconds (bug #744 — the same acceptance budget the bug records
  /// name: "A2 completes within 30s"). Minutes, so `--timeout` shares
  /// the #742 unit across the TDD subsystem.
  static const double defaultTimeoutMinutes = 0.5;

  /// The default budget as a [Duration].
  static final Duration defaultBudget = Duration(
    microseconds: (defaultTimeoutMinutes * Duration.microsecondsPerMinute)
        .round(),
  );

  /// Bug #1272 — the test-list resolution contract, forwarded to
  /// [GenSupport.testListScopeRejection]. Issue #2250 moved the body to
  /// [GenSupport]; this static keeps the public `GenCommand` entrypoint
  /// stable for the callers and tests that pin it.
  static String? testListScopeRejection(
    String projectRoot,
    String featureRef,
  ) => GenSupport.testListScopeRejection(projectRoot, featureRef);

  @override
  Future<void> run() => runWithVerdictEnvelope(this, _verdict, _run);

  Future<void> _run() async {
    final rest = argResults?.rest ?? const <String>[];
    final jsonMode = argResults?['json'] as bool? ?? false;
    final all = argResults!['all'] as bool;
    if (all) {
      if (rest.isNotEmpty) {
        usageException(
          'zfa tdd gen --all takes no behavior id — it drives every row '
          'of the test list (drop "${rest.first}" or drop --all).',
        );
      }
    } else if (rest.isEmpty) {
      usageException('Behavior id is required: zfa tdd gen <behavior-id>');
    }
    final behaviorId = rest.isEmpty ? null : rest.first;
    final dryRun = argResults!['dry-run'] as bool;
    final adopt = argResults!['adopt'] as bool;
    final repair = argResults!['repair'] as bool;
    // Bug #830: explicit subject-kind override and the widget-only golden
    // baseline hook. The override is validated by args' `allowed` list;
    // the golden flag is validated against the EFFECTIVE kind below
    // (widget-only — a golden hook in a plain-function test is nonsense).
    final kindOverrideName = argResults!['kind'] as String?;
    final golden = argResults!['golden'] as bool;
    final BehaviorKind? kindOverride;
    if (kindOverrideName == null) {
      kindOverride = null;
    } else {
      kindOverride = BehaviorKind.values.firstWhere(
        (k) => k.name == kindOverrideName,
      );
    }
    final featureFlag = argResults!['feature'] as String?;
    // Prefer an explicit --project root so the command never depends on the
    // process-global Directory.current. Falls back to CWD for real CLI use.
    final projectFlag = argResults!['project'] as String?;
    final cwd = projectFlag != null && projectFlag.isNotEmpty
        ? p.absolute(projectFlag)
        : ProjectRoot.find(anchorDir: 'specs');
    // Bug #1272: the feature's test list is read STRICTLY from
    // `<project>/specs/<feature>/tdd/test-list.md` under the resolved
    // project root. The --feature reference is validated BEFORE any
    // test-list resolution: a path-shaped reference used to resolve
    // OUTSIDE the project root (its .. segments normalize above it) and
    // the parser read whichever foreign test-list.md the escape hit
    // first — monorepo siblings (`example/specs/`, `.worktrees/`,
    // `corpus/`) carry differently-shaped lists whose parse errors then
    // surfaced as gen's own "malformed test list" error (the reported
    // repro). A usage-level rejection matches gen's other pre-flow
    // usage errors; the artifact-path validation further down is
    // unchanged (it runs after a row was found and never saw the
    // escape).
    if (featureFlag != null && featureFlag.isNotEmpty) {
      final scopeRejection = GenSupport.testListScopeRejection(
        cwd,
        featureFlag,
      );
      if (scopeRejection != null) {
        usageException('zfa tdd gen: $scopeRejection');
      }
    }
    // Issue #912 defect 2: the widget template's app shell — the explicit
    // flag wins over the `.zfa.json` `tdd.widgetShell` project default;
    // the default is ZuraffaApp (zuraffa apps are zuraffa_ui apps).
    final widgetShell = GenSupport.resolveWidgetShell(argResults, cwd);
    // Issue #965: the optional i18n expansion tier — the explicit flag
    // wins over the `.zfa.json` `tdd.i18nExpansion` project default.
    final i18nExpansion = GenSupport.resolveI18nExpansion(argResults, cwd);
    // Bug #742 unit contract: one shared parser for every TDD --timeout
    // (minutes, fractions allowed). A bad value is a usage error, exactly
    // like the other flags.
    final Duration budget;
    try {
      budget =
          parseTddTimeoutMinutes(argResults!['timeout'] as String?) ??
          defaultBudget;
    } on TddTimeoutFormatException catch (e) {
      usageException('zfa tdd gen: ${e.message}');
    }

    _printer = GenVerdictPrinter(
      jsonMode: jsonMode,
      batchMode: all,
      verdictContext: _verdict,
    );
    _generator = GenGenerator(printer: _printer, verdict: _verdict);

    // Bug #744: the WHOLE flow runs under one wall-clock deadline. Unlike
    // a wrapper-level Future.timeout, the deadline is enforced INSIDE the
    // flow: a fired deadline surfaces from the flow body itself — after
    // the transactional cleanup removed whatever this attempt created —
    // and an abandoned continuation (Dart futures cannot be cancelled)
    // aborts at its next stage boundary instead of silently completing
    // writes or the registry append after the timeout was reported.
    // (The `--all` batch builds one such deadline PER ROW from the same
    // budget — see _generateAll; the single-flow contract is unchanged.)
    final deadline = FlowDeadline(budget);
    try {
      if (all) {
        await _generateAll(
          dryRun: dryRun,
          adopt: adopt,
          repair: repair,
          kindOverride: kindOverride,
          golden: golden,
          featureFlag: featureFlag,
          cwd: cwd,
          widgetShell: widgetShell,
          i18nExpansion: i18nExpansion,
          budget: budget,
        );
        return;
      }
      await _generator.generate(
        behaviorId!,
        dryRun: dryRun,
        adopt: adopt,
        repair: repair,
        kindOverride: kindOverride,
        golden: golden,
        featureFlag: featureFlag,
        cwd: cwd,
        widgetShell: widgetShell,
        i18nExpansion: i18nExpansion,
        deadline: deadline,
      );
    } on GenFlowTimeout catch (e) {
      // Misfire-stop, #742 house pattern (make_command): the
      // classification is printed ONCE through the capturable stdout
      // channel and the command exits 1 — no stderr duplication and no
      // "Bad state:" exception noise from the runner's generic handler.
      print(
        'zfa tdd gen: timeout after ${formatTddTimeout(budget)} — '
        'behavior=${behaviorId ?? '(batch)'} step=${e.stage} '
        'outcome=timeout',
      );
      print(
        '   a gen stage exceeded its wall-clock deadline and was stopped '
        'before it could hang (bug #742/#744 safety net). Re-run with '
        '--timeout <minutes> to raise the budget.',
      );
      exitCode = 1;
      return;
    }
  }

  /// Spec 069 T002: the batched generation flow — enumerate every row of
  /// the target feature (or all features, alphabetical, when --feature
  /// is omitted) and drive each through the SAME deadline-bounded
  /// per-behavior flow, one deadline PER ROW built from the same
  /// per-flow budget (a shared batch-wide deadline would cap the whole
  /// batch at one flow's budget; the single-flow contract is unchanged).
  /// One process; a refusing row stops the batch honestly AT that row
  /// (its predecessors stay written + registered — a re-run is
  /// idempotent). The batch verdict JSON is the FINAL stdout line.
  Future<void> _generateAll({
    required bool dryRun,
    required bool adopt,
    required bool repair,
    required BehaviorKind? kindOverride,
    required bool golden,
    required String? featureFlag,
    required String cwd,
    required WidgetAppShell widgetShell,
    required List<String> i18nExpansion,
    required Duration budget,
  }) async {
    // Resolve the target rows: (featureDir, featureName, behaviorId) in
    // list order (feature order alphabetical when unscoped).
    final specsDir = Directory('$cwd/specs');
    final targets = <(String, String, String)>[];

    // Issue #1471: the --feature reference may name a bug directory
    // (`.specify/bugs/<slug>`) — resolve it through the shared resolver so
    // the scan below and the per-row `generate` re-resolution (which
    // receives the tuple's reference) agree on the same directory.
    final scopedFeature = featureFlag != null && featureFlag.isNotEmpty
        ? TddFeaturePaths.resolveWithPin(
            projectRoot: cwd,
            featureRef: featureFlag,
          )
        : null;
    // Issue #1471: the batch verdict/messages label the canonical NAME — a
    // bug reference labels as its slug, never the raw `.specify/bugs/...`.
    final scopedFeatureName = scopedFeature?.name ?? featureFlag;
    // Issue #1975: an UNSCOPED batch scans every feature, so a refusal
    // inside it may belong to a feature the caller is not repairing. The
    // refusing row then names the scoping lever (`--feature <feature>`)
    // instead of a destructive `zfa tdd reset` of that feature. A scoped
    // batch keeps the reset remedy — there the refusing feature IS the
    // feature under repair.
    final unscopedBatch = featureFlag == null || featureFlag.isEmpty;

    var readable = true;
    if (scopedFeature != null) {
      readable = await _tryReadTestList(
        scopedFeature.dir,
        scopedFeature.ref,
        targets,
      );
    } else {
      final dirs = <Directory>[];
      if (await specsDir.exists()) {
        await for (final entity in specsDir.list()) {
          if (entity is Directory) dirs.add(entity);
        }
      }
      dirs.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
      for (final dir in dirs) {
        final featureName = p.basename(dir.path);
        final testList = File('${dir.path}/tdd/test-list.md');
        if (!await testList.exists()) continue;
        if (!await _tryReadTestList(dir.path, featureName, targets)) {
          readable = false;
          break;
        }
      }
    }
    if (!readable) {
      _printer.printBatchVerdict(
        feature: scopedFeatureName,
        behaviors: targets.length,
        verdict: 'stopped',
        stoppedAt: null,
        counts: const {},
      );
      exitCode = 1;
      return;
    }

    if (targets.isEmpty) {
      print(
        'zfa tdd gen --all: no behaviors found'
        '${featureFlag != null && featureFlag.isNotEmpty ? " for feature $scopedFeatureName" : " in any test list"}'
        ' — nothing to generate.',
      );
      _printer.printBatchVerdict(
        feature: scopedFeatureName,
        behaviors: 0,
        verdict: 'empty',
        stoppedAt: null,
        counts: const {},
      );
      return;
    }

    final featureCount = targets.map((t) => t.$2).toSet().length;
    print(
      'zfa tdd gen --all: ${targets.length} behavior(s) '
      '${featureFlag != null && featureFlag.isNotEmpty ? "for feature $scopedFeatureName" : "across $featureCount feature(s)"} '
      '(spec 069 T002 batch)',
    );

    final counts = <String, int>{};
    String? stoppedAt;
    var driven = 0;
    // Issue #1975: a refusal is scoped to the FEATURE that owns the
    // refused row. The batch skips that feature's remaining rows and
    // keeps driving the other features — an unscoped `--all` batch
    // scans EVERY feature, so one refusal in an unrelated, already-shipped
    // feature must not starve the pending pairs of the feature the
    // caller is repairing (the issue's `created=0`).
    final refusedFeatures = <String>{};
    final refusedRows = <String>[];
    // Issue #1975: the rows the skip leaves undriven are a category of
    // their own — the envelope must account for EVERY target of the
    // batch (driven + refused + skipped), never silently drop one.
    final skippedRows = <String>[];
    for (final (_, featureRef, id) in targets) {
      if (refusedFeatures.contains(featureRef)) {
        // The refusing feature's remaining rows are skipped: this keeps
        // the SCOPED batch's semantics (a refusal stops its feature at
        // that row — the caller asked for that feature) and keeps a
        // refused feature from being half-generated. It is a SCOPE
        // choice, not a safety rule: the #1388 refusal is per-ROW (that
        // row's owned pair drifted), so another row of the same feature
        // may well generate cleanly (issue #1975).
        skippedRows.add('$featureRef:$id');
        continue;
      }
      final before = exitCode;
      String? verdictToken;
      // The deadline is PER ROW: the budget is one gen flow's budget, so
      // every row gets its own fresh deadline from the same value
      // instead of the rows sharing (and exhausting) one deadline.
      final rowDeadline = FlowDeadline(budget);
      // The per-behavior flow re-resolves the row by id inside the
      // feature's test list (featureDir resolved by generate).
      try {
        verdictToken = await _generator.generate(
          id,
          dryRun: dryRun,
          adopt: adopt,
          repair: repair,
          kindOverride: kindOverride,
          golden: golden,
          featureFlag: featureRef,
          unscopedBatch: unscopedBatch,
          cwd: cwd,
          widgetShell: widgetShell,
          i18nExpansion: i18nExpansion,
          deadline: rowDeadline,
        );
      } on StateError {
        // A hard failure (a malformed test list, an ownership conflict)
        // already printed its own verdict — stop the WHOLE batch here.
        stoppedAt = id;
        break;
      } on TestListReadException catch (e) {
        stderr.writeln('zfa tdd gen: ${e.message}');
        stoppedAt = id;
        break;
      } on UsageException catch (e) {
        // A usage error in one row (e.g. --golden on a non-widget row)
        // must not escape the batch to CliRunner (exit 64) — the row is
        // the honest stop point and the batch verdict JSON still prints.
        stderr.writeln('zfa tdd gen: ${e.message}');
        stoppedAt = id;
        break;
      } on GenFlowTimeout {
        print(
          'zfa tdd gen: timeout after ${formatTddTimeout(budget)} — '
          'batch stopped at behavior=$id',
        );
        stoppedAt = id;
        break;
      }
      if (verdictToken == 'refused') {
        // Issue #1975: the refusal belongs to ONE feature. Its remaining
        // rows are skipped; the batch continues with the other features
        // so the pending pairs of the feature under repair are still
        // generated. The refusal stays a non-zero exit (the run was not
        // clean) and the batch verdict stays honest about it.
        refusedFeatures.add(featureRef);
        refusedRows.add('$featureRef:$id');
        counts['refused'] = (counts['refused'] ?? 0) + 1;
        if (!unscopedBatch) {
          // A SCOPED batch has nowhere else to go — the refusal ends it
          // (that is the scoped semantics this PR keeps). An UNSCOPED
          // batch keeps driving the other features, so the refusal is
          // NOT a stop point: `stopped_at` must name a row the batch
          // really halted at, never one it drove past (issue #1975).
          stoppedAt = id;
        }
        print(
          'zfa tdd gen --all: feature $featureRef refused at $id — its '
          'remaining rows are skipped'
          '${unscopedBatch ? '; the batch continues with the other features' : ''}'
          ' (issue #1975).',
        );
        continue;
      }
      if (verdictToken == 'foreign-owned' || verdictToken == null) {
        // A cross-feature ownership conflict (it names another feature's
        // artifacts) and a bail-out without a verdict (the setup-error
        // path) are hard stops — they are not one feature's refusal.
        stoppedAt = id;
        break;
      }
      if (exitCode != before) {
        // A failing path that returned (not threw): stop at this row.
        stoppedAt = id;
        break;
      }
      driven++;
      counts[verdictToken] = (counts[verdictToken] ?? 0) + 1;
      if (rowDeadline.expired) {
        stoppedAt = id;
        print(
          'zfa tdd gen: timeout after ${formatTddTimeout(budget)} — '
          'batch stopped at behavior=$id',
        );
        break;
      }
    }

    // Issue #1975: `stopped` means the batch HALTED — a hard failure, a
    // timeout, or (in a scoped batch) the refusal that ends the batch.
    // An unscoped batch that refused one row but drove every remaining
    // row did NOT halt: it reports `refused`, and the refusal stays a
    // non-zero exit (the run was not clean).
    final batchVerdict = stoppedAt != null
        ? 'stopped'
        : (counts['refused'] ?? 0) > 0
        ? 'refused'
        : (counts['created'] ?? 0) > 0
        ? 'created'
        : (counts['adopted'] ?? 0) > 0
        ? 'adopted'
        : (counts['repaired'] ?? 0) > 0
        ? 'repaired'
        : (counts['regenerated'] ?? 0) > 0
        ? 'regenerated'
        : (counts['reused'] ?? 0) > 0
        ? 'reused'
        : (counts['planned'] ?? 0) > 0
        ? 'planned'
        : 'empty';
    _printer.printBatchVerdict(
      feature: scopedFeatureName,
      behaviors: driven,
      verdict: batchVerdict,
      stoppedAt: stoppedAt,
      counts: counts,
      refusedRows: refusedRows,
      skippedRows: skippedRows,
    );
    if (stoppedAt != null || exitCode != 0) {
      exitCode = 1;
    }
  }

  /// Collect every test-list row of [featureDir] into [targets]
  /// ((featureDir, featureRef, id) tuples). [featureRef] is the canonical
  /// reference the per-row `generate` re-resolves (issue #1471).
  /// Returns false — the honest stop signal — when the list is
  /// unreadable/malformed.
  Future<bool> _tryReadTestList(
    String featureDir,
    String featureRef,
    List<(String, String, String)> targets,
  ) async {
    final reader = TestListReader(featureDir);
    try {
      for (final row in await reader.read()) {
        targets.add((featureDir, featureRef, row.id));
      }
      return true;
    } on TestListReadException catch (e) {
      // FR-011: a malformed list stops honestly naming the line —
      // never silently skipped.
      stderr.writeln('zfa tdd gen: ${e.message}');
      return false;
    }
  }
}
