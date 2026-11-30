// The state a MakeDriver hands to MakeGenerator (issue #2250 decomposition).
library;

import '../models/artifact_record.dart';
import '../models/red_classification.dart';
import '../models/behavior.dart';
import '../models/generation_plan.dart';
import '../services/runner.dart';
import '../services/generation_planner.dart';
import '../services/suite_guard.dart';
import '../services/pipeline_runner.dart';
import 'make_target_resolver.dart';

class MakeDriverResult {
  const MakeDriverResult({
    required this.cwd,
    required this.target,
    required this.record,
    required this.testPath,
    required this.testName,
    required this.singleTemplate,
    required this.suiteTemplate,
    required this.fileTemplate,
    required this.runner,
    required this.planner,
    required this.pipelineRunner,
    required this.guard,
    required this.timeoutOverride,
    required this.zfaBinFlag,
    required this.featureRef,
    required this.featureLabel,
    required this.suiteBaselinePath,
    required this.baselineScope,
    required this.vacuousRowKind,
    required this.driftRun,
    required this.alreadyGreen,
    required this.adoptedReDrive,
    required this.adoptedReDriveFlavor,
    required this.placeholderReDrive,
    required this.baseline,
    required this.baselineFromCache,
    required this.baselineFingerprint,
  });

  final String cwd;
  final ResolvedTarget target;
  final ArtifactRecord record;
  final String testPath;
  final String testName;
  final String singleTemplate;
  final String suiteTemplate;
  final String? fileTemplate;
  final SingleTestRunner runner;
  final GenerationPlanner planner;
  final PipelineRunner pipelineRunner;
  final SuiteGuard guard;
  final Duration? timeoutOverride;
  final String? zfaBinFlag;
  final String? featureRef;
  final String? featureLabel;
  final String? suiteBaselinePath;
  final String? baselineScope;
  final BehaviorKind? vacuousRowKind;
  final RunRecord driftRun;
  final bool alreadyGreen;
  final bool adoptedReDrive;
  final MakeOutcome adoptedReDriveFlavor;
  final bool placeholderReDrive;
  final SuiteSnapshot? baseline;
  final bool baselineFromCache;
  final String? baselineFingerprint;
}
