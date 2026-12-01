/// Diagnostic helpers shared by the TDD run driver — extracted from
/// `run_driver_core.dart` so no single file exceeds 1500 LOC (issue #2250).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../services/cycle_evidence.dart';
import '../services/scalar_dummy_subject.dart';
import '../services/vacuous_guard.dart';
import '../services/born_green.dart';
import '../services/widget_scaffold.dart';
import '../services/arg_placeholder.dart';
import '../models/artifact_record.dart';
import '../models/behavior.dart';
import 'run_driver_paths.dart';

/// Issue #1308: the journal hand-step violation for a stop reported at
/// the named hand step (`<id>:hand`): what to write (an assertion on
/// the observable outcome) and where (the generated test file,
/// project-relative). Shared by the lane journal entries so the ONE
/// explicit, named hand step is machine-parseable everywhere.
///
/// Issue #1323: the dispatch keys on the test's OWN marker — the
/// `_argN()` placeholder helper means the hand-delta seam stop (the
/// #1323 vocabulary: the exact representative edit); the vacuous-guard
/// marker (or no marker, the degenerate fallback) keeps the #1308
/// vocabulary. Content-keyed because the aggregate outcome carries
/// only `stoppedAt` — and each arm's stop condition is itself keyed on
/// the same content, so the dispatch is exact for both.
/// [projectRoot] is the caller's real project root (issue #1471: the
/// `specs`-segment walk-up assumed `<root>/specs/<feature>` and
/// mis-resolved a bug directory, `.specify/bugs/<slug>`).
String handStepViolationFor(
  String stoppedAt,
  String featureDir, {
  required String projectRoot,
}) {
  final behaviorId = stoppedAt.substring(0, stoppedAt.lastIndexOf(':'));
  final feature = p.basename(featureDir);
  final testPath = existingGeneratedTestPath(
    projectRoot: projectRoot,
    feature: feature,
    behaviorId: behaviorId,
  );
  final relativeTestPath = testPath != null
      ? p.relative(testPath, from: projectRoot)
      : p.join('test', 'tdd', feature, '${snakeCaseId(behaviorId)}_test.dart');
  if (testPath != null) {
    try {
      final hit = argPlaceholderHitInContent(File(testPath).readAsStringSync());
      if (hit != null) {
        return argPlaceholderHandStepViolation(
          index: hit.index,
          behaviorId: behaviorId,
          testPath: relativeTestPath,
          declaredType: hit.declaredType,
        );
      }
      // Issue #1373: the scaffolded placeholder's own vocabulary — the
      // remedy is the author finders flow, not the #1308 outcome
      // assertion.
      if (contentIsScaffolded(File(testPath).readAsStringSync())) {
        return 'hand-step=$behaviorId:hand — this is a SCAFFOLDED widget '
            'test (the $scaffoldedMarker marker, issue #912 defect 3): '
            'author concrete scenario finders, then run '
            '`zfa tdd make $behaviorId --author --finders-file '
            '<finders.txt>` (issue #1258)';
      }
      // Issue #1411: the born-green hand-first vocabulary — the test
      // carries the <id>:hand attestation (the designed hand step was
      // completed before the first red certification); the remedy is
      // make's born-green transition, which re-verifies the whole
      // gate honestly.
      if (contentCarriesHandStepHeader(
        File(testPath).readAsStringSync(),
        behaviorId,
      )) {
        return 'hand-step=$behaviorId:hand — the hand step was completed '
            'before the first red certification (issue #1411): certify '
            'the born-green hand transition with `zfa tdd make '
            '$behaviorId --born-green`';
      }
    } on FileSystemException {
      // Fall through to the #1308 vocabulary — a record, never a gate.
    }
  }
  return vacuousGuardHandStepViolation(
    behaviorId: behaviorId,
    testPath: relativeTestPath,
  );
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

/// Issue #1651: whether the registry [record]'s artifact state is the
/// placeholder-green class — the subject body is a scalar dummy AND
/// the paired test's assertion set is type-only. Both reads fail OPEN
/// (the same contract as the marker probe above): a missing or
/// unreadable artifact keeps the fallback arm serving the stop.
///
/// The classification rides the ONE decision predicate make's 9b gate
/// uses ([scalarDummyGreenMustRefuse]) so the two surfaces never
/// disagree: the verdict is master's #1667 policy — the type-only
/// class is refused whether or not the test carries the marker, and
/// the pair's declared routing / the spec's scenarios do NOT exempt
/// it (the #1310-floor exemption was removed by the #1679 merge
/// review, keeping make's step 3c and this probe in lockstep).
Future<bool> placeholderGreenDetected({
  required String projectRoot,
  required ArtifactRecord? record,
}) async {
  if (record == null) return false;
  try {
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(projectRoot, record.subjectPath);
    final testPath = p.isAbsolute(record.testPath)
        ? record.testPath
        : p.join(projectRoot, record.testPath);
    final subjectFile = File(subjectPath);
    final testFile = File(testPath);
    if (!subjectFile.existsSync() || !testFile.existsSync()) return false;
    final subjectContent = await subjectFile.readAsString();
    final testContent = await testFile.readAsString();
    return scalarDummyGreenMustRefuse(
      subjectSource: subjectContent,
      testSource: testContent,
    );
  } on FileSystemException {
    return false;
  }
}
