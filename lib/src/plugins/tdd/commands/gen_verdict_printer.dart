/// The machine-readable verdict printers for the `zfa tdd gen` flow
/// (issue #2250 decomposition): the per-behavior verdict and the batch
/// verdict. Both fold into the wrapper's [VerdictContext] envelope under
/// `--json` and otherwise print the human summary plus the raw JSON
/// verdict as the final stdout line (bug #840's recovery-tooling contract).
///
/// Pure mechanical extraction from `gen_command.dart` — no behavior change.
library;

import 'dart:convert';

import 'package:path/path.dart' as p;

import '../models/verdict_envelope.dart';
import '../services/verdict_emitter.dart';

class GenVerdictPrinter {
  GenVerdictPrinter({
    required this.jsonMode,
    required this.batchMode,
    required this.verdictContext,
  });

  final bool jsonMode;
  final bool batchMode;
  final VerdictContext verdictContext;

  /// The batch's machine-readable JSON verdict — the FINAL stdout line
  /// (the per-behavior verdicts print above it).
  ///
  /// Issue #1979: without [--json] the batch prints the human-readable
  /// `key=value` summary AND THEN the raw JSON verdict — the recovery
  /// commands' contract (bug #840), the shape `zfa tdd doctor` emits.
  void printBatchVerdict({
    required String? feature,
    required int behaviors,
    required String verdict,
    required String? stoppedAt,
    required Map<String, int> counts,
    List<String> refusedRows = const [],
    List<String> skippedRows = const [],
  }) {
    if (!jsonMode) {
      print(
        'gen: feature=${feature ?? '-'} behaviors=$behaviors '
        'verdict=$verdict created=${counts['created'] ?? 0} '
        'reused=${counts['reused'] ?? 0} adopted=${counts['adopted'] ?? 0} '
        'repaired=${counts['repaired'] ?? 0} '
        'regenerated=${counts['regenerated'] ?? 0} '
        'planned=${counts['planned'] ?? 0} '
        'refused=${counts['refused'] ?? 0} '
        'skipped=${skippedRows.length}'
        '${stoppedAt != null ? ' stopped_at=$stoppedAt' : ''}',
      );
      // Issue #1979: the raw JSON verdict — the LAST stdout line (bug
      // #840's recovery-tooling contract).
      print(
        jsonEncode({
          'command': 'gen',
          'feature': ?feature,
          'verdict': verdict,
          'behaviors': behaviors,
          'created': counts['created'] ?? 0,
          'reused': counts['reused'] ?? 0,
          'adopted': counts['adopted'] ?? 0,
          'repaired': counts['repaired'] ?? 0,
          'regenerated': counts['regenerated'] ?? 0,
          'planned': counts['planned'] ?? 0,
          'stopped_at': ?stoppedAt,
        }),
      );
      return;
    }
    // Issue #969: the batch verdict folds into the wrapper's context —
    // the final envelope is emitted once, after the body returns.
    // Issue #1975: `refused` is a FAILURE of the run (the exit code is
    // non-zero) — it must never read as a `pass`.
    verdictContext
      ..feature = feature
      ..outcome = switch (verdict) {
        'stopped' => VerdictOutcome.stopped,
        'refused' => VerdictOutcome.fail,
        _ => VerdictOutcome.pass,
      };
    verdictContext.details
      ..['verdict'] = verdict
      ..['batch'] = true
      ..['behaviors'] = behaviors
      ..['created'] = counts['created'] ?? 0
      ..['reused'] = counts['reused'] ?? 0
      ..['adopted'] = counts['adopted'] ?? 0
      ..['repaired'] = counts['repaired'] ?? 0
      ..['regenerated'] = counts['regenerated'] ?? 0
      ..['planned'] = counts['planned'] ?? 0
      // Issue #1975: the refused rows are named — a refusal stops its
      // FEATURE's rows, not the whole batch, so the envelope must say
      // WHICH rows refused.
      ..['refused'] = counts['refused'] ?? 0
      // Issue #1975: the rows the skip left undriven are counted and
      // named too — the envelope accounts for EVERY target of the batch.
      ..['skipped'] = skippedRows.length;
    if (refusedRows.isNotEmpty) {
      verdictContext.details['refused_rows'] = refusedRows.join(',');
    }
    if (skippedRows.isNotEmpty) {
      verdictContext.details['skipped_rows'] = skippedRows.join(',');
    }
    if (stoppedAt != null) verdictContext.details['stopped_at'] = stoppedAt;
  }

