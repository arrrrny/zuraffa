// Subject-drift / adoption checks for `zfa tdd make` (issue #2250).
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/red_classification.dart';
import '../services/arg_placeholder.dart';
import '../services/cycle_evidence.dart';
import '../services/subject_shape.dart';
import '../services/journal.dart';
import '../tdd_plugin.dart';

class MakeDriftChecker {
  const MakeDriftChecker();

  /// The skip transition's subject-identity check (issue #1036): returns
  /// the refusal message when the subject file's CURRENT shape does not
  /// match the shape the certified evidence captured, or null when the
  /// skip may proceed.
  ///
  /// The rule:
  ///   - a certified GREEN entry with a subject hash is authoritative —
  ///     the current subject must match it (an honest #694 re-run after
  ///     a certified make has the same subject; unit skip semantics are
  ///     unchanged);
  ///   - with no green entry (the #1036 bug state), the certified RED
  ///     entry's subject hash is authoritative — a subject a failed make
  ///     rewrote to a placeholder can never take the skip. Issue #1162:
  ///     the red-basis rule FAILS OPEN when the drifted subject is a real
  ///     hand implementation ([acceptImplementedSubjectDrift]) — the
  ///     gen'd test header's own sanctioned transition — so a bug subject
  ///     can certify green; the born-green placeholder classes
  ///     ([subjectIsBornGreenPlaceholder]) keep refusing;
  ///   - hashless entries (legacy logs, or runs with no subject
  ///     artifact) fail open — the pre-#1036 behavior stands — so
  ///     existing logs and fixtures keep skipping exactly as before.
  Future<String?> subjectDriftRefusal(
    String cwd,
    String featureDir,
    ArtifactRecord record,
  ) async {
    final currentHash = await subjectHashAt(cwd, record);
    if (currentHash == null) return null; // no subject artifact to verify
    final evidence = CycleEvidence(featureDir);
    final lastGreen = await evidence.lastEntryFor(
      record.behaviorId,
      kind: 'green',
    );
    final lastRed = await evidence.lastEntryFor(record.behaviorId, kind: 'red');
    final String? certified;
    final String basis;
    if (lastGreen?.subjectHash != null) {
      certified = lastGreen!.subjectHash;
      basis = 'certified green evidence';
    } else if (lastRed?.subjectHash != null) {
      certified = lastRed!.subjectHash;
      basis = 'certified red evidence';
    } else {
      return null; // legacy hashless evidence — fail open (pre-#1036)
    }
    if (currentHash == certified) return null;
    // Issue #1430: the loop's own refactor pass re-proves the suite green
    // over a rewritten certified subject and appends a `refresh` entry
    // re-binding the certified shape to the post-rewrite bytes. Accept the
    // drift the loop itself produced: the behavior's LAST refresh entry
    // matching the CURRENT subject, not older than the certified basis
    // entry (ISO-8601; unparseable or missing timestamps fail closed — the
    // refusal stands), proves the current shape is the re-proved one. An
    // out-of-band edit after the refresh changes the hash and keeps the
    // refusal, so the guard never widens beyond the loop's own rewrite.
    final lastRefresh = await evidence.lastEntryFor(
      record.behaviorId,
      kind: 'refresh',
    );
    if (lastRefresh?.subjectHash != null &&
        lastRefresh!.subjectHash == currentHash &&
        (lastRefresh.exit ?? 1) == 0) {
      final refreshedAt = DateTime.tryParse(lastRefresh.at ?? '');
      final basisAt = DateTime.tryParse(
        (lastGreen?.subjectHash != null ? lastGreen!.at : lastRed?.at) ?? '',
      );
      if (refreshedAt != null &&
          basisAt != null &&
          !refreshedAt.isBefore(basisAt)) {
        print(
          '   subject drift accepted (issue #1430): the current subject '
          "shape is the one the loop's refactor pass re-proved green "
          '(refresh evidence at ${lastRefresh.at}) — the certified '
          'evidence re-binds to it.',
        );
        return null;
      }
    }
    // Issue #1162: a red-basis drift is the hand-implementation
    // transition when the subject is not a born-green placeholder — the
    // drift check just proved the target test passes with its scenario
    // assertions genuinely executing. Fail open; the skip transition's
    // green evidence re-binds to the current subject shape. A green-basis
    // drift (a post-green rewrite) and every placeholder class keep the
    // refusal.
    if (lastGreen?.subjectHash == null && lastRed != null) {
      if (await acceptImplementedSubjectDrift(cwd, record)) return null;
    }
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(cwd, record.subjectPath);
    return 'zfa tdd make: behavior "${record.behaviorId}" — the target '
        'test already passes, but the subject file at $subjectPath no '
        'longer matches the shape the $basis captured (issue #1036): a '
        'skip here would certify green on a subject the red evidence '
        'never exercised — the born-green placeholder class.\n'
        '   $basis subject-hash: $certified\n'
        '   current subject-hash: $currentHash\n'
        '--> fix: restore the subject to its certified shape '
        '(git checkout $subjectPath), or — when the subject was '
        'hand-implemented and the passing test genuinely exercises it — '
        're-certify the transition with `zfa tdd verify-red '
        '${record.behaviorId} --re-certify` (issue #1162), then re-run '
        'make.';
  }

