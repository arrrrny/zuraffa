// Summary funnel + acceptance remedy for `zfa tdd make` (issue #2250).
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/generation_plan.dart';
import '../services/cycle_evidence.dart';
import '../services/subject_shape.dart';
import '../services/make_interrupt.dart';
import '../services/vacuous_guard.dart';
import '../services/verdict_emitter.dart';
import '../models/verdict_envelope.dart';
import '../tdd_plugin.dart';

class MakeSummaryPrinter {
  MakeSummaryPrinter({required this.verdict});

  final VerdictContext verdict;
  MakeInterruptMarker? interruptMarker;
  bool interruptInherited = false;
  (String, String, ArtifactRecord)? interruptDriftContext;

  /// Issue #1626: the acceptance hand-step remedy with both file paths —
  /// resolved by the ONE shared rule ([acceptanceHandStepPathsFor]) that
  /// the run driver's marker-absent stop also uses, so make's refusal and
  /// the driver's `--> fix:` line cannot name different files. This surface
  /// always holds the artifact registry record, so both paths are the
  /// RECORDED ones — the conventional-layout fallback inside the resolver
  /// only serves registry-less runs.
  String acceptanceHandStepRemedy({
    required ArtifactRecord record,
    required String projectRoot,
    required String feature,
  }) {
    final paths = acceptanceHandStepPathsFor(
      behaviorId: record.behaviorId,
      projectRoot: projectRoot,
      feature: feature,
      knownTestPath: record.testPath,
      knownSubjectPath: record.subjectPath,
    );
    return acceptanceVacuousHandStepRemedyFor(
      behaviorId: record.behaviorId,
      testPath: paths.testPath,
      subjectPath: paths.subjectPath,
    );
  }

  /// Issue #1669: the drift signal the summary funnel reads at clear time —
  /// whether the crash mutation SURVIVES on disk, computed from the CURRENT
  /// disk state (the subject bytes this run leaves behind), by the same
  /// green-then-red last-entry certified-hash basis rule the #1036 skip
  /// guard applies. Sync (the funnel is sync) and fail-open: an unreadable
  /// subject or log — and hashless legacy evidence with no certified hash —
  /// read as "drift never existed", so the probe never blocks a make and
  /// never widens the marker's keep beyond the comparable classes.
  ///
  /// The born-green placeholder class is NOT live drift: a marker never
  /// legitimizes a vacuous subject (issue #1036/#1398), the refusal's own
  /// remedy (restore the certified shape) resolves that drift, and the
  /// shipped spec-1398 hygiene contract keeps consuming it (U5/A3).
  bool interruptCrashDriftLive() {
    final context = interruptDriftContext;
    if (context == null) return false;
    final (cwd, featureDir, record) = context;
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(cwd, record.subjectPath);
    List<int> bytes;
    try {
      final subjectFile = File(subjectPath);
      if (!subjectFile.existsSync()) return false;
      bytes = subjectFile.readAsBytesSync();
    } on FileSystemException {
      return false;
    }
    try {
      if (subjectIsBornGreenPlaceholder(utf8.decode(bytes))) return false;
    } on FormatException {
      // Undecodable bytes never classify (the predicate never guesses) —
      // not the placeholder class, so the drift comparison proceeds.
    }
    String? certified;
    try {
      final logFile = File(p.join(featureDir, 'tdd', 'cycle-log.md'));
      if (!logFile.existsSync()) return false;
      ParsedCycleEntry? lastGreen;
      ParsedCycleEntry? lastRed;
      for (final entry in parseEntries(logFile.readAsStringSync())) {
        if (entry.behaviorId != record.behaviorId) continue;
        if (entry.kind == 'green') lastGreen = entry;
        if (entry.kind == 'red') lastRed = entry;
      }
      // Issue #1430 divergence (accepted in fix.md Deviations): unlike
      // `_subjectDriftRefusal`, this probe ignores a matching LAST
      // `refresh` re-bind — a post-refresh refusal keeps the marker and
      // the resume takes the #1398 adoption arm instead of the #1430
      // accept (same green evidence, only the label differs). Do not fix
      // one side without the other.
      certified = lastGreen?.subjectHash ?? lastRed?.subjectHash;
    } on FileSystemException {
      return false;
    }
    if (certified == null) return false; // hashless legacy — fail open
    return sha256.convert(bytes).toString() != certified;
  }

  void printSummary({
    required String behavior,
    required MakeOutcome outcome,
    required String feature,
  }) {
    // Issue #1398: the summary line is the every-exit-path funnel (FR-010
    // of spec 047-tdd-make) — the exact point every graceful make exit
    // passes through. Clearing the write-ahead interrupt marker HERE is
    // what makes the marker a crash record: a graceful exit (green,
    // skipped, adopted, adopted-interrupted, refusal, generation-error,
    // preflight) consumes it; only process death leaves one behind.
    // Issue #1669: with ONE compound exception — a NON-adopting exit that
    // INHERITED the marker (crash provenance) while the on-disk subject
    // still differs from the certified hash and is not the born-green
    // placeholder class keeps the marker: consuming it there would leave
    // the crash mutation live with the record gone, and the next resume
    // would read byte-identical to the dishonest hand-edit class and
    // dead-end at the #1036 subject-drift refusal (the #1398 wedge, one
    // refusal later). Every resolving exit still consumes: adopting arms
    // append green evidence binding the CURRENT subject hash, so the
    // drift is resolved by the time the funnel runs, and drift-free /
    // clean-begin refusals never meet the compound (no stale license,
    // no forged crash record). The clear is synchronous and best-effort —
    // it must never fail the make that already finished its work.
    if (interruptInherited && interruptCrashDriftLive()) {
      // Issue #1669 review: the retention note prints BEFORE the
      // machine-readable summary line so the summary line stays the
      // final stdout line on every code path (FR-010). clearSync prints
      // nothing and never throws (best-effort by contract).
      print(
        '   interrupt marker retained (issue #1669): the on-disk subject '
        'still differs from the certified hash while this make exits '
        'without adopting it — the crash record survives so the next '
        'resume can still adopt the interrupted subject (issue #1398) '
        'instead of dead-ending on the #1036 subject-drift refusal.',
      );
    } else {
      interruptMarker?.clearSync();
    }
    print('make: behavior=$behavior outcome=${outcome.label} feature=$feature');
    // Issue #969: the outcome label IS the exit class (shipped
    // taxonomy, carried verbatim into the envelope).
    verdict
      ..exitClass = outcome.label
      ..outcome = switch (outcome) {
        MakeOutcome.green => VerdictOutcome.pass,
        MakeOutcome.greenWithFailedBuild => VerdictOutcome.pass,
        // Issue #1331: the adopted re-drive re-certified green — a pass,
        // distinguishable by its own exit class.
        MakeOutcome.adopted => VerdictOutcome.pass,
        // Issue #1345: compose-placeholder re-entry exits 0 with green
        // evidence — the terminal success grades as pass.
        MakeOutcome.adoptedPlaceholder => VerdictOutcome.pass,
        // Issue #1398: the crash-interrupt recovery re-certified green —
        // the same pass class as the #1331 adoption, its own exit class.
        MakeOutcome.adoptedInterrupted => VerdictOutcome.pass,
        MakeOutcome.skipped => VerdictOutcome.stopped,
        _ => VerdictOutcome.fail,
      }
      ..details['behavior'] = behavior
      ..feature = feature == 'unknown' ? null : feature;
  }
}
