// Issue #1652: make's certified post-state snapshot — the record the
// immediately-following `--pass-batch` refactor spawn inherits (issue
// #2250 decomposition of run_driver_core.dart; best-effort by contract,
// unchanged).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/behavior.dart';
import '../models/run_state.dart';
import '../services/make_post_state.dart';
import '../services/pass_batch_ledger.dart';
import '../services/runner.dart';
import '../services/tree_snapshot.dart';
import 'run_driver_step_builder.dart';

class RunDriverMakePostStateRecorder {
  const RunDriverMakePostStateRecorder({required this.steps});

  final RunDriverStepBuilder steps;

  /// Issue #1588: the batch context a refactor pass hands every spawn —
  /// `--pass-batch` (the ledger opt-in) plus the lane's parked BLOCKED
  /// behavior ids as `--exempt-behaviors` (their red tests are the
  /// designed park state, #1007/#1544, and must not poison the gate the
  /// baseline cannot know about). Issue #1624: every refactor spawn —
  /// phase 1 and phase 2b — carries these args. Sorted for a stable
  /// ledger key and stable spawn argv.
  /// Issue #1652: snapshot make's certified post-state (context keys +
  /// `lib`/`test` byte digests + the honest green verdict) into
  /// `tdd/make-post-state.json`. Best-effort by contract: any failure is
  /// one warning line — a missing record costs the NEXT refactor spawn
  /// one full pipeline, never correctness (the ledger's own stance for
  /// derived data). Issue #1676: the snapshot runs on the `skipped`
  /// outcome too — the skip transition's target-test green is live
  /// post-state evidence on the current tree, and the post-#1651
  /// hand-step flow ends every behavior there.
  Future<void> record({
    required String behaviorId,
    required String outcome,
    required int exitCode,
    required List<BehaviorRow> rows,
    required RunState state,
    required String projectRoot,
    required String featureDir,
    required String? suiteBaselinePath,
    required String? baselineScope,
  }) async {
    try {
      var suiteTemplate = await const SingleTestRunner().loadSuiteTemplate(
        workingDirectory: projectRoot,
      );
      if (baselineScope != null && baselineScope.isNotEmpty) {
        suiteTemplate = '$suiteTemplate $baselineScope';
      }
      final libNow = await TreeSnapshot.capture(
        projectRoot,
        trees: const ['lib'],
      );
      final testNow = await TreeSnapshot.capture(
        projectRoot,
        trees: const ['test'],
      );
      // The same exempt set the batch refactor args hand the spawn: the
      // currently-blocked behavior ids, canonical order.
      final blocked = steps.blockedIds(rows, state);
      // Issue #1676: the verdict is named honestly per outcome — the
      // green application keeps its byte-identical #1652 wording; the
      // skip transition names its own evidence (the target-test green it
      // just certified on the current tree), never mislabeled as green.
      // The switch (not an else) keeps the token and the label in
      // lockstep: a third token added to the recording gate above fails
      // loud here instead of being silently recorded under a skip label
      // — the surrounding catch degrades the throw to the warning line
      // and writes no record, exactly like the best-effort contract.
      final verdict = switch (outcome) {
        'green' =>
          'make $behaviorId outcome=green exit $exitCode '
              '(post-generation green evidence)',
        'skipped' =>
          'make $behaviorId outcome=skipped exit $exitCode '
              '(skip-transition target-test green evidence on the '
              'current tree; issue #1676)',
        _ => throw StateError(
          'unrecordable make outcome "$outcome" (issue #1676)',
        ),
      };
      final record = MakePostState(
        capturedAt: DateTime.now().toUtc().toIso8601String(),
        behaviorId: behaviorId,
        suite: suiteTemplate,
        baselineKey: await PassBatchLedger.baselineKeyFor(suiteBaselinePath),
        configKey: await PassBatchLedger.configKeyFor(projectRoot),
        exemptBehaviors: blocked,
        libDigest: PassBatchLedger.treeDigest(libNow),
        testDigest: PassBatchLedger.treeDigest(testNow),
        greenVerdict: verdict,
      );
      await record.write(featureDir: featureDir);
    } catch (e) {
      print(
        'zfa tdd run: make-post-state record could not be written '
        '(issue #1652) — the next refactor pays one full pipeline: $e',
      );
    }
  }
