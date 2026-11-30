/// Green-evidence probes shared by the TDD run driver — extracted from
/// `run_driver_core.dart` so no single file exceeds 1500 LOC (issue #2250).
library;

import 'package:crypto/crypto.dart';

import 'dart:io';

import 'package:path/path.dart' as p;

import '../services/artifact_registry.dart';
import '../services/cycle_evidence.dart';
import '../services/test_list_reader.dart';
import '../models/run_state.dart';
import '../models/behavior.dart';
import '../models/artifact_record.dart';
import 'run_driver_paths.dart';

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
Future<Set<String>> certifiedGreenBackedIds(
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
Future<Set<String>> bornGreenCertifiedIds(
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
    final snakeId = snakeCaseId(row.id);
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