  /// Issue #1331: whether [record] is the complete-but-unowned re-drive
  /// class — the behavior is tombstoned by the feature's LAST reset AND
  /// its surviving green evidence predates that tombstone (or there is
  /// none left at all). The tombstone is the user's explicit "drop the
  /// certification and start over": the certified-hash basis the #1036
  /// guard compares against is stale by decree, and the re-drive's make
  /// sees exactly the state the first drive saw.
  ///
  /// Fail-closed: an absent journal, a corrupt one, an unparseable
  /// tombstone timestamp, or an unparseable evidence timestamp returns
  /// false — the #1036 refusal then stands exactly as before.
  Future<bool> tombstonedReDrive(
    String featureDir,
    ArtifactRecord record,
  ) async {
    final tombstone = await JournalReader.lastResetTombstone(featureDir);
    final tombstoneAt = tombstone.at;
    if (tombstoneAt == null) return false;
    if (!tombstone.behaviors.contains(record.behaviorId)) return false;
    final lastGreen = await CycleEvidence(
      featureDir,
    ).lastEntryFor(record.behaviorId, kind: 'green');
    // No green entry left at all — the re-drive class stands.
    if (lastGreen == null) return true;
    // A PRESENT green entry whose timestamp is missing or unparseable
    // cannot prove it predates the tombstone — fail closed (the #1036
    // refusal stands exactly as before).
    final at = lastGreen.at;
    if (at == null || at.isEmpty) return false;
    final greenAt = DateTime.tryParse(at);
    if (greenAt == null) return false;
    return greenAt.isBefore(tombstoneAt);
  }

  /// Whether the behavior's subject file on disk is one of the
  /// born-green placeholder shapes (issue #1036) — the gate that keeps a
  /// tombstoned re-drive from adopting an empty scaffold into green.
  /// Unreadable subject files fail CLOSED (treated as a placeholder —
  /// the refusal stands), never silently adopted.
  Future<bool> subjectIsBornGreenPlaceholderOnDisk(
    String cwd,
    ArtifactRecord record,
  ) async {
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(cwd, record.subjectPath);
    try {
      return subjectIsBornGreenPlaceholder(
        await File(subjectPath).readAsString(),
      );
    } on FileSystemException {
      return true; // unreadable — keep the refusal (safe failure)
    }
  }

  /// Issue #1162: whether a red-basis drift is the SANCTIONED
  /// hand-implementation transition — the subject on disk is not one of
  /// the pipeline's born-green placeholder shapes, i.e. it was
  /// hand-implemented, exactly what the generated test header's own
  /// instruction produces ("Replace the subject's stub body with real
  /// implementation"). The drift check has already proven the target test
  /// passes right now: the scenario assertions the certified red
  /// exercised genuinely execute against the implemented subject, so the
  /// #694 skip transition may re-bind the green evidence to the new
  /// shape. The born-green classes (scaffolded marker, still-throwing
  /// stubs, the func-scaffold vacuous bodies — issue #1036) keep refusing
  /// via [subjectIsBornGreenPlaceholder].
  ///
  /// Returns true when the drift is ACCEPTED (the acceptance note is
  /// printed); false when the refusal stands (unreadable subject or a
  /// recognized placeholder shape — safe failure, never a silent pass).
  Future<bool> acceptImplementedSubjectDrift(
    String cwd,
    ArtifactRecord record,
  ) async {
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(cwd, record.subjectPath);
    String raw;
    try {
      raw = await File(subjectPath).readAsString();
    } on FileSystemException {
      return false; // unreadable subject — keep the refusal (safe failure)
    }
    if (subjectIsBornGreenPlaceholder(raw)) return false; // #1036 stands
    print(
      '   subject drift accepted (issue #1162): the target test passes '
      'with its scenario assertions genuinely executing against the '
      'hand-implemented subject (not a pipeline placeholder) — the skip '
      'transition re-binds the green evidence to the current subject '
      'shape.',
    );
    return true;
  }

