// The shared per-invocation state and collaborators the run-driver
// classes hand each other (issue #2250 decomposition of
// run_driver_core.dart). One instance per `RunDriverCore` — `drive` is
// non-reentrant on one instance, so the invocation fields need no
// cross-call guard.
library;

import '../../../cli/zfa_executable.dart';
import 'run_driver_outcome.dart';
import 'run_driver_baseline.dart';
import 'run_driver_evidence_checker.dart';
import 'run_driver_guard_checker.dart';
import 'run_driver_make_post_state.dart';
import 'run_driver_phase_zero.dart';
import 'run_driver_result_collector.dart';
import 'run_driver_seam_manager.dart';
import 'run_driver_step_builder.dart';

class RunDriverContext {
  RunDriverContext()
      : seams = RunDriverSeamManager(),
        resultCollector = const RunDriverResultCollector(
          steps: RunDriverStepBuilder(),
          guards: RunDriverGuardChecker(),
        );

  final RunDriverStepBuilder stepBuilder = const RunDriverStepBuilder();
  final RunDriverEvidenceChecker evidence = const RunDriverEvidenceChecker();
  final RunDriverSeamManager seams;
  final RunDriverGuardChecker guards = const RunDriverGuardChecker(
    seams: RunDriverSeamManager(),
  );
  final RunDriverPhaseZero phaseZero = const RunDriverPhaseZero();
  final RunDriverMakePostStateRecorder makePostState =
      const RunDriverMakePostStateRecorder(steps: RunDriverStepBuilder());
  final RunDriverBaseline baseline = const RunDriverBaseline();
  final RunDriverResultCollector resultCollector;

  /// SPEC 917 (`--stream`, issue #838): the per-step stream context.
  final RunDriverStepStream stream = RunDriverStepStream();

  /// The no-JIT seam (see `ZfaExecutable`): every child entrypoint the
  /// driver spawns itself — the phase-0 `zfa entity create` step (bug
  /// #829) — is resolved to a compiled artifact first. Settable so tests
  /// inject a fake compiler instead of running a real `dart compile exe`.
  ZfaEnsureCompiled ensureCompiled = ZfaExecutable.ensureCompiled;

  /// Issue #1590: `--verbose` — forward EVERY stdout line the step
  /// children print to the run output.
  bool verboseChildLines = false;

  /// Issue #1590: the elapsed-time heartbeat cadence for a running step
  /// (`--heartbeat <seconds>`); null disables.
  Duration? heartbeat;

  /// Issue #1590: forward the step child's stdout lines to the run output.
  /// Default: banner-shaped lines only (starting with the pipeline banner
  /// arrow, FR-005); `--verbose` forwards every line verbatim.
  void forwardChildLine(String line) {
    if (verboseChildLines || line.startsWith('\u2192 ')) print(line);
  }
}

/// SPEC 917 (`--stream`, issue #838): the per-step stream hook plus the
/// invocation labels a [StepStreamEvent] carries. The hook is instance
/// level so the per-behavior helpers can fire it too.
class RunDriverStepStream {
  void Function(StepStreamEvent event)? onStepEvent;

  String? command;
  String? feature;
  String? lane;

  /// Fires one step-verdict.v1 event for a completed step (a no-op when
  /// the hook is unset — the legacy byte-identical output path).
  void emitStep(
    String behavior,
    String step,
    String outcome, {
    int exitCode = 0,
  }) {
    final cb = onStepEvent;
    final featureName = feature;
    if (cb == null || featureName == null) return;
    cb(
      StepStreamEvent(
        command: command ?? 'run',
        feature: featureName,
        behavior: behavior,
        step: step,
        outcome: outcome,
        exitCode: exitCode,
        lane: lane,
      ),
    );
  }
}
