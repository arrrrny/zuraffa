import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;
import 'package:yaml/yaml.dart';

import '../../package/pub_dev.dart';
import '../../skew/skew_contract.dart'
    show consumerCoreConstraint, consumerCoreConstraintForVersion;
import '../../version.dart';

/// Kind of dependency entry in pubspec.yaml.
enum DependencyKind { regular, dev, override }

/// Describes a zuraffa dependency to be wired into a project's pubspec.yaml.
class DependencySpec {
  final String name;
  final DependencyKind kind;

  /// Git source (when the dependency is fetched from git rather than pub.dev).
  final String? gitUrl;
  final String? gitPath;
  final String? gitRef;

  /// Concrete version for [DependencyKind.override] entries
  /// (e.g. `14.1.0` for the analyzer override).
  final String? version;

  const DependencySpec({
    required this.name,
    required this.kind,
    this.gitUrl,
    this.gitPath,
    this.gitRef,
    this.version,
  });

  bool get isGit => gitUrl != null;
  bool get isOverride => kind == DependencyKind.override;

  @override
  String toString() {
    switch (kind) {
      case DependencyKind.regular:
        return isGit ? '$name (git)' : name;
      case DependencyKind.dev:
        return 'dev:$name';
      case DependencyKind.override:
        return 'override:$name=${version ?? "?"}';
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DependencySpec &&
          name == other.name &&
          kind == other.kind &&
          gitUrl == other.gitUrl &&
          gitPath == other.gitPath &&
          gitRef == other.gitRef &&
          version == other.version;

  @override
  int get hashCode => Object.hash(name, kind, gitUrl, gitPath, gitRef, version);
}

/// Result of wiring dependencies into a project.
class WireResult {
  /// Names of dependencies that were successfully added.
  final List<String> added;

  /// Names of dependencies that were already present (skipped).
  final List<String> skipped;

  /// Names of dependencies that could not be added.
  final List<String> failed;

  /// Whether this was a dry run (no writes).
  final bool dryRun;

  const WireResult({
    this.added = const [],
    this.skipped = const [],
    this.failed = const [],
    this.dryRun = false,
  });

  bool get isSuccess => failed.isEmpty;
  bool get didNothing => added.isEmpty && skipped.isNotEmpty;
}

/// Wires the standard zuraffa dependency set into a project's pubspec.yaml.
///
/// Used by both `zfa setup` (new app bootstrap) and `zfa init` (existing
/// project dependency wiring) so the two commands stay in sync.
class DependencyWirer {
  /// Final-resort fallback when the source package's pubspec is not
  /// reachable (pre-`pub get`, offline, package missing). Matches the
  /// `analyzer` range zuraffa itself depends on (see root `pubspec.yaml`:
  /// `analyzer: ">=14.0.0 <15.0.0"`). Kept as a caret-pin of the lowest
  /// acceptable analyzer 14.x so freshly wired apps stay on the same
  /// resolver graph the monorepo ships.
  static const pureDartAnalyzerFallback = '^14.0.0';

  static const _zuraffaGitUrl = 'https://github.com/arrrrny/zuraffa.git';

  /// The `zorphy_annotation` range wired into consumers. MUST equal the
  /// range this package itself declares (root `pubspec.yaml`): the
  /// generated code is only as new as the annotation major both sides
  /// resolve, and a pinned tripwire test (`dependency_wirer_test.dart`)
  /// keeps the two from drifting apart.
  ///
  /// Capped below `3.0.1` while the committed `*.zorphy.dart` is older than
  /// the 3.0.1 generation (issue #2322).
  static const zorphyAnnotationConstraint = '>=3.0.0-dev.10 <3.0.1';

  /// Flutter apps need both `analyzer` and `meta` overlays: the Flutter
  /// SDK pins `meta 1.18.0` while analyzer >=13.1.0 requires
  /// `meta ^1.18.3`, so version solving always fails. With analyzer 14.x
  /// the meta requirement is even stricter (`^1.19.0`); overlaying both
  /// keeps the resolver graph valid. The analyzer override is the
  /// lowest-acceptable 14.x release so it matches the zuraffa monorepo's
  /// own range; the meta overlay is the matching 1.19+ floor. Kept as the
  /// final-resort fallback when `zuraffa_flutter`'s pubspec is not yet
  /// resolved.
  static const flutterAnalyzerFallback = '^14.0.0';
  static const flutterMetaFallback = '^1.19.0';

  /// Resolves the analyzer override version by reading the source package's
  /// `pubspec.yaml` at runtime (via [resolvePackageOverrides]). The
  /// canonical sources of truth are `zuraffa_flutter` (Flutter) and
  /// `zuraffa` (pure-Dart); this helper mirrors their analyzer range so
  /// freshly wired apps stay on the same resolver graph the zuraffa
  /// monorepo ships (issue #1256 contract: setup must always mirror the
  /// analyzer the monorepo actually uses — analyzer 14 for the v6 line).
  ///
  /// Falls back to [flutterAnalyzerFallback] / [pureDartAnalyzerFallback]
  /// when the source package is not yet resolved.
  static String resolveAnalyzerOverride({required bool isFlutter}) {
    final resolved = resolvePackageOverrides(
      isFlutter ? 'zuraffa_flutter' : 'zuraffa',
    );
    return resolved['analyzer'] ??
        (isFlutter ? flutterAnalyzerFallback : pureDartAnalyzerFallback);
  }

  /// Resolves the meta override version by reading the source package's
  /// `pubspec.yaml` at runtime (via [resolvePackageOverrides]). For Flutter
  /// projects only — pure-Dart projects do not overlay meta.
  ///
  /// Falls back to [flutterMetaFallback] when the source package is not
  /// yet resolved.
  static String resolveMetaOverride() {
    final resolved = resolvePackageOverrides('zuraffa_flutter');
    return resolved['meta'] ?? flutterMetaFallback;
  }

  /// Back-compat: the historical `analyzerOverrideVersion` constant. New
  /// callers should use [resolveAnalyzerOverride]; this remains so the
  /// `flutterAnalyzerOverrideVersion` test pin (which asserted the literal)
  /// continues to work without a silent drift.
  @Deprecated(
    'Use resolveAnalyzerOverride(isFlutter: ...) so the wired value '
    'mirrors the source package',
  )
  static String get analyzerOverrideVersion => pureDartAnalyzerFallback;

  /// Back-compat: see [analyzerOverrideVersion].
  @Deprecated(
    'Use resolveAnalyzerOverride(isFlutter: true) so the wired value '
    'mirrors zuraffa_flutter',
  )
  static String get flutterAnalyzerOverrideVersion => flutterAnalyzerFallback;

  /// Back-compat: see [analyzerOverrideVersion].
  @Deprecated(
    'Use resolveMetaOverride() so the wired value mirrors zuraffa_flutter',
  )
  static String get flutterMetaOverrideVersion => flutterMetaFallback;

  /// Returns the standard zuraffa dependency set for the given project type.
  ///
  /// [isFlutter] selects `zuraffa_flutter` + `flutter_lints` (Flutter apps)
  /// versus `zuraffa` (pure Dart packages), and picks the override set:
  /// Flutter apps get the analyzer + meta overrides that match
  /// `zuraffa_flutter`'s own pubspec, pure Dart packages pin analyzer
  /// directly. All other entries are shared.
  static List<DependencySpec> standardSet({required bool isFlutter}) {
    return [
      // The core range is derived from the running generator's major
      // (skew_contract.dart): the wired range admits exactly the cores
      // this generator can generate against.
      DependencySpec(
        name: isFlutter ? 'zuraffa_flutter' : 'zuraffa',
        kind: DependencyKind.regular,
        version: consumerCoreConstraint,
      ),
      // Hosted, not git: zuraffa itself depends on zorphy_annotation from
      // hosted (>=3.0.0-dev.10 <3.0.1). A root-level git pin creates a source
      // conflict pub cannot solve, so the wired declaration matches the root
      // pubspec.
      const DependencySpec(
        name: 'zorphy_annotation',
        kind: DependencyKind.regular,
        version: zorphyAnnotationConstraint,
      ),
      // Issue #1256: zuraffa_ui is the certified UI vocabulary (ZuraffaApp
      // + identified Zfa components) — the one UI vocabulary zuraffa apps
      // use. New Flutter apps created via `zfa setup` / `zfa init` wire it
      // by default so the generation contract ("zfa-only output needs no
      // manual migration") holds from day zero. Flutter-only: pure Dart
      // packages have no UI surface.
      if (isFlutter)
        const DependencySpec(
          name: 'zuraffa_ui',
          kind: DependencyKind.regular,
          version: '^0.1.0',
        ),
      // Flutter 3.47 deprecates `package:flutter/material.dart` in favour of
      // the published `material_ui` package. Generated views import
      // `package:material_ui/material_ui.dart`, so a Flutter app must declare
      // it directly (the way zuraffa_flutter is wired) to satisfy
      // depend_on_referenced_packages. Flutter-only: pure Dart has no UI.
      if (isFlutter)
        const DependencySpec(
          name: 'material_ui',
          kind: DependencyKind.regular,
          version: '^1.11.0',
        ),
      // #281: Wire json_annotation as a direct regular dep so generated entity
      // files (which use @JsonSerializable / JsonKey) satisfy
      // depend_on_referenced_packages and json_serializable stops warning.
      const DependencySpec(
        name: 'json_annotation',
        kind: DependencyKind.regular,
      ),
      const DependencySpec(name: 'build_runner', kind: DependencyKind.dev),
      if (!isFlutter)
        const DependencySpec(name: 'test', kind: DependencyKind.dev),
      // #281: json_serializable is registered as a builder in build.yaml; it
      // must also be a direct dev dep so build_runner resolves the builder and
      // depend_on_referenced_packages is satisfied.
      const DependencySpec(name: 'json_serializable', kind: DependencyKind.dev),
      if (isFlutter)
        const DependencySpec(name: 'flutter_lints', kind: DependencyKind.dev),
      if (isFlutter) ...[
        DependencySpec(
          name: 'analyzer',
          kind: DependencyKind.override,
          version: resolveAnalyzerOverride(isFlutter: true),
        ),
        DependencySpec(
          name: 'meta',
          kind: DependencyKind.override,
          version: resolveMetaOverride(),
        ),
      ] else
        DependencySpec(
          name: 'analyzer',
          kind: DependencyKind.override,
          version: resolveAnalyzerOverride(isFlutter: false),
        ),
    ];
  }

  /// Resolves the core dependency used by live wiring. A published stable
  /// release in the generator's major stays hosted. While a pure-Dart major
  /// is still unpublished, its prerelease generator wires the repository's
  /// `master` so a fresh scaffold can resolve the code it is running.
  ///
  /// Production seam (called from [wire]) that the skew-contract tests also
  /// drive directly with an injected [stableVersionResolver]; not test-only,
  /// so it carries no `@visibleForTesting` annotation.
  static Future<DependencySpec> resolveCoreSpecForWire({
    required bool isFlutter,
    String? generatorVersion,
    Future<String> Function()? stableVersionResolver,
  }) async {
    final runningVersion = generatorVersion ?? version;
    final runningMajor = int.parse(runningVersion.split('.').first);
    final hosted = DependencySpec(
      name: isFlutter ? 'zuraffa_flutter' : 'zuraffa',
      kind: DependencyKind.regular,
      version: consumerCoreConstraintForVersion(runningVersion),
    );
    if (isFlutter || !runningVersion.contains('-')) return hosted;

    try {
      final latest = await (stableVersionResolver ?? latestZuraffaVersion)();
      final latestMajor = int.parse(latest.split('.').first);
      if (latestMajor >= runningMajor) return hosted;
    } catch (_) {
      // Git keeps prerelease scaffolding resolvable instead of guessing a
      // hosted version when the stable-release lookup is unavailable.
    }

    return DependencySpec(
      name: hosted.name,
      kind: hosted.kind,
      version: hosted.version,
      gitUrl: _zuraffaGitUrl,
      gitRef: 'master',
    );
  }

  /// Finds which dependencies from [standardSet] are missing from the given
  /// pubspec.yaml content.
  ///
  /// Pure function — no I/O. Callers can unit-test this directly.
  static List<DependencySpec> findMissing(
    String pubspecContent, {
    required bool isFlutter,
  }) {
    final specs = standardSet(isFlutter: isFlutter);
    final YamlMap pubspec;
    try {
      pubspec = loadYaml(pubspecContent) as YamlMap;
    } catch (_) {
      // Unparseable pubspec → treat everything as missing so wire() reports it.
      return specs;
    }

    final deps = (pubspec['dependencies'] as YamlMap?) ?? YamlMap();
    final devDeps = (pubspec['dev_dependencies'] as YamlMap?) ?? YamlMap();
    final overrides =
        (pubspec['dependency_overrides'] as YamlMap?) ?? YamlMap();

    return specs.where((spec) {
      switch (spec.kind) {
        case DependencyKind.regular:
          return !deps.containsKey(spec.name);
        case DependencyKind.dev:
          return !devDeps.containsKey(spec.name);
        case DependencyKind.override:
          if (!overrides.containsKey(spec.name)) {
            return true; // missing entirely
          }
          // Key exists: check if the value matches the required version.
          final existing = overrides[spec.name];
          final existingStr =
              (existing is String ? existing : existing.toString()).trim();
          final requiredStr = (spec.version ?? '').trim();
          return existingStr != requiredStr; // stale if different
      }
    }).toList();
  }

  /// Detects whether the given pubspec.yaml content declares a Flutter
  /// dependency (`flutter: sdk: flutter`).
  static bool isFlutterProject(String pubspecContent) {
    try {
      final pubspec = loadYaml(pubspecContent) as YamlMap;
      final deps = (pubspec['dependencies'] as YamlMap?) ?? YamlMap();
      return deps.containsKey('flutter');
    } catch (_) {
      return false;
    }
  }

  /// Adds a `dependency_overrides` entry to pubspec.yaml content.
  ///
  /// - If the `dependency_overrides:` section does not exist, it is appended.
  /// - If it exists but [key] is absent, the entry is inserted under it.
  /// - If [key] already exists with the same [value], the content is returned
  ///   unchanged (idempotent). If the existing value differs, it is replaced
  ///   in place.
  ///
  /// Pure function — does not perform I/O.
  static String addOverrideToPubspec(String content, String key, String value) {
    final lines = content.split('\n');
    final overrideRegex = RegExp(r'^dependency_overrides:\s*$');
    final overrideIdx = lines.indexWhere((l) => overrideRegex.hasMatch(l));

    if (overrideIdx == -1) {
      // Append a new dependency_overrides section.
      var result = content;
      if (!result.endsWith('\n')) {
        result = '$result\n';
      }
      // Ensure a blank line separates the new section from the previous one.
      if (!result.endsWith('\n\n')) {
        result = '$result\n';
      }
      // Header is written at column zero; no leading-space workaround needed.
      return '${result}dependency_overrides:\n  $key: $value\n';
    }

    // Walk the existing section looking for the key.
    final keyPrefix = '  $key:';
    for (var i = overrideIdx + 1; i < lines.length; i++) {
      final line = lines[i];
      // A non-indented, non-empty line means we hit the next top-level key.
      if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('\t')) {
        break;
      }
      if (line.startsWith(keyPrefix)) {
        // Key exists: check if the value matches.
        final existingValue = line.substring(keyPrefix.length).trim();
        if (existingValue == value) {
          return content; // already has the correct value
        }
        // Value differs: replace the line.
        lines[i] = '  $key: $value';
        return lines.join('\n');
      }
    }

    // Insert immediately after the `dependency_overrides:` header.
    lines.insert(overrideIdx + 1, '  $key: $value');
    return lines.join('\n');
  }

  /// Wires missing zuraffa dependencies into the pubspec.yaml at [projectRoot].
  ///
  /// Uses `dart pub add` for regular/dev dependencies (preserves pubspec
  /// formatting and runs `pub get` atomically) and direct YAML editing for
  /// `dependency_overrides` entries (which `dart pub add` does not support).
  ///
  /// When [dryRun] is true, reports what would be added without writing.
  static Future<WireResult> wire({
    required bool isFlutter,
    bool dryRun = false,
    String? projectRoot,
  }) async {
    final root = projectRoot ?? Directory.current.path;
    final pubspecFile = File(path.join(root, 'pubspec.yaml'));

    if (!pubspecFile.existsSync()) {
      print('❌ No pubspec.yaml found in $root');
      print(
        '   Run `zfa setup <name>` to create a new app, or cd to a project root.',
      );
      return const WireResult(failed: ['pubspec.yaml not found']);
    }

    final content = pubspecFile.readAsStringSync();
    final baseMissing = findMissing(content, isFlutter: isFlutter);
    // Names already present before wiring — reported as skipped so
    // `WireResult.didNothing` is accurate when everything was already wired.
    final skippedNames = standardSet(
      isFlutter: isFlutter,
    ).where((s) => !baseMissing.contains(s)).map((s) => s.name).toList();

    if (baseMissing.isEmpty) {
      print('✅ All zuraffa dependencies are already present.');
      return WireResult(skipped: skippedNames);
    }

    final coreSpec = await resolveCoreSpecForWire(isFlutter: isFlutter);
    final missing = baseMissing
        .map((spec) => spec.name == coreSpec.name ? coreSpec : spec)
        .toList();

    print(
      '🔧 Wiring ${missing.length} missing dependenc${missing.length == 1 ? 'y' : 'ies'}:',
    );
    for (final spec in missing) {
      print('   • $spec');
    }

    if (dryRun) {
      print(
        '\n🔍 Dry-run: no changes written. Re-run without --dry-run to apply.',
      );
      return WireResult(
        added: missing.map((s) => s.name).toList(),
        dryRun: true,
      );
    }

    final added = <String>[];
    final failed = <String>[];

    // Split: pub-addable (regular + dev) vs override (direct edit).
    final pubAddSpecs = missing
        .where((s) => s.kind != DependencyKind.override)
        .toList();
    final overrideSpecs = missing
        .where((s) => s.kind == DependencyKind.override)
        .toList();

    // --- dependency_overrides via direct pubspec edit ---
    // Written BEFORE `pub add` so the version resolution that command
    // triggers already sees the overrides. In Flutter apps the analyzer +
    // meta overrides are what make the transitive graph resolvable in the
    // first place, so they must be in the pubspec before anything resolves.
    if (overrideSpecs.isNotEmpty) {
      var newContent = pubspecFile.readAsStringSync();
      // Prefer the versions the source package actually declares; fall back to
      // the hardcoded constants when the package isn't resolvable yet.
      final resolved = DependencyWirer.resolvePackageOverrides(
        isFlutter ? 'zuraffa_flutter' : 'zuraffa',
        projectRoot: root,
      );
      for (final spec in overrideSpecs) {
        final version = resolved[spec.name] ?? spec.version ?? '';
        newContent = addOverrideToPubspec(newContent, spec.name, version);
        print('   ✅ Added override:${spec.name}=$version');
      }
      try {
        await pubspecFile.writeAsString(newContent);
        // Record overrides as added only after the write succeeds.
        added.addAll(overrideSpecs.map((s) => s.name));
      } catch (e, st) {
        st.toString();

        print(
          '   ⚠️  Failed to write dependency_overrides to pubspec.yaml: $e',
        );
        failed.addAll(overrideSpecs.map((s) => s.name));
      }
    }

    // --- regular / dev deps via `pub add` ---
    // Flutter projects must use `flutter pub add`/`flutter pub get`: the
    // standalone `dart` executable cannot resolve `sdk: flutter` deps.
    final pubExecutable = isFlutter ? 'flutter' : 'dart';
    for (final spec in pubAddSpecs) {
      final args = buildPubAddArgs(spec);
      try {
        final result = await Process.run(pubExecutable, [
          'pub',
          'add',
          ...args,
        ], workingDirectory: root);
        if (result.exitCode == 0) {
          added.add(spec.name);
          print('   ✅ Added $spec');
        } else {
          final err = result.stderr.toString().trim();
          final out = result.stdout.toString().trim();
          print('   ⚠️  Failed to add $spec: ${err.isNotEmpty ? err : out}');
          failed.add(spec.name);
        }
      } catch (e, st) {
        st.toString();

        print('   ⚠️  Failed to add $spec: $e');
        failed.add(spec.name);
      }
    }

    // --- final re-resolve so the whole graph is consistent ---
    if (overrideSpecs.isNotEmpty) {
      try {
        final getResult = await Process.run(pubExecutable, [
          'pub',
          'get',
        ], workingDirectory: root);
        if (getResult.exitCode != 0) {
          final err = getResult.stderr.toString().trim();
          if (err.isNotEmpty) {
            print(
              '   ⚠️  $pubExecutable pub get reported issues after wiring '
              'overrides ${overrideSpecs.map((s) => '${s.name}=${s.version}').join(', ')}:',
            );
            print('      ${err.split('\n').take(3).join('\n      ')}');
          }
        }
      } catch (e, st) {
        st.toString();

        // Non-fatal: overrides are written; user can resolve later.
        print(
          '   ⚠️  Could not run $pubExecutable pub get after override edit: $e',
        );
      }
    }

    return WireResult(added: added, skipped: skippedNames, failed: failed);
  }

  /// Builds the argument list for `dart pub add` from a [DependencySpec].
  ///
  /// Passes [DependencySpec.version] through (e.g.
  /// `dart pub add foo@^1.2.3`) so the wired entry preserves the required
  /// constraint. Without this, `dart pub add foo` resolves to whatever the
  /// latest non-prerelease happens to be on pub.dev — which can drift past
  /// the analyzer-14 contract the rest of the wired graph assumes (issue
  /// #1277 review: `_buildPubAddArgs` must pass the version through).
  @visibleForTesting
  static List<String> buildPubAddArgs(DependencySpec spec) {
    final args = <String>[];
    final descriptor = spec.version != null && spec.version!.isNotEmpty
        ? '${spec.name}@${spec.version}'
        : spec.name;
    if (spec.kind == DependencyKind.dev) {
      args.add('dev:$descriptor');
    } else {
      args.add(descriptor);
    }
    if (spec.isGit) {
      args.add('--git-url=${spec.gitUrl}');
      if (spec.gitPath != null) {
        args.add('--git-path=${spec.gitPath}');
      }
      if (spec.gitRef != null) {
        args.add('--git-ref=${spec.gitRef}');
      }
    }
    return args;
  }

  /// Resolves the `dependency_overrides` declared by [packageName] from the
  /// resolved package set under [projectRoot] (via
  /// `.dart_tool/package_config.json` → package root → `pubspec.yaml`).
  ///
  /// Returns an empty map when resolution is unavailable — e.g. before
  /// `pub get`, offline, or the package is not yet resolved — so callers fall
  /// back to the hardcoded [analyzerOverrideVersion] /
  /// [flutterAnalyzerOverrideVersion] / [flutterMetaOverrideVersion]
  /// constants. This keeps bootstrapped apps' overrides in sync with the
  /// versions `zuraffa` / `zuraffa_flutter` actually declare, instead of
  /// drifting from hand-maintained literals.
  static Map<String, String> resolvePackageOverrides(
    String packageName, {
    String? projectRoot,
  }) {
    try {
      final root = projectRoot ?? Directory.current.path;
      final configFile = File(
        path.join(root, '.dart_tool', 'package_config.json'),
      );
      if (!configFile.existsSync()) return const {};
      final config = loadYaml(configFile.readAsStringSync()) as YamlMap;
      final packagesNode = config['packages'];
      YamlMap? entry;
      if (packagesNode is YamlMap) {
        // Defensive: some tooling may emit a map keyed by package name.
        entry = packagesNode[packageName] as YamlMap?;
      } else if (packagesNode is YamlList) {
        // The real `.dart_tool/package_config.json` is an array of entries.
        for (final node in packagesNode) {
          final map = node as YamlMap;
          if (map['name'].toString() == packageName) {
            entry = map;
            break;
          }
        }
      }
      if (entry == null) return const {};
      final rootUri = (entry['rootUri'] as String?)?.toString();
      if (rootUri == null) return const {};
      // rootUri is relative to the directory containing package_config.json
      // (i.e. the `.dart_tool` directory), not the project root.
      final configDir = path.join(root, '.dart_tool');
      final pkgRoot = Uri.directory(configDir).resolve(rootUri).toFilePath();
      final pubspecFile = File(path.join(pkgRoot, 'pubspec.yaml'));
      if (!pubspecFile.existsSync()) return const {};
      final pubspec = loadYaml(pubspecFile.readAsStringSync()) as YamlMap;
      final overrides = pubspec['dependency_overrides'] as YamlMap?;
      if (overrides == null) return const {};
      return {
        for (final key in overrides.keys)
          key.toString(): overrides[key].toString(),
      };
    } catch (_) {
      return const {};
    }
  }

  /// The `build.yaml` content that registers the zorphy + json_serializable
  /// builders for the project. Used by `zfa setup` and `zfa init` to ensure
  /// `zfa build` (build_runner) picks up `@Zorphy` annotations.
  ///
  /// Issue #1655: this const is also the PROVENANCE discriminator the static
  /// first-build skip reads. `zfa setup`, `zfa init`, and the `zfa build`
  /// guard (`BuildYamlGuard.scaffold`) all write THIS value byte-for-byte, so
  /// `BuildRelevance._staticFirstBuildSkipNote` treats a build.yaml whose
  /// content equals it as setup-generated and UNMODIFIED — marker-bearing
  /// (the `# zfa:generated` header) and non-discriminating on a fresh app
  /// with nothing builder-facing. Any other content (user-authored,
  /// user-edited, or an older CLI's template) is user-owned and still forces
  /// the first build. The header is therefore load-bearing documentation:
  /// edit it, or anything else in the file, and you own the file again.
  static const buildYamlContent = '''
# zfa:generated — written by `zfa setup`/`zfa init` (issue #1655). While
# UNMODIFIED this registration is not treated as user-authored builder
# configuration by the first-build skip; edit this file (any change) and the
# first build runs again.
targets:
  \$default:
    builders:
      zorphy:zorphy:
        enabled: true
        generate_for:
          - lib/src/**
          - test/**
      json_serializable:
        enabled: true
        generate_for:
          - lib/src/**
          - test/**
        options:
          explicit_to_json: false
          include_if_null: false
          generic_argument_factories: true
      source_gen:combining_builder:
        enabled: true
''';

  /// Standard domain/data directory structure created by `zfa setup` and
  /// `zfa init` so the generated code has a home.
  static const standardDirs = <String>[
    'lib/src/domain/entities',
    'lib/src/domain/repositories',
    'lib/src/domain/usecases',
    'lib/src/data/datasources',
    'lib/src/data/repositories',
  ];

  /// Ensures `build.yaml` and the standard domain/data directories exist in
  /// [projectRoot]. Skips entries that already exist. When [dryRun] is true,
  /// reports what would be created without writing.
  static Future<void> ensureProjectStructure({
    String? projectRoot,
    bool dryRun = false,
  }) async {
    final root = projectRoot ?? Directory.current.path;

    // build.yaml
    final buildYaml = File(path.join(root, 'build.yaml'));
    if (!buildYaml.existsSync()) {
      if (dryRun) {
        print('   Would create: ${path.join(root, 'build.yaml')}');
      } else {
        await buildYaml.writeAsString(buildYamlContent);
        print('   Created: build.yaml');
      }
    }

    // Domain/data directories
    for (final dir in standardDirs) {
      final full = path.join(root, dir);
      if (!Directory(full).existsSync()) {
        if (dryRun) {
          print('   Would create: $full');
        } else {
          await Directory(full).create(recursive: true);
        }
      }
    }
  }
}
