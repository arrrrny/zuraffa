// Step sequencing and the small state predicates the two-phase driver
// shares (issue #2250 decomposition of run_driver_core.dart — the
// windows are unchanged).
library;

import '../models/behavior.dart';
import '../models/run_state.dart';

class RunDriverStepBuilder {
  const RunDriverStepBuilder();

  // -------------------------------------------------------------------
  // Step sequencing (FR-001, FR-005; two-phase outside-in driving).
  // -------------------------------------------------------------------

  List<String> stepsFor(
    BehaviorState state,
    String? inFlightStep, {
    required bool hasGenArtifacts,
    bool hasGreenEvidence = false,
    bool greenTestBacked = false,
    bool bornGreenCertified = false,
  }) {
    const full = ['gen', 'verify-red', 'make', 'refactor'];
    var start = switch (state) {
      BehaviorState.pending => 0,
      BehaviorState.red => 2,
      // Spec 1007: a BLOCKED contract behavior re-enters at verify-red —
      // an implemented contract either unblocks the cycle or keeps it
      // honestly blocked.
      BehaviorState.blocked => 1,
      BehaviorState.mocked || BehaviorState.green => 3,
      BehaviorState.done => 4,
    };
    if (inFlightStep != null && inFlightStep.isNotEmpty) {
      final index = full.indexOf(inFlightStep);
      if (index >= 0) start = index;
    } else if (!hasGenArtifacts) {
      start = 0;
    }
    // Issue #1324: a behavior whose cycle-log already carries green
    // evidence for the current artifact generation (tombstone-filtered)
    // and whose certified test file is backed on disk must NEVER re-enter
    // at gen — gen would clobber the certified pair with a fresh
    // guard-only test, verify-red unexpected-greens against the
    // implemented subject, make refuses subject-drift, and the feature
    // is wedged (re-driving clobbers, making refuses). The window
    // resumes at the phase-2 steps instead: make for a pending claim
    // (the #694 skip / #1331 adoption transitions re-certify honestly),
    // refactor for a green/mocked claim. Behaviors without backed green
    // evidence keep the exact pre-#1324 windows (SC-4).
    //
    // Issue #1592: the guard's scope extends to the BLOCKED state for
    // the born-green-certified class — the behavior whose LAST green
    // entry certifies the #1411 hand transition. The #1007 blocked arm
    // re-enters at index 1 (verify-red), so a born-green-certified
    // blocked contract skipped the `start == 0` guard and re-drove
    // verify-red -> make forever: verify-red unexpected-greens the
    // already-passing test, the flagless make refuses not-certified-red
    // (no certified red can exist for the lane / the born-green class),
    // and the #1411 stop arm prescribes the `--born-green` command that
    // ALREADY ran — the transition never converges. A born-green-
    // certified blocked behavior re-enters at refactor instead, where
    // the #1542 evidence check already accepts the green-only born-green
    // certification: the run completes without manual re-entry. The
    // marker-less blocked shapes (a plain green-only contract, U-1542-1's
    // pinned window) and blocked claims without backed green evidence
    // keep the exact pre-#1592 window — the #1007 re-entry at verify-red
    // is unchanged.
    //
    // Review #1608 (CodeRabbit): `bornGreenCertified` is only true when
    // the certification BINDS the current subject — the caller
    // (_bornGreenCertifiedBehaviors) requires the certifying entry's
    // `- subject-hash:` to match the registered subject file's sha256
    // (the #1036/#1587 byte-identical-subject rule). A subject edited
    // after `make --born-green` therefore keeps the pre-#1592 window and
    // falls back to the honest ladder instead of completing on a stale
    // certification.
    // Review #1608 (zuraffa-review): the refactor child's own suite gate
    // stays baseline-relative (#741/#922) — a certified test already red
    // at the run-start baseline is tolerated by that pre-existing design;
    // the subject binding above is what keeps a drifted subject out of
    // this window.
    // Issue #1759: the born-green class has no pending-state arm. The
    // #1592 widening covered BLOCKED only; a born-green-certified
    // PENDING behavior (the hand-first class that reconciles to pending
    // under a tombstone or an in-flight marker) entered the guard via
    // `start == 0` but was mapped to `make` (index 2), and the flagless
    // make the driver spawns refuses `not-certified-red` — the loop.
    // Map a born-green-certified pending behavior to refactor (index 3)
    // instead, mirroring the blocked arm, so the run converges without
    // re-spawning the already-run `--born-green` make.
    if (hasGreenEvidence &&
        greenTestBacked &&
        (start == 0 ||
            (state == BehaviorState.blocked && bornGreenCertified) ||
            (state == BehaviorState.pending && bornGreenCertified))) {
      start = (state == BehaviorState.pending && !bornGreenCertified) ? 2 : 3;
    }
    return full.sublist(start.clamp(0, full.length));
  }

  List<String> phaseTwoMakeSteps(BehaviorState state, String? inFlightStep) {
    const window = ['make'];
    var start = switch (state) {
      BehaviorState.pending => 0,
      BehaviorState.red => 0,
      BehaviorState.blocked => 0,
      BehaviorState.mocked || BehaviorState.green => 1,
      BehaviorState.done => 1,
    };
    if (inFlightStep != null) {
      final index = window.indexOf(inFlightStep);
      if (index >= 0) start = index;
    }
    return window.sublist(start.clamp(0, window.length));
  }

  List<String> phaseTwoRefactorSteps(
    BehaviorState state,
    String? inFlightStep,
  ) {
    const window = ['refactor'];
    var start = switch (state) {
      BehaviorState.pending => 0,
      BehaviorState.red => 0,
      BehaviorState.blocked => 0,
      BehaviorState.mocked || BehaviorState.green => 0,
      BehaviorState.done => 1,
    };
    if (inFlightStep != null) {
      final index = window.indexOf(inFlightStep);
      if (index >= 0) start = index;
    }
    return window.sublist(start.clamp(0, window.length));
  }

  BehaviorState targetStateFor(String step) => switch (step) {
    'gen' => BehaviorState.pending,
    'verify-red' => BehaviorState.red,
    'make' => BehaviorState.green,
    'refactor' => BehaviorState.done,
    _ => throw ArgumentError.value(step, 'step', 'unknown TDD step'),
  };

  /// The currently-blocked behavior ids in canonical order — the exempt
  /// set shared by the make-post-state record and the refactor spawn's
  /// `--exempt-behaviors`, so both sides of the #1652 gate compute it
  /// from one place.
  List<String> blockedIds(List<BehaviorRow> rows, RunState state) {
    return [
      for (final r in rows)
        if ((state.behaviorStates[r.id] ?? BehaviorState.pending) ==
            BehaviorState.blocked)
          r.id,
    ]..sort();
  }

  List<String> refactorBatchArgs(List<BehaviorRow> rows, RunState state) {
    final blocked = blockedIds(rows, state);
    return [
      '--pass-batch',
      if (blocked.isNotEmpty) ...['--exempt-behaviors', blocked.join(',')],
    ];
  }

  String snakeCase(String id) =>
      id.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');

  /// Issue #1626 (review): the acceptance hand-step paths are resolved by
  /// the ONE shared rule in `vacuous_guard.dart`
  /// ([acceptanceHandStepPathsFor]) — make's refusal and this stop must not
  /// name different files. The registry record is the single path contract
  /// for BOTH the test and the subject (issue #1397 anchoring included);
  /// the disk probe stays the registry-less fallback.
  BehaviorState maxState(BehaviorState a, BehaviorState b) =>
      a.index >= b.index ? a : b;
