// Test-list / cycle-log evidence readers for the run driver (issue #2250
// decomposition of run_driver_core.dart — the checks are unchanged).
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/behavior.dart';
import '../models/cycle_entry.dart';
import '../models/run_state.dart';
import '../models/artifact_record.dart';
import '../services/artifact_registry.dart';
import '../services/cycle_evidence.dart';
import 'run_driver_step_builder.dart';

class RunDriverEvidenceChecker {
  const RunDriverEvidenceChecker();

  bool hasRedBehavior(List<BehaviorRow> rows, RunState state) {
    for (final row in rows) {
      if ((state.behaviorStates[row.id] ?? BehaviorState.pending) ==
          BehaviorState.red) {
        return true;
      }
    }
    return false;
  }

  /// Issue #1324: the behavior ids whose LAST green evidence entry is
  /// backed by its certified test file on disk — the "current artifact
  /// generation" backing check. The green entry's `- test:` line names
  /// the registered test path it certified (absolute or project-relative,
  /// with the `::behaviorId` suffix convention); a present file means the
  /// certified pair is still the on-disk pair, so resume must not gen
  /// over it. Entries without a `- test:` line are conservatively backed
  /// (legacy tolerance — the same fail-open rule
  /// [CycleEvidence.orphanedGreenEvidence] applies), so a behavior is
  /// only re-driven from gen when its certified test file is provably
  /// gone (the #1264 orphaned class, whose recovery re-enters at gen).
  ///
  /// Issue #1736: the recorded `- test:` line is HISTORY — the cycle-log
  /// is append-only, so a pair moved by `zfa tdd migrate-paths` leaves the
  /// entry naming the path it was certified at. [registry] (the source of
  /// truth for where an artifact IS) is consulted before a behavior is
  /// declared un-backed, so a sanctioned move never re-drives gen over a
  /// valid certification.
  Future<Set<String>> certifiedGreenBacked(
    CycleEvidence evidence,
    String projectRoot,
    ArtifactRegistry registry,
  ) async {
    final lastGreen = <String, ParsedCycleEntry>{};
    for (final entry in await evidence.entries()) {
      if (entry.kind != 'green') continue;
      lastGreen[entry.behaviorId] = entry;
    }
    final backed = <String>{};
    // Issue #1736: the registry answers for a recorded path that no longer
    // resolves — read once, and only when a line actually misses.
    Map<String, ArtifactRecord>? byBehavior;
    for (final MapEntry(key: behaviorId, value: entry) in lastGreen.entries) {
      final test = entry.test;
      if (test == null || test.isEmpty) {
        backed.add(behaviorId);
        continue;
      }
      final cleanTest = test.contains('::') ? test.split('::').first : test;
      final resolved = p.isAbsolute(cleanTest)
          ? p.normalize(cleanTest)
          : p.normalize(p.join(projectRoot, cleanTest));
      if (File(resolved).existsSync()) {
        backed.add(behaviorId);
        continue;
      }
      // An unreadable store leaves [byBehavior] empty, so the recorded
      // path alone decides and the behavior stays un-backed — the
      // pre-#1736 behavior. The doctor-side twin
      // (`CycleEvidence._recordsByBehavior`) applies the same tolerance
      // (review #1737, CodeRabbit), so a corrupt `artifacts.json` never
      // aborts the run from this fallback.
      byBehavior ??= {
        for (final record in await registry.loadAllTolerant())
          record.behaviorId: record,
      };
      final current = byBehavior[behaviorId]?.testPath;
      if (current != null &&
          current.isNotEmpty &&
          File(
            p.isAbsolute(current)
                ? p.normalize(current)
                : p.normalize(p.join(projectRoot, current)),
          ).existsSync()) {
        backed.add(behaviorId);
      }
    }
    return backed;
  }

  /// Issue #1592: the behavior ids whose LAST green evidence entry
  /// certifies the born-green hand transition — the entry's `- evidence:`
  /// field carries the shared journal marker the `make --born-green`
  /// transition writes (`bornGreenEvidenceMarker`, issue #1411), anchored
  /// to the note's start (the review #1566 probe) — AND whose
  /// certification binds the current subject. The append-order last-green
  /// rule lives in [CycleEvidence.bornGreenCertifiedEntries] (review
  /// #1608: one home); this pass adds the binding the #1592 refactor
  /// re-entry requires, so the run driver keys the window on the
  /// certification the #1542 refactor evidence check accepts, restricted
  /// to the entries whose subject is still the one the transition
  /// certified.
  Future<Set<String>> bornGreenCertifiedBehaviors(
    CycleEvidence evidence, {
    required ArtifactRegistry registry,
    required String projectRoot,
  }) async {
    final certified = <String>{};
    for (final MapEntry(key: behaviorId, value: entry)
        in (await evidence.bornGreenCertifiedEntries()).entries) {
      if (await bornGreenSubjectBinds(
        entry,
        behaviorId: behaviorId,
        registry: registry,
        projectRoot: projectRoot,
      )) {
        certified.add(behaviorId);
      }
    }
    return certified;
  }

