/// Path/layout validation for the `zfa tdd gen` flow (issue #2250
/// decomposition): the feature-segment guard, and the legacy-flat-layout
/// detection that compares a registry record's paths against the flat
/// candidates.
///
/// Pure mechanical extraction from `gen_command.dart` — no behavior change.
library;

import 'package:path/path.dart' as p;

import '../models/artifact_record.dart';
import '../services/artifact_registry.dart';
import '../services/feature_path_resolver.dart';

class GenValidator {
  const GenValidator._();

  /// The feature name lands inside the artifact path (bug #827): keep it a
  /// single plain directory segment (mirrors compose/make/verify-red's
  /// `--feature` validation) so a hostile or malformed feature name cannot
  /// escape the `test/tdd/<feature-slug>/` namespace. Issue #1471: the gate
  /// is the shared resolver's supported-shape check, so the check stays in
  /// lockstep with `TddFeaturePaths` — the name handed here is always the
  /// resolver's plain basename, so the message below is reachable only for
  /// a truly unsupported reference.
  static void validateFeatureSegment(String feature) {
    if (!TddFeaturePaths.isSupportedRef(feature)) {
      throw StateError(
        'zfa tdd gen: invalid feature "$feature": expected a single spec '
        'directory name such as 044-test-tdd-generation, not a path.',
      );
    }
  }

  /// Whether [record] names the LEGACY FLAT layout — both recorded paths
  /// resolve to the flat candidates. The recorded form may be
  /// project-relative or machine-absolute; both resolve against the
  /// project root (issue #1397's discipline), never the process CWD.
  static bool recordsFlatLayout(
    ArtifactRecord record,
    String flatTestPath,
    String flatSubjectPath,
    String cwd,
  ) =>
      sameResolvedPath(record.testPath, flatTestPath, cwd) &&
      sameResolvedPath(record.subjectPath, flatSubjectPath, cwd);

  /// Whether the recorded path [recorded] resolves to [absolute].
  static bool sameResolvedPath(String recorded, String absolute, String cwd) =>
      p.equals(normalizeArtifactPath(cwd, recorded), p.normalize(absolute));
}
