/// The `--all` batched generation flow for `zfa tdd gen` (issue #2250
/// decomposition): enumerate every row of the target feature (or all
/// features, alphabetical, when `--feature` is omitted) and drive each
/// through the SAME deadline-bounded per-behavior flow, one deadline PER
/// ROW built from the same per-flow budget.
///
/// Pure mechanical extraction from `gen_command.dart` — no behavior change.
library;

import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../models/behavior.dart';
import '../services/feature_path_resolver.dart';
import '../services/test_list_reader.dart';
import '../services/tdd_timeout.dart';
import '../services/widget_scaffold.dart';

import 'gen_support.dart';
import 'gen_verdict_printer.dart';

class GenBatch {
  GenBatch({required this.generate, required this.verdictPrinter});

  /// The per-behavior flow (`GenCommand._generate`) — one call per row.
  final Future<String?> Function(
    String behaviorId, {
    required bool dryRun,
    required bool adopt,
    required bool repair,
    required BehaviorKind? kindOverride,
    required bool golden,
    required String? featureFlag,
    bool unscopedBatch,
    required String cwd,
    required WidgetAppShell widgetShell,
    required List<String> i18nExpansion,
    required FlowDeadline deadline,
  })
  generate;

  /// The verdict printer the batch's final line goes through.
  final GenVerdictPrinter verdictPrinter;

  /// The process exit code the batch reports. A failing per-row path in
  /// the callback (`_generate`) signals through `dart:io`'s global
  /// `exitCode` and returns a token (the spec 048 house pattern) — so the
  /// batch reads and writes that SAME global, giving the callback, the
  /// per-row comparison below, and the final status one shared exit-status
  /// source. A private field the callback never updated counted a returned
  /// failure such as `flat-orphan` as a success and drove later rows.
  int get currentExitCode => exitCode;

  /// Set the process exit code — the batch's stand-in for `exitCode = …`.
  void setExitCode(int value) => exitCode = value;

  /// Spec 069 T002: the batched generation flow — enumerate every row of
  /// the target feature (or all features, alphabetical, when --feature
  /// is omitted) and drive each through the SAME deadline-bounded
  /// per-behavior flow, one deadline PER ROW built from the same
  /// per-flow budget (a shared batch-wide deadline would cap the whole
  /// batch at one flow's budget; the single-flow contract is unchanged).
  /// One process; a refusing row stops the batch honestly AT that row
  /// (its predecessors stay written + registered — a re-run is
  /// idempotent). The batch verdict JSON is the FINAL stdout line.
  Future<void> generateAll({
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
    // the scan below and the per-row `_generate` re-resolution (which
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
      readable = await tryReadTestList(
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
        if (!await tryReadTestList(dir.path, featureName, targets)) {
          readable = false;
          break;
        }
      }
    }
    if (!readable) {
      verdictPrinter.printBatchVerdict(
        feature: scopedFeatureName,
        behaviors: targets.length,
        verdict: 'stopped',
        stoppedAt: null,
        counts: const {},
      );
      setExitCode(1);
      return;
    }

    if (targets.isEmpty) {
      print(
        'zfa tdd gen --all: no behaviors found'
        '${featureFlag != null && featureFlag.isNotEmpty ? " for feature $scopedFeatureName" : " in any test list"}'
        ' — nothing to generate.',
      );
      verdictPrinter.printBatchVerdict(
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
      final before = currentExitCode;
      String? verdictToken;
      // The deadline is PER ROW: the budget is one gen flow's budget, so
      // every row gets its own fresh deadline from the same value
      // instead of the rows sharing (and exhausting) one deadline.
      final rowDeadline = FlowDeadline(budget);
      // The per-behavior flow re-resolves the row by id inside the
      // feature's test list (featureDir resolved by _generate).
      try {
        verdictToken = await generate(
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
      if (verdictToken == 'flat-orphan' || currentExitCode != before) {
        // A failing path that returned (not threw): stop at this row. A
        // `flat-orphan` verdict is itself a failure, but after an earlier
        // refusal already set the global exitCode to 1 the `!= before`
        // check cannot detect it (the value is unchanged) — name the token
        // explicitly so the batch stops here instead of counting the row as
        // driven and generating later rows (issue #2274).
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
    verdictPrinter.printBatchVerdict(
      feature: scopedFeatureName,
      behaviors: driven,
      verdict: batchVerdict,
      stoppedAt: stoppedAt,
      counts: counts,
      refusedRows: refusedRows,
      skippedRows: skippedRows,
    );
    if (stoppedAt != null || currentExitCode != 0) {
      setExitCode(1);
    }
  }

  /// Collect every test-list row of [featureDir] into [targets]
  /// ((featureDir, featureRef, id) tuples). [featureRef] is the canonical
  /// reference the per-row `_generate` re-resolves (issue #1471).
  /// Returns false — the honest stop signal — when the list is
  /// unreadable/malformed.
  Future<bool> tryReadTestList(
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
