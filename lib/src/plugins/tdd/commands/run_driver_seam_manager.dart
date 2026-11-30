// The parked-seam handoff the phase-2 refactor gate consumes (issue
// #1589) plus the generated-test path probe (issue #2250 decomposition of
// run_driver_core.dart — the resolution rules are unchanged).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/behavior.dart';
import '../models/routing.dart';
import '../services/contract_blocked_receipt.dart';
import '../services/declared_routing.dart';
import '../services/reproof_failure_classifier.dart' show parseFailingTestNames;
import '../services/unit_contract_shape.dart';
import 'run_driver_step_builder.dart';

class RunDriverSeamManager {
  RunDriverSeamManager();

  /// Issue #1589: the parked contracts' seam file paths (project-relative)
  /// the phase-2 refactor gate must tolerate — pre-existing-failure
  /// economics for a BLOCKED verdict. Seeded from the persisted state
  /// (blocked contract + verdict receipt on disk — cross-lane/resume
  /// parkings), the still-blocked skip arm, and this run's parkings; the
  /// set is complete before the first phase-2b refactor spawns and is
  /// handed to every refactor child as `--parked-seam <path>`. Every path
  /// is existence-gated (review fix): the flag only ever names a seam the
  /// driver SAW parked, never `seamPathFor`'s display-only fallback.
  /// Per-run instance state (drive is non-reentrant per instance).
  final Set<String> parkedSeamPaths = <String>{};

  /// Issue #1589 (review fix): the failing-test identifiers the parked
  /// verdicts RECORDED, handed to refactor children as
  /// `--parked-failure <identifier>` so the tolerance pins to the known
  /// red instead of exempting a whole seam file. Read from each verdict
  /// receipt's `output_excerpt` (the transcript the verdict actually saw)
  /// when it is parseable; a seam with no identifier here keeps the
  /// coarser file-level tolerance, which is what the pre-review flag did
  /// for every seam.
  final Set<String> parkedFailureIdentifiers = <String>{};

  /// Issue #1589 (review fix): record [behaviorId]'s parked verdict for the
  /// phase-2 refactor gate — the seam file ONLY when it exists on disk (the
  /// `--parked-seam` handoff must never name a file the driver did not see
  /// parked), plus the failing-test identifiers the verdict RECORDED, so
  /// the gate pins its tolerance to the known red instead of exempting the
  /// whole seam file. [attestedOutput] overrides the verdict receipt's
  /// transcript for a parking this run observed directly (the verify-red
  /// step's own output); otherwise the persisted receipt's
  /// `output_excerpt` is used. An unparseable transcript contributes no
  /// identifier — the seam keeps the coarse file-level tolerance, which is
  /// all a caller could attest.
  void addParkedSeam({
    required String behaviorId,
    required String projectRoot,
    required String feature,
    String? attestedOutput,
  }) {
    final seamPath = existingSeamRelativePath(
      behaviorId,
      projectRoot: projectRoot,
      feature: feature,
    );
    if (seamPath != null) parkedSeamPaths.add(seamPath);
    final output =
        attestedOutput ??
        ContractBlockedReceiptStore(
          projectRoot: projectRoot,
        ).read(behaviorId: behaviorId, feature: feature)?.outputExcerpt;
    if (output != null && output.trim().isNotEmpty) {
      parkedFailureIdentifiers.addAll(parseFailingTestNames(output));
    }
  }

  /// Issue #1589 (review fix): the project-relative POSIX path of
  /// [behaviorId]'s generated contract test, or null when no seam file is
  /// on disk — the existence-gated counterpart of
  /// [HandSurface.seamPathFor]'s display-only canonical fallback, resolved
  /// through the same two candidates.
  String? existingSeamRelativePath(
    String behaviorId, {
    required String projectRoot,
    required String feature,
  }) {
    final existing = existingGeneratedTestPath(
      projectRoot: projectRoot,
      feature: feature,
      behaviorId: behaviorId,
    );
    if (existing == null) return null;
    return p.relative(existing, from: projectRoot).replaceAll(r'\', '/');
  }

  /// The generated unit test file for [behaviorId] when one exists on
  /// disk — the #827 namespaced layout first, the legacy flat fallback
  /// second (the same resolution `_hasPendingWithArtifacts` uses). The
  /// file is the single source of truth the #1308 vacuous-green stop arm
  /// keys on: the traced entity/void path's test carries the
  /// [vacuousGuardMarker], the fallback path's does not.
  String? existingGeneratedTestPath({
    required String projectRoot,
    required String feature,
    required String behaviorId,
  }) {
    final snakeId = RunDriverStepBuilder.snakeCase(behaviorId);
    final candidates = [
      p.join(projectRoot, 'test', 'tdd', feature, '${snakeId}_test.dart'),
      p.join(projectRoot, 'test', 'tdd', '${snakeId}_test.dart'),
    ];
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// The unit lane's hand-step forecast (SPEC 1489): WHICH of the lane's
  /// unit behaviors have a declared contract returning an entity that
  /// does not exist on disk yet. Best-effort by contract: any resolution
  /// failure contributes an empty set — the forecast is observability
  /// and (issue #1568) the run-level park gate, never a run stopper, and
  /// it never touches the state.
  Future<Set<String>> entityReturnSeamIds({
    required String projectRoot,
    required String featureName,
    required String featureDir,
    required List<BehaviorRow> rows,
  }) async {
    final unitRows = rows.where((r) => r.kind == BehaviorKind.unit).toList();
    if (unitRows.isEmpty) return const {};
    try {
      final declared = <Signature?>[
        for (final row in unitRows)
          await DeclaredRouting.declaredSignatureFor(
            cwd: projectRoot,
            featureName: featureName,
            featureDir: featureDir,
            behaviorId: row.id,
          ),
      ];
      final seamIndices =
          await UnitContractShape.entityReturnSeamIndicesResolved(
            declared: declared,
            cwd: projectRoot,
          );
      return {
        for (final index in seamIndices)
          if (index >= 0 && index < unitRows.length) unitRows[index].id,
      };
    } on Exception {
      return const {};
    }
  }
