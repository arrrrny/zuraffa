// Target resolution for `zfa tdd make` (issue #2250 decomposition).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/generation_plan.dart';
import '../services/artifact_registry.dart';
import '../services/feature_path_resolver.dart';
import '../tdd_plugin.dart';
import 'make_evidence_checker.dart';

class MakeTargetResolver {
  MakeTargetResolver({required this.evidence});

  final MakeEvidenceChecker evidence;

  Future<ResolvedTarget> resolveTarget(
    String cwd,
    String? behaviorId,
    String? featureFlag,
  ) async {
    final registries = await scanRegistries(cwd, featureFlag);
    // Issue #1471: the label is the canonical NAME, never the raw
    // `.specify/bugs/<slug>` reference.
    final featureLabel = featureFlag != null && featureFlag.isNotEmpty
        ? TddFeaturePaths.resolveWithPin(
            projectRoot: cwd,
            featureRef: featureFlag,
          ).name
        : featureFlag;

    if (behaviorId != null) {
      final matches = <ResolvedTarget>[];
      for (final entry in registries) {
        final record = await entry.registry.findRecord(behaviorId);
        if (record != null) {
          matches.add(
            ResolvedTarget(record, entry.featureDir, entry.featureName),
          );
        }
      }
      if (matches.isEmpty) {
        final plannedFeature = await evidence.isPlannedInTestList(
          cwd,
          behaviorId,
          featureFlag,
        );
        if (plannedFeature != null) {
          throw MakeResolutionError(
            'behavior "$behaviorId" is planned in the $plannedFeature test '
            'list but has no gen artifacts. Run `zfa tdd gen $behaviorId` '
            'first.',
            outcome: MakeOutcome.runnerError,
            feature: plannedFeature,
          );
        }
        throw MakeResolutionError(
          'unknown behavior id "$behaviorId". No matching record in any '
          'specs/<feature>/tdd/artifacts.json'
          '${featureLabel != null ? ' for feature $featureLabel' : ''}. '
          'Run `zfa tdd gen $behaviorId` to materialize it.',
          outcome: MakeOutcome.runnerError,
          feature: featureLabel,
        );
      }
      if (matches.length > 1) {
        final list = matches
            .map((m) => '${m.record.behaviorId} (${m.featureName})')
            .join(', ');
        throw MakeResolutionError(
          'ambiguous behavior id "$behaviorId" registered in multiple '
          'features: $list. Use --feature to disambiguate.',
          outcome: MakeOutcome.runnerError,
        );
      }
      final target = matches.single;
      await requireTestArtifact(cwd, target);
      return target;
    }

    // No id: infer ONLY when exactly one behavior has gen artifacts
    // and certified-red evidence — the precondition for `make`.
    final candidates = <ResolvedTarget>[];
    for (final entry in registries) {
      final certified = await evidence.certifiedRedBehaviors(entry.featureDir);
      for (final record in await entry.registry.loadAll()) {
        if (certified.contains(record.behaviorId)) {
          final target = ResolvedTarget(
            record,
            entry.featureDir,
            entry.featureName,
          );
          await requireTestArtifact(cwd, target);
          candidates.add(target);
        }
      }
    }
    if (candidates.isEmpty) {
      throw MakeResolutionError(
        'no behavior with both gen artifacts and certified-red evidence — '
        'nothing to make. Run `zfa tdd verify-red <behavior-id>` first.',
        outcome: MakeOutcome.notCertifiedRed,
      );
    }
    if (candidates.length > 1) {
      final list = candidates
          .map((c) => '${c.record.behaviorId} (${c.featureName})')
          .join(', ');
      throw MakeResolutionError(
        'ambiguous invocation: multiple behaviors have certified-red '
        'evidence: $list. Pass an explicit behavior id.',
        outcome: MakeOutcome.runnerError,
      );
    }
    return candidates.single;
  }

  Future<void> requireTestArtifact(String cwd, ResolvedTarget target) async {
    final recordedPath = target.record.testPath;
    final testPath = p.isAbsolute(recordedPath)
        ? recordedPath
        : p.join(cwd, recordedPath);
    if (!await File(testPath).exists()) {
      throw MakeResolutionError(
        'the registry record for behavior "${target.record.behaviorId}" '
        'points to a missing test file at "$recordedPath". Run '
        '`zfa tdd gen ${target.record.behaviorId}` to restore its artifacts.',
        outcome: MakeOutcome.runnerError,
        feature: target.featureName,
      );
    }
  }

  Future<List<RegistryEntry>> scanRegistries(
    String cwd,
    String? featureFlag,
  ) async {
    if (featureFlag != null && featureFlag.isNotEmpty) {
      // Issue #1471: the reference may name a bug directory
      // (`.specify/bugs/<slug>`) outside `specs/` — resolve it through the
      // shared resolver so the registry is read from the REAL directory and
      // the entry is labelled with the canonical name (a plain basename).
      final resolved = TddFeaturePaths.resolveWithPin(
        projectRoot: cwd,
        featureRef: featureFlag,
      );
      final featureDir = resolved.dir;
      return [
        RegistryEntry(
          resolved.name,
          featureDir,
          ArtifactRegistry(featureDir: featureDir),
        ),
      ];
    }
    final specsDir = Directory(p.join(cwd, 'specs'));
    if (!await specsDir.exists()) return const [];
    final dirs = specsDir.listSync().whereType<Directory>().toList()
      ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    final entries = <RegistryEntry>[];
    for (final dir in dirs) {
      final registryFile = File(p.join(dir.path, 'tdd', 'artifacts.json'));
      if (await registryFile.exists()) {
        final name = p.basename(dir.path);
        entries.add(
          RegistryEntry(name, dir.path, ArtifactRegistry(featureDir: dir.path)),
        );
      }
    }
    return entries;
  }
}

/// Resolution-stage failure: message, outcome, and feature context if known.
class MakeResolutionError implements Exception {
  MakeResolutionError(this.message, {required this.outcome, this.feature});

  final String message;
  final MakeOutcome outcome;
  final String? feature;

  @override
  String toString() => message;
}

class RegistryEntry {
  const RegistryEntry(this.featureName, this.featureDir, this.registry);

  final String featureName;
  final String featureDir;
  final ArtifactRegistry registry;
}

class ResolvedTarget {
  const ResolvedTarget(this.record, this.featureDir, this.featureName);

  final ArtifactRecord record;
  final String featureDir;
  final String featureName;
}