  /// Emit the machine-readable JSON verdict (bug #840): the LAST stdout
  /// line, parseable by the recovery tooling, with the adopted/created
  /// split and the audit-log location for adopt runs.
  ///
  /// Issue #1979: without [--json] the command prints the human-readable
  /// `key=value` summary AND THEN the raw JSON verdict — the recovery
  /// commands' contract (bug #840's verification record: "every command's
  /// final stdout line is a parseable JSON object"). `zfa tdd doctor`
  /// already kept that shape; gen and reset had drifted to the text-only
  /// summary, so the recovery tooling could not parse their verdict.
  ///
  /// Issue #969: under --json in SINGLE mode the verdict folds into the
  /// wrapper's envelope context (ONE final machine line); in --all batch
  /// mode each behavior keeps its own envelope line as mid-stream
  /// progress above the final batch envelope.
  void printVerdict({
    required String behaviorId,
    required String verdict,
    String? reason,
    List<String> adopted = const [],
    List<String> created = const [],
    String? featureName,
    // Issue #1471: the feature's display reference (the real directory,
    // `specs/<name>` or `.specify/bugs/<slug>`) for the audit-log path —
    // [featureName] stays the namespacing label.
    String? featureDisplay,
    // Bug #830: the effective subject kind and whether a golden baseline
    // hook was requested — additive fields, the recovery tooling parses
    // only the keys it knows.
    String? kind,
    bool golden = false,
    // Issue #1495: a repair run — the audit_log detail is emitted for the
    // repair (not only for adoptions).
    bool repaired = false,
    String? goldenTestPath,
    String? goldenFixturesDir,
  }) {
    if (!jsonMode) {
      print(
        'gen: behavior=$behaviorId verdict=$verdict'
        '${kind != null ? ' kind=$kind' : ''}'
        '${reason != null ? ' reason="$reason"' : ''}'
        '${adopted.isNotEmpty ? ' adopted=${adopted.length}' : ''}'
        '${created.isNotEmpty ? ' created=${created.length}' : ''}',
      );
      // Issue #1979: the raw JSON verdict — the LAST stdout line (bug
      // #840's recovery-tooling contract, the shape `zfa tdd doctor`
      // still emits). The text summary above stays for the human reader.
      print(
        jsonEncode({
          'command': 'gen',
          'feature': ?featureName,
          'behavior': behaviorId,
          'verdict': verdict,
          'reason': ?reason,
          'kind': ?kind,
          if (golden) 'golden': true,
          if (adopted.isNotEmpty) 'adopted': adopted,
          if (created.isNotEmpty) 'created': created,
          if ((adopted.isNotEmpty || repaired) && featureDisplay != null)
            'audit_log': p.join(featureDisplay, 'tdd', 'audit.log'),
          'golden_test': ?goldenTestPath,
          'golden_fixtures': ?goldenFixturesDir,
        }),
      );
      return;
    }
    if (!batchMode) {
      verdictContext
        ..feature = featureName ?? verdictContext.feature
        ..details['behavior'] = behaviorId
        ..details['verdict'] = verdict;
      if (reason != null) verdictContext.details['reason'] = reason;
      if (kind != null) verdictContext.details['kind'] = kind;
      if (golden) verdictContext.details['golden'] = true;
      if (adopted.isNotEmpty) verdictContext.details['adopted'] = adopted;
      if (created.isNotEmpty) verdictContext.details['created'] = created;
      if ((adopted.isNotEmpty || repaired) && featureDisplay != null) {
        verdictContext.details['audit_log'] = p.join(
          featureDisplay,
          'tdd',
          'audit.log',
        );
      }
      if (goldenTestPath != null) {
        verdictContext.details['golden_test'] = goldenTestPath;
      }
      if (goldenFixturesDir != null) {
        verdictContext.details['golden_fixtures'] = goldenFixturesDir;
      }
      if (verdict == 'refused' || verdict == 'foreign-owned') {
        verdictContext.outcome = VerdictOutcome.fail;
      }
      return;
    }
    VerdictEnvelope.emit(
      command: 'gen',
      outcome: (verdict == 'refused' || verdict == 'foreign-owned')
          ? VerdictOutcome.fail
          : VerdictOutcome.pass,
      details: <String, Object?>{
        'behavior': behaviorId,
        'verdict': verdict,
        'reason': ?reason,
        'kind': ?kind,
        if (golden) 'golden': true,
        if (adopted.isNotEmpty) 'adopted': adopted,
        if (created.isNotEmpty) 'created': created,
        if ((adopted.isNotEmpty || repaired) && featureDisplay != null)
          'audit_log': p.join(featureDisplay, 'tdd', 'audit.log'),
        'golden_test': ?goldenTestPath,
        'golden_fixtures': ?goldenFixturesDir,
      },
    );
  }
}
