/// Path resolution helpers shared by the TDD run driver — extracted from
/// `run_driver_core.dart` so no single file exceeds 1500 LOC (issue #2250).
///
/// Every function here is pure: it reads the filesystem and its arguments
/// only, holding no driver state, which is what makes the group safe to
/// lift out of [RunDriverCore] without threading instance fields through.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../services/vacuous_guard.dart';

/// The snake_case file stem for [id] — the one identifier convention the
/// #827 namespaced artifact layout keys its paths on.
String snakeCaseId(String id) =>
    id.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');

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
  final snakeId = snakeCaseId(behaviorId);
  final candidates = [
    p.join(projectRoot, 'test', 'tdd', feature, '${snakeId}_test.dart'),
    p.join(projectRoot, 'test', 'tdd', '${snakeId}_test.dart'),
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// Issue #1589 (review fix): the project-relative POSIX path of
/// [behaviorId]'s generated contract test, or null when no seam file is
/// on disk — the existence-gated counterpart of
/// `HandSurface.seamPathFor`'s display-only canonical fallback, resolved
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

/// Whether [evidence] certifies [behaviorId] — the one-line predicate the
/// driver's evidence gates read through.
Future<bool> hasEvidence(
  Future<Set<String>> Function() evidence,
  String behaviorId,
) async {
  return (await evidence()).contains(behaviorId);
}

/// Forward the guard-only warning lines [output] carries, if any. A guard
/// that fired without stopping the run still owes the operator its
/// remediation text on stdout.
void forwardGuardOnlyWarning(String output) {
  for (final line in guardOnlyWarningLinesToForward(output)) {
    print(line);
  }
}