  /// Review #1608 (CodeRabbit): whether the born-green certification
  /// still binds the CURRENT subject — the refactor re-entry is a
  /// short-cut over the honest verify-red -> make re-drive, so the
  /// certification must pin the subject shape it exercised (the same
  /// "the subject the certification ran against is byte-identical" rule
  /// the make dedup requires, issue #1587, and the make drift check
  /// applies, issue #1036). The recorded `- subject-hash:` (a 64-hex
  /// sha256 — [ParsedCycleEntry.subjectHash] only parses that shape) must
  /// equal the registered subject file's current sha256; a hashless or
  /// mismatched entry refuses the short-cut and the behavior keeps the
  /// pre-#1592 window (verify-red re-grades, the flagless make refuses
  /// `not-certified-red`, and the #1411 arm re-prescribes the
  /// `--born-green` command, whose re-run re-certifies honestly).
  Future<bool> bornGreenSubjectBinds(
    ParsedCycleEntry entry, {
    required String behaviorId,
    required ArtifactRegistry registry,
    required String projectRoot,
  }) async {
    final certified = entry.subjectHash;
    if (certified == null) return false;
    final record = await registry.findRecordTolerant(behaviorId);
    if (record == null) return false;
    final subjectPath = normalizeArtifactPath(projectRoot, record.subjectPath);
    final subjectFile = File(subjectPath);
    if (!await subjectFile.exists()) return false;
    return sha256.convert(await subjectFile.readAsBytes()).toString() ==
        certified;
  }

  Future<bool> hasPendingWithArtifacts(
    List<BehaviorRow> rows,
    RunState state,
    ArtifactRegistry registry, {
    required String projectRoot,
    required String feature,
  }) async {
    for (final row in rows) {
      if ((state.behaviorStates[row.id] ?? BehaviorState.pending) !=
          BehaviorState.pending) {
        continue;
      }
      if (await registry.findRecordTolerant(row.id) != null) {
        return true;
      }
      final snakeId = RunDriverStepBuilder.snakeCase(row.id);
      final namespacedTestPath = p.join(
        projectRoot,
        'test',
        'tdd',
        feature,
        '${snakeId}_test.dart',
      );
      if (File(namespacedTestPath).existsSync()) {
        return true;
      }
      // Legacy flat layout (pre-#827) fallback.
      final defaultTestPath = p.join(
        projectRoot,
        'test',
        'tdd',
        '${snakeId}_test.dart',
      );
      if (File(defaultTestPath).existsSync()) {
        return true;
      }
    }
    return false;
  }

  Future<String?> evidenceMisfire(
    CycleEvidence evidence,
    String step,
    String behaviorId, {
    // Review #1566: REQUIRED, not optional — a nullable `kind` defaulting
    // to null would let a future call site that omits it silently revert
    // every contract row to the pre-#1542 dead-end with no analyzer
    // signal (`hasGreen && kind == BehaviorKind.contract` is false for
    // null).
    required BehaviorKind kind,
  }) async {
    switch (step) {
      case 'verify-red':
        if (!await hasEvidence(evidence.redEvidence, behaviorId)) {
          return 'verify-red certified but no red evidence entry exists for '
              '"$behaviorId" in tdd/cycle-log.md';
        }
      case 'make':
        if (!await hasEvidence(evidence.greenEvidence, behaviorId)) {
          return 'make reported green but no green evidence entry exists for '
              '"$behaviorId" in tdd/cycle-log.md';
        }
      case 'refactor':
        final hasRed = await hasEvidence(evidence.redEvidence, behaviorId);
        final hasGreen = await hasEvidence(evidence.greenEvidence, behaviorId);
        // Issue #1542: red is defined out of existence for two classes —
        // (a) the CONTRACT lane, whose verify-red verdict is BLOCKED,
        // never a certified red (issue #1007); (b) the born-green hand
        // transition, which certifies green WITHOUT a prior red (issue
        // #1411) — the journal probe reads the LAST green entry's
        // `- evidence:` marker, so the certification survives state
        // resets. For both classes the GREEN half stays mandatory (a
        // refactor with no green evidence at all still misfires), and
        // every other class keeps the exact red→green→refactor triple
        // (the bug #682 honesty contract).
        //
        // Review #1608: this arm is the certification ACCEPTANCE (the
        // #1542 contract — hashless legacy entries included); the #1592
        // re-entry gate is deliberately stricter (the guard also
        // requires the certification's `- subject-hash:` to bind the
        // current subject), so the refactor window can never be entered
        // on a certification this check would reject.
        final redDefinedOutOfExistence =
            (hasGreen && kind == BehaviorKind.contract) ||
            (hasGreen &&
                !hasRed &&
                await evidence.bornGreenCertified(behaviorId));
        if ((!hasRed || !hasGreen) && !redDefinedOutOfExistence) {
          return 'refactor certified but evidence for "$behaviorId" is '
              'incomplete in tdd/cycle-log.md '
              '(red: $hasRed, green: $hasGreen)';
        }
    }
    return null;
  }

  Future<bool> hasEvidence(
    Future<Set<String>> Function() evidence,
    String behaviorId,
  ) async {
    return (await evidence()).contains(behaviorId);
  }
