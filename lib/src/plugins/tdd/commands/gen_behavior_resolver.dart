/// Behavior-id resolution and validation for the `zfa tdd gen` flow
/// (issue #2250 decomposition): scanning feature `test-list.md` files
/// through the shared [TestListReader], mapping a row onto [Behavior],
/// the required-field check, and the snake-case file-name fold.
///
/// Pure mechanical extraction from `gen_command.dart` — no behavior change.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/behavior.dart';
import '../services/feature_path_resolver.dart';
import '../services/test_list_reader.dart';

class GenBehaviorResolver {
  const GenBehaviorResolver._();

  /// Resolve a behavior id (e.g. `A1`, `B-003` or `U1`) by scanning feature
  /// `test-list.md` files through the shared [TestListReader] — the single
  /// format contract (bug #617). If [featureFlag] is set, only that feature
  /// is scanned. Otherwise, all features are scanned and the first match in
  /// alphabetical order wins, with a preference for
  /// `044-test-tdd-generation` (the feature this command lives under).
  ///
  /// Returns a null behavior when no row matches; a malformed list surfaces
  /// as a [TestListReadException] (honest stop naming the line, FR-011).
  static Future<(Behavior?, String, String)> resolveBehavior(
    String cwd,
    String behaviorId,
    String? featureFlag,
  ) async {
    if (featureFlag != null && featureFlag.isNotEmpty) {
      // Issue #1471: the reference may name a bug directory
      // (`.specify/bugs/<slug>`) that lives OUTSIDE `specs/`, so resolve it
      // through the shared resolver (pin included) instead of hardcoding
      // `<cwd>/specs/<ref>`. The returned featureName is the resolved NAME
      // (a plain basename) — artifact namespacing stays single-segment.
      final resolved = TddFeaturePaths.resolveWithPin(
        projectRoot: cwd,
        featureRef: featureFlag,
      );
      final featureDir = resolved.dir;
      final testListFile = File('$featureDir/tdd/test-list.md');
      if (await testListFile.exists()) {
        final behavior = await findRow(featureDir, resolved.name, behaviorId);
        if (behavior != null) return (behavior, featureDir, resolved.name);
      }
      return (null, '', '');
    }

    final specsDir = Directory('$cwd/specs');
    if (!await specsDir.exists()) return (null, '', '');

    // No --feature given: scan all feature dirs and reject ambiguous IDs.
    final matches = <(Behavior, String, String)>[];
    final dirs = <Directory>[];
    await for (final entity in specsDir.list()) {
      if (entity is Directory) dirs.add(entity);
    }
    dirs.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    for (final entity in dirs) {
      final featureName = p.basename(entity.path);
      final testListFile = File('${entity.path}/tdd/test-list.md');
      if (!await testListFile.exists()) continue;
      final behavior = await findRow(entity.path, featureName, behaviorId);
      if (behavior != null) {
        matches.add((behavior, entity.path, featureName));
      }
    }
    if (matches.isEmpty) return (null, '', '');
    if (matches.length > 1) {
      final features = matches.map((m) => m.$3).join(', ');
      stderr.writeln(
        'zfa tdd gen: ambiguous behavior id "$behaviorId" found in '
        'multiple features: $features. Use --feature to disambiguate.',
      );
      throw StateError(
        'zfa tdd gen: ambiguous behavior id "$behaviorId" in $features',
      );
    }
    return matches.first;
  }

  /// First row with [behaviorId] in the feature's test list, mapped onto
  /// [Behavior] via the shared reader's contract.
  static Future<Behavior?> findRow(
    String featureDir,
    String featureName,
    String behaviorId,
  ) async {
    final rows = await TestListReader(featureDir).read();
    for (final row in rows) {
      if (row.id != behaviorId) continue;
      return Behavior(
        id: row.id,
        feature: featureName,
        kind: row.kind,
        description: row.description,
        sourceCriterion: row.traces,
        target: row.target,
        persistence: row.persistence,
        golden: row.golden,
        finderKinds: row.finderKinds,
      );
    }
    return null;
  }

  /// Validate the required fields (FR-002).
  static List<String> missingRequiredFields(Behavior b) {
    final missing = <String>[];
    if (b.id.isEmpty) missing.add('behavior id');
    if (b.description.isEmpty) missing.add('description');
    if (b.sourceCriterion.isEmpty) missing.add('source criterion');
    if (b.target.isEmpty) missing.add('target');
    return missing;
  }

  static String toSnakeCase(String s) {
    final out = StringBuffer();
    var lastWasSeparator = false;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == '-' || c == ' ' || c == '_' || c == ':') {
        // Issue #1007: `:` folds too — the `contract:A1` ids plan writes
        // must map to portable file names (`contract_a1_test.dart`, never
        // `contract:a1_test.dart` — a Windows-illegal path). Consecutive
        // separators collapse to ONE underscore (the run driver's
        // disk-layout check `_snakeCase` already folds runs — this aligns
        // gen with it; every canonical id shape `[A|U]\d+` is unchanged).
        if (!lastWasSeparator) out.write('_');
        lastWasSeparator = true;
      } else if (c.toUpperCase() == c && c.toLowerCase() != c && i > 0) {
        if (!lastWasSeparator) out.write('_');
        out.write(c.toLowerCase());
        lastWasSeparator = false;
      } else {
        out.write(c.toLowerCase());
        lastWasSeparator = false;
      }
    }
    return out.toString();
  }
}