  /// The sha256 of the behavior's subject file at certification time
  /// (issue #1036): binds green evidence to the EXACT subject shape it
  /// exercised. Null when the subject artifact is missing — the field is
  /// omitted and the skip validation fails open for that entry (legacy
  /// tolerance).
  Future<String?> subjectHashAt(String cwd, ArtifactRecord record) async {
    final subjectPath = p.isAbsolute(record.subjectPath)
        ? record.subjectPath
        : p.join(cwd, record.subjectPath);
    final subjectFile = File(subjectPath);
    if (!await subjectFile.exists()) return null;
    return sha256.convert(await subjectFile.readAsBytes()).toString();
  }

  /// The issue #1587 drift-check dedup: the make precondition satisfied
  /// from the verify-red certification.
  ///
  /// Eligible ONLY when every condition holds (anything else returns
  /// null — the caller runs the live drift check, the fail-open
  /// contract):
  ///   - the behavior's LAST cycle-log entry is a `red` entry — a
  ///     green/refactor after it means the behavior moved on, and the
  ///     #694 skip transition / #1036 drift refusal own those shapes;
  ///   - the entry carries a 64-hex `subject-hash` (legacy hashless
  ///     entries fail open, the pre-#1587 behavior stands);
  ///   - the recorded exit is 1 AND the entry's recorded
  ///     `classification` is `assertionFailure` — a certified red proves
  ///     an honest assertion failure, so a red recorded for any other
  ///     reason (or one carrying no classification at all: the legacy
  ///     shape) fails open to the live re-run, and the #742 timeout /
  ///     #1402 zero-match misfire shapes can never be deduped into;
  ///   - the CURRENT subject file's sha256 equals the recorded hash —
  ///     the subject the certification exercised is byte-identical to
  ///     the one generation is about to consume.
  ///
  /// The returned [RunRecord] carries the certification's recorded
  /// command and the certified-red verdict (exit 1, not started-process
  /// shaped evidence is never fabricated — `startedProcess` is true and
  /// `timedOut` false so the #742/#1402 misfire guards pass through).
  /// The record NEVER becomes green evidence: the post-generation
  /// target-test run stays live (issue #1587 FR-006).
  Future<RunRecord?> driftRunDedupCertificate({
    required String cwd,
    required String featureDir,
    required ArtifactRecord record,
  }) async {
    final entries = await CycleEvidence(featureDir).entries();
    ParsedCycleEntry? last;
    for (final entry in entries) {
      if (entry.behaviorId == record.behaviorId) last = entry;
    }
    if (last == null || last.kind != 'red') return null;
    // Issue #1587 review: `kind: red` + exit 1 does not say WHY the run
    // was red — the entry's own classification does. Only a certified
    // assertion failure satisfies the precondition; every other class
    // (and the classification-less legacy shape) fails open.
    if (last.classification != 'assertionFailure') return null;
    final hash = last.subjectHash;
    if (hash == null || hash.length != 64) return null;
    if ((last.exit ?? 0) != 1) return null;
    final currentHash = await subjectHashAt(cwd, record);
    if (currentHash == null || currentHash != hash) return null;
    return RunRecord(
      command: last.command ?? 'certified red evidence ($featureDir)',
      exitCode: 1,
      output: '',
      startedProcess: true,
    );
  }

  /// Issue #1323 (spec 991 FR-001): the two-signal `_argN()` placeholder
  /// diagnosis over the still-failing target run — the test file must
  /// carry the generated marker helper AND the transcript must carry the
  /// placeholder's message token. Unreadable test files (deleted between
  /// the run and this read, permission-denied) fail CLOSED — null, the
  /// generic stop stands — so a filesystem hiccup can never fabricate a
  /// hand-delta seam.
  Future<ArgPlaceholderHit?> argPlaceholderDiagnosis({
    required String testPath,
    required String runOutput,
  }) async {
    try {
      final testContent = await File(testPath).readAsString();
      return argPlaceholderHitOf(
        testContent: testContent,
        runOutput: runOutput,
      );
    } on FileSystemException {
      return null;
    }
  }

  /// Issue #1036: a FAILED make must leave the subject file byte-identical
  /// to what it found — restore the pre-pipeline snapshot when a
  /// generation step mutated (or removed) it. The certified-red throwing
  /// stub then survives the failed make untouched, so the retry fails
  /// honestly instead of skipping green on a placeholder.
  Future<void> restoreSubjectIfMutated(
    File subjectFile,
    String? snapshot, {
    required String reason,
  }) async {
    if (snapshot == null) return; // nothing to restore (subject was absent)
    final exists = await subjectFile.exists();
    if (exists && await subjectFile.readAsString() == snapshot) return;
    await subjectFile.parent.create(recursive: true);
    await subjectFile.writeAsString(snapshot);
    print(
      '   subject restored to its certified-red shape — $reason, and a '
      'failed make leaves no subject mutation (issue #1036)',
    );
  }
}
