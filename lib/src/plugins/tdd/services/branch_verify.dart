/// Branch-wide TDD verification support (issue #2323).
///
/// `zfa tdd verify --branch` runs the per-feature mutation audit for EVERY
/// feature on the branch — the documented branch-wide verification the CLI
/// was missing (it only knew `--feature`). This file holds the two pure
/// pieces that make that possible:
///
///  * [BranchFeatureDiscovery] — the feature set to audit: every directory
///    under `specs/` and `.specify/bugs/` that carries a `tdd/artifacts.json`
///    (the same registry file the single-feature audit derives its scope
///    from), sorted by directory basename for a stable run order.
///  * [BranchGate] — the aggregate gate over the per-feature decisions, using
///    the SAME precedence the single-feature [MutationGateDecision] uses, so a
///    branch passes only when every feature passes. An empty branch is an
///    honest `notAssessed`, never a silent pass.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/project/project_root.dart';
import '../models/mutation_outcome.dart';
import 'feature_path_resolver.dart';

/// Discovers the features a branch-wide verify must audit.
abstract final class BranchFeatureDiscovery {
  /// Every feature directory under [projectRoot] that carries a
  /// `tdd/artifacts.json`, sorted by directory basename.
  ///
  /// Both documented feature roots are scanned: `specs/<name>` (the legacy
  /// and canonical shape) and `.specify/bugs/<slug>` (the bug extension's
  /// pin). A directory without the registry file is not a feature to audit
  /// and is skipped — the same predicate the single-feature audit's scope
  /// derivation relies on.
  static List<ResolvedFeatureDir> discover(String projectRoot) {
    final found = <ResolvedFeatureDir>[];
    for (final parent in const ['specs', '.specify/bugs']) {
      final dir = Directory(p.join(projectRoot, parent));
      if (!dir.existsSync()) continue;
      final children = dir.listSync().whereType<Directory>().toList()
        ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
      for (final child in children) {
        final registry = File(p.join(child.path, 'tdd', 'artifacts.json'));
        if (!registry.existsSync()) continue;
        found.add(
          TddFeaturePaths.resolve(
            projectRoot: projectRoot,
            featureRef: p.relative(child.path, from: projectRoot),
          ),
        );
      }
    }
    found.sort((a, b) => a.name.compareTo(b.name));
    return found;
  }
}

/// The aggregate gate over a branch's per-feature mutation decisions.
abstract final class BranchGate {
  /// The worst gate among [decisions], by the single-feature precedence
  /// (notAssessed > preflightRed > failSurvived > failTimeout > pass).
  ///
  /// An empty [decisions] list is `notAssessed` — a branch with nothing to
  /// audit must report honestly rather than pass vacuously.
  static MutationGateDecision aggregate(List<MutationGateDecision> decisions) {
    if (decisions.isEmpty) return MutationGateDecision.notAssessed;
    const order = [
      MutationGateDecision.notAssessed,
      MutationGateDecision.preflightRed,
      MutationGateDecision.failSurvived,
      MutationGateDecision.failTimeout,
      MutationGateDecision.pass,
    ];
    for (final candidate in order) {
      if (candidate == MutationGateDecision.pass) break;
      if (decisions.contains(candidate)) return candidate;
    }
    return MutationGateDecision.pass;
  }
}

/// Resolves the project root a branch verify runs against, preferring an
/// explicit `--project` so the command never depends on the process-global
/// `Directory.current` (mirrors `verify_command`'s own resolution).
String resolveBranchProjectRoot(String? projectFlag) =>
    projectFlag != null && projectFlag.isNotEmpty
    ? p.absolute(projectFlag)
    : ProjectRoot.find(anchorDir: 'specs');
