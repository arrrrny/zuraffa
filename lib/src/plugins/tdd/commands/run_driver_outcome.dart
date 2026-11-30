// The machine outcome and the per-step stream event `zfa tdd run`,
// `run-engine` and `run-skin` share (issue #2250 decomposition of
// run_driver_core.dart — the shapes are unchanged).
library;

import 'dart:convert';

import '../models/behavior.dart';
import '../models/run_state.dart';
import '../services/lane_receipts.dart';

/// The process exit codes every driver command uses (spec 049's contract,
/// unchanged): 0 complete, 1 stopped, 2 runner-error, 3 corrupt-state,
/// 4 concurrent-run.
class RunDriverExit {
  const RunDriverExit._();

  static const complete = 0;
  static const stopped = 1;
  static const runnerError = 2;
  static const corruptState = 3;
  static const concurrentRun = 4;
}

/// One lane invocation's machine outcome — everything the commands need to
/// print their summary line, set the exit code, and (for the meta driver)
/// decide whether to chain the next lane.
class RunDriverOutcome {
  const RunDriverOutcome({
    required this.result,
    required this.exitCode,
    required this.rows,
    required this.state,
    required this.drove,
    required this.counts,
    required this.skippedWidgetIds,
    this.handStepIds = const [],
    this.stoppedAt,
    this.message,
    this.lane,
  });

  /// complete | stopped | runner-error | corrupt-state | concurrent-run.
  final String result;

  /// 0 complete, 1 stopped, 2 runner-error, 3 corrupt-state,
  /// 4 concurrent-run (spec 049's contract, unchanged).
  final int exitCode;

  /// The FULL test list as read by this invocation (lane commands count
  /// their lane subset; the meta driver counts the union).
  final List<BehaviorRow> rows;

  /// The final run state (null when the run misfired before loading it).
  final RunState? state;

  /// Whether the driving phase began (the pre-driving checks passed). Only
  /// a driving run writes its receipt — a misfired lane leaves the last
  /// honest verdict standing.
  final bool drove;

  /// Counts over the DRIVEN rows (the lane subset; lane-null = all rows)
  /// under [state] — the receipt counts and the lane summary counts.
  final Map<String, int> counts;

  /// The behavior ids the run parked at the designed hand-step (issue
  /// #1568: the planner's seam forecast + make's still-failing red) —
  /// named in the end-of-run summary (`hand_steps=N`).
  final List<String> handStepIds;

  /// `behavior:step` when the run stopped, else null.
  final String? stoppedAt;

  /// The behavior ids the run skipped via --skip-widget (issue #992:
  /// widget-lane gen refusals the operator chose to skip); named in the
  /// end-of-run summary (`skipped-widget=<n>`).
  final List<String> skippedWidgetIds;

  /// A refusal/corruption message printed before the summary line (the
  /// concurrent-run refusal and the corruption recovery path name their
  /// reason).
  final String? message;

  /// The lane this outcome drove ('engine' | 'skin' | null).
  final String? lane;

  /// The receipt verdict vocabulary for this outcome (green | red | error).
  String get verdict => verdictForDriverResult(result);
}

/// SPEC 917 (`--stream`, issue #838): one COMPLETED loop step, streamed
/// as NDJSON the moment it finishes — schema_versioned `step-verdict.v1`.
/// The invocation's final `verdict.v1` envelope still closes the output.
class StepStreamEvent {
  const StepStreamEvent({
    required this.command,
    required this.feature,
    required this.behavior,
    required this.step,
    required this.outcome,
    required this.exitCode,
    this.lane,
  });

  /// The driving command's label (`run`, `run-engine`, `run-skin`).
  final String command;

  final String feature;

  final String behavior;

  /// `gen` | `verify-red` | `make` | `refactor`.
  final String step;

  /// The step's outcome token (`green`, `red`, `deferred`, `skipped`, ...).
  final String outcome;

  /// The step process's exit code (0 for transitions without a spawn).
  final int exitCode;

  /// `engine` | `skin` | null (legacy full-list drive).
  final String? lane;

  Map<String, dynamic> toJson() => {
    'schema_version': 'step-verdict.v1',
    'command': command,
    'feature': feature,
    'behavior': behavior,
    'step': step,
    'outcome': outcome,
    'exit_code': exitCode,
    if (lane != null) 'lane': lane,
    'timestamp': DateTime.now().toUtc().toIso8601String(),
  };

  /// One NDJSON line — flushable as-is.
  String toNdjsonLine() => jsonEncode(toJson());
}
