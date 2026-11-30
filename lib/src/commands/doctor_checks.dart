/// Named environment checks for `zfa doctor` (issue #793).
///
/// `DoctorCommand` historically reported tooling versions and v5 migration
/// readiness, but every environment failure mode the command-matrix
/// healthcheck hit required a human who already knew the remedy. This module
/// turns those failure modes into named, fixable checks:
///
/// - `deps`           — TDD dev-deps present (mocktail/coverage/mutation_test)
///                      + zuraffa pin vs CLI version (warn-only)
/// - `generated-imports` — package imports under lib/ + test/ that the
///                      pubspec doesn't declare (issue #1190); offers the
///                      exact `pub add` one-liner and heals it under --fix
/// - `artifacts`      — build_runner partial outputs (entity source without
///                      generated part)
/// - `baseline-cache` — `specs/*/tdd/run-baseline.json` readable, schema-valid,
///                      fresh (mirrors `RunBaselineCache`'s fail-safe nulls but
///                      reports WHY instead of silently falling back)
/// - `config`         — `.zfa.json` parses + plugin keys are known
/// - `profile`        — TDD project has `.specify/memory/tdd-profile.md`
/// - `binary-staleness` — installed `zfa` binary's build commit (recorded
///                      by `scripts/rebuild.sh`) matches the enclosing
///                      zuraffa checkout's HEAD (issue #1184; warn-only)
///
/// Fixes are mechanical and idempotent: `dart pub add` for missing dev-deps,
/// build_runner for stale artifacts, deletion for corrupt/stale baseline
/// caches, in-process `tdd init` for a missing profile. Process spawning is
/// injectable via [ZfaProcessRunner] so tests stay hermetic.
///
/// Exit contract (issue #793 AC): exit 0 iff every executed check is ok
/// (pass/fixed/warn/skipped), otherwise 1 — evaluated after the fix pass.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../config/zfa_config.dart';
import '../cli/binary_staleness.dart';
import '../core/dependencies/generated_import_scanner.dart';
import '../utils/zorphy_annotations.dart';
import '../plugins/tdd/tdd_plugin.dart';
import '../proof/boundary_hygiene_auditor.dart';
import '../skew/skew_contract.dart';
import '../version.dart';
import 'tdd_command.dart';

/// The remedy for every artifacts finding: rebuild the generated outputs.
const String kArtifactsFix =
    'dart run build_runner build --delete-conflicting-outputs';

/// Status of a single named doctor check.
enum DoctorCheckStatus { pass, fail, fixed, warn, skipped }

/// The verdict of one named doctor check.
class DoctorCheckResult {
  const DoctorCheckResult({
    required this.id,
    required this.status,
    required this.detail,
    this.suggestedFix,
    this.fixedItems = const [],
  });

  final String id;
  final DoctorCheckStatus status;
  final String detail;

  /// The exact command that heals this failure, when one exists.
  final String? suggestedFix;

  /// Items (files installed/deleted, profile paths) changed by `--fix`.
  final List<String> fixedItems;

  /// A failed check is the only non-ok outcome: `warn` degrades honestly
  /// without failing CI, `skipped` means not applicable.
  bool get ok => status != DoctorCheckStatus.fail;

  Map<String, dynamic> toJson() => {
    'id': id,
    'status': status.name,
    'detail': detail,
    if (suggestedFix != null) 'suggested_fix': suggestedFix,
    'fixed_items': fixedItems,
  };

  @override
  String toString() => 'DoctorCheckResult(${toJson()})';
}

/// Signature for the process spawner used by the mechanical fixes.
/// Injectable so tests can record invocations without side effects.
typedef ZfaProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> args);

/// Runs the six named environment checks against a project root.
class DoctorChecksRunner {
  DoctorChecksRunner({
    ZfaProcessRunner? processRunner,
    String? projectDir,
    String? binaryDir,
  }) : _processRunner = processRunner ?? _defaultProcessRunner,
       _projectDir = projectDir,
       _binaryDir = binaryDir;

  final ZfaProcessRunner _processRunner;
  final String? _projectDir;

  /// Test seam: simulates "the process IS an installed binary in this
  /// directory"; null derives from the running executable (source runs
  /// under the Dart VM resolve to nothing — see `BinaryStaleness`).
  final String? _binaryDir;

  /// Dev-deps the TDD loop needs after a fresh clone (issue #793).
  static const requiredDevDeps = {'mocktail', 'coverage', 'mutation_test'};

  /// Fallback spawner with a generous timeout for build_runner.
  static Future<ProcessResult> _defaultProcessRunner(
    String executable,
    List<String> args,
  ) async {
    return Process.run(executable, args).timeout(const Duration(minutes: 10));
  }

  String get _root => _projectDir ?? Directory.current.path;

  /// Execute all named checks in report order. When [fix] is true, mechanical
  /// failures are healed in place; the returned verdicts reflect the state
  /// AFTER healing (fixed or honestly still failing).
  Future<List<DoctorCheckResult>> runAll({required bool fix}) async => [
    await _checkDeps(fix: fix),
    await _checkGeneratedImports(fix: fix),
    await _checkArtifacts(fix: fix),
    await _checkBaselineCache(fix: fix),
    await _checkConfig(fix: fix),
    await _checkProfile(fix: fix),
    await _checkRuntimeSkew(),
    await _checkBinaryStaleness(),
    _checkBoundaryHygiene(),
  ];

  DoctorCheckResult _pass(String id, String detail) =>
      DoctorCheckResult(id: id, status: DoctorCheckStatus.pass, detail: detail);

  DoctorCheckResult _fail(String id, String detail, String? suggestedFix) =>
      DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.fail,
        detail: detail,
        suggestedFix: suggestedFix,
      );

  // ---------------------------------------------------------------------------
  // deps
  // ---------------------------------------------------------------------------

  Future<DoctorCheckResult> _checkDeps({required bool fix}) async {
    const id = 'deps';
    final pubspecFile = File(p.join(_root, 'pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.skipped,
        detail: 'no pubspec.yaml (not a Dart project)',
      );
    }

    YamlMap doc;
    try {
      doc = loadYaml(pubspecFile.readAsStringSync()) as YamlMap;
    } catch (e, st) {
      st.toString();

      return _fail(
        id,
        'pubspec.yaml unreadable: $e',
        'fix pubspec.yaml syntax',
      );
    }
    final devDeps = (doc['dev_dependencies'] as YamlMap?) ?? YamlMap();
    final present = devDeps.keys.map((k) => k.toString()).toSet();
    final missing = requiredDevDeps.difference(present).toList()..sort();

    // zuraffa pin vs CLI version — warn-only per FR-2.
    String? pinWarn;
    final pin = (doc['dependencies'] as YamlMap?)?['zuraffa'];
    if (pin is String) {
      final pinnedMajor = int.tryParse(
        RegExp(r'\d+').firstMatch(pin)?.group(0) ?? '',
      );
      final cliMajor = int.tryParse(version.split('.').first);
      if (pinnedMajor != null && cliMajor != null && pinnedMajor < cliMajor) {
        pinWarn = 'zuraffa pin $pin is behind CLI v$version';
      }
    }

    final isTddProject =
        Directory(p.join(_root, 'specs')).existsSync() ||
        Directory(p.join(_root, '.specify')).existsSync();

    if (!isTddProject && missing.isEmpty) {
      return pinWarn == null
          ? DoctorCheckResult(
              id: id,
              status: DoctorCheckStatus.skipped,
              detail: 'not a TDD project — dev-deps check not applicable',
            )
          : DoctorCheckResult(
              id: id,
              status: DoctorCheckStatus.warn,
              detail: pinWarn,
            );
    }

    if (missing.isEmpty) {
      return pinWarn == null
          ? _pass(id, 'TDD dev-deps present')
          : DoctorCheckResult(
              id: id,
              status: DoctorCheckStatus.warn,
              detail: pinWarn,
            );
    }

    final detail =
        'missing dev-deps: ${missing.join(', ')}'
        '${pinWarn == null ? '' : '; $pinWarn'}';
    final suggested = 'dart pub add ${missing.map((d) => 'dev:$d').join(' ')}';

    if (fix) {
      final result = await _processRunner('dart', [
        'pub',
        'add',
        ...missing.map((d) => 'dev:$d'),
      ]);
      if (result.exitCode == 0) {
        return DoctorCheckResult(
          id: id,
          status: DoctorCheckStatus.fixed,
          detail: 'installed ${missing.join(', ')}',
          suggestedFix: suggested,
          fixedItems: missing,
        );
      }
      return _fail(
        id,
        '$detail (pub add failed with exit ${result.exitCode})',
        suggested,
      );
    }
    return _fail(id, detail, suggested);
  }

  // ---------------------------------------------------------------------------
  // generated-imports (issue #1190)
  // ---------------------------------------------------------------------------

  /// Issue #1190: generated code imports packages the target's pubspec
  /// doesn't declare — the analyzer surfaces that as noisy
  /// `depend_on_referenced_packages` infos and strict CI fails. This check
  /// scans `lib/` + `test/` for `package:` imports and diffs them against
  /// the pubspec declarations; the remedy is the exact `pub add` one-liner
  /// (run under --fix via the injectable process runner, hermetic in tests).
  Future<DoctorCheckResult> _checkGeneratedImports({required bool fix}) async {
    const id = 'generated-imports';
    final pubspecFile = File(p.join(_root, 'pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.skipped,
        detail: 'no pubspec.yaml (not a Dart project)',
      );
    }

    final gap = GeneratedImportScanner.scanProject(projectRoot: _root);
    if (gap == null) {
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.skipped,
        detail: 'pubspec.yaml unreadable (not diffable)',
      );
    }
    if (gap.importedPackages.isEmpty) {
      return _pass(id, 'no package imports under lib/ or test/');
    }
    if (!gap.hasMissing) {
      return _pass(
        id,
        'all ${gap.importedPackages.length} imported package(s) declared '
        'in pubspec.yaml',
      );
    }

    final detail =
        'generated code imports ${gap.missing.length} package(s) '
        'pubspec.yaml doesn\'t declare: ${gap.missing.join(', ')}';
    final oneLiner = gap.pubAddOneLiner;
    // SDK-provided packages (flutter, flutter_test, ...) cannot be pub
    // added — they need an `sdk: flutter` declaration instead.
    final sdkNote = gap.sdkMissingPackages.isEmpty
        ? null
        : 'declare ${gap.sdkMissingPackages.join(', ')} with '
              '`sdk: flutter` in pubspec.yaml';
    final suggested = oneLiner ?? sdkNote;

    if (fix && oneLiner != null) {
      final exe = gap.isFlutterProject ? 'flutter' : 'dart';
      final result = await _processRunner(exe, [
        'pub',
        'add',
        ...gap.pubAddPackages,
      ]);
      if (result.exitCode == 0) {
        return DoctorCheckResult(
          id: id,
          status: DoctorCheckStatus.fixed,
          detail:
              'pub add installed '
              '${gap.pubAddPackages.join(', ')}'
              '${sdkNote == null ? '' : '; $sdkNote'}',
          suggestedFix: suggested,
          fixedItems: gap.pubAddPackages,
        );
      }
      return _fail(
        id,
        '$detail (pub add failed with exit ${result.exitCode})',
        suggested,
      );
    }
    return _fail(id, detail, suggested);
  }

  // ---------------------------------------------------------------------------
  // artifacts
  // ---------------------------------------------------------------------------

  Future<DoctorCheckResult> _checkArtifacts({required bool fix}) async {
    const id = 'artifacts';
    final entitiesDir = Directory(p.join(_root, 'lib/src/domain/entities'));
    if (!entitiesDir.existsSync()) return _pass(id, 'no entities directory');

    String? findings;
    for (final entity in _entitySources(entitiesDir)) {
      final missing = _missingGeneratedArtifacts(entity);
      if (missing.isEmpty) continue;
      final rel = p.relative(entity.path, from: _root);
      findings = findings == null
          ? '$rel missing ${missing.join(' and ')}'
          : '$findings; $rel missing ${missing.join(' and ')}';
    }

    if (findings == null) return _pass(id, 'all entity artifacts present');

    if (fix) {
      final result = await _processRunner('dart', [
        'run',
        'build_runner',
        'build',
        '--delete-conflicting-outputs',
      ]);
      final stillMissing = _entitySources(
        entitiesDir,
      ).any((entity) => _missingGeneratedArtifacts(entity).isNotEmpty);
      if (result.exitCode == 0 && !stillMissing) {
        return DoctorCheckResult(
          id: id,
          status: DoctorCheckStatus.fixed,
          detail: 'regenerated entity artifacts',
          suggestedFix: kArtifactsFix,
          fixedItems: const [kArtifactsFix],
        );
      }
      return _fail(
        id,
        '$findings (build_runner exited ${result.exitCode})',
        kArtifactsFix,
      );
    }
    return _fail(id, findings, kArtifactsFix);
  }

  /// The generated artifacts [entity] declares but that are absent:
  /// build_runner's shared part for a zorphy-annotated source, and the
  /// `.g.dart` a source declares with a `part` directive.
  ///
  /// A source with no zorphy archetype declares no shared part and owes
  /// nothing — the v3 builder only contributes to annotated libraries, so
  /// demanding a sibling of a plain class would be a false positive.
  List<String> _missingGeneratedArtifacts(File entity) {
    String src;
    try {
      src = entity.readAsStringSync();
    } catch (_) {
      return const [];
    }
    final missing = <String>[];
    final rel = p.relative(entity.path, from: _root).replaceAll(r'\', '/');
    final declaredParts = _declaredPartUris(src);
    if (declaresZorphyArchetype(src)) {
      final part = sharedPartPath(rel);
      if (!File(p.join(_root, part)).existsSync()) missing.add(part);
    }
    for (final uri in declaredParts) {
      if (uri.endsWith('.g.dart') &&
          !File(p.join(p.dirname(entity.path), uri)).existsSync()) {
        missing.add(uri);
      }
    }
    return missing;
  }

  /// Every `part '<uri>';` a source declares. Line comments are stripped
  /// first so a commented-out directive is not taken as a declaration.
  static List<String> _declaredPartUris(String src) => RegExp(
    r"^\s*part\s+'([^']+)'\s*;",
    multiLine: true,
  ).allMatches(stripComments(src)).map((m) => m.group(1)!).toList();

  /// Every hand-written entity source under [entitiesDir]: `.dart` files
  /// that are not a generator's output (a `.g.dart` / `.freezed.dart`
  /// sibling, or build_runner's `_br_/` shared parts).
  List<File> _entitySources(Directory entitiesDir) {
    final generatedSuffixes = ['.g.dart', '.freezed.dart'];
    return entitiesDir
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where(
          (f) =>
              !generatedSuffixes.any((s) => p.basename(f.path).endsWith(s)) &&
              !p.split(p.relative(f.path, from: _root)).contains('_br_'),
        )
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
  }

  // ---------------------------------------------------------------------------
  // baseline-cache
  // ---------------------------------------------------------------------------

  Future<DoctorCheckResult> _checkBaselineCache({required bool fix}) async {
    const id = 'baseline-cache';
    final specsDir = Directory(p.join(_root, 'specs'));
    if (!specsDir.existsSync()) {
      return _pass(id, 'no cached baselines present');
    }

    final problems = <String>[];
    final victims = <String>[];
    for (final featureDir
        in specsDir.listSync(followLinks: false).whereType<Directory>()) {
      final cacheFile = File(
        p.join(featureDir.path, 'tdd', 'run-baseline.json'),
      );
      if (!cacheFile.existsSync()) continue;
      final why = _diagnoseBaselineCache(cacheFile);
      if (why != null) {
        problems.add('${p.relative(cacheFile.path, from: _root)}: $why');
        victims.add(cacheFile.path);
      }
    }

    if (problems.isEmpty) {
      return _pass(
        id,
        victims.isEmpty
            ? 'no cached baselines present'
            : 'baseline caches readable and fresh',
      );
    }

    final detail = problems.join('; ');
    final suggested = victims.map((v) => 'rm $v').join(' && ');

    if (fix) {
      for (final victim in victims) {
        try {
          File(victim).deleteSync();
        } catch (e, st) {
          st.toString();

          return _fail(id, '$detail (could not delete cache: $e)', suggested);
        }
      }
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.fixed,
        detail:
            'invalidated ${victims.length} corrupt/stale baseline cache(s) '
            '(next tdd run re-captures live)',
        suggestedFix: suggested,
        fixedItems: victims,
      );
    }
    return _fail(id, detail, suggested);
  }

  /// Mirrors `RunBaselineCache.read`'s fail-safe null but reports WHY the
  /// cache would be rejected (issue #793: "expose WHY it returned null").
  /// Returns null when the cache is usable and fresh.
  String? _diagnoseBaselineCache(File cacheFile) {
    String raw;
    try {
      raw = cacheFile.readAsStringSync();
    } catch (e, st) {
      st.toString();

      return 'unreadable: $e';
    }
    Object? json;
    try {
      json = jsonDecode(raw);
    } catch (_) {
      return 'invalid JSON';
    }
    if (json is! Map) return 'not a JSON object';
    if (json['command'] is! String) return 'missing/invalid field: command';
    if (json['exitCode'] is! int) return 'missing/invalid field: exitCode';
    if (json['failedTests'] is! List) {
      return 'missing/invalid field: failedTests';
    }
    final capturedAt = json['capturedAt'];
    if (capturedAt is! String) return 'missing/invalid field: capturedAt';
    if (json['parseable'] is! bool) return 'missing/invalid field: parseable';

    DateTime captured;
    try {
      captured = DateTime.parse(capturedAt);
    } catch (_) {
      return 'unparseable capturedAt: $capturedAt';
    }

    final testDir = Directory(p.join(_root, 'test'));
    if (testDir.existsSync()) {
      DateTime? newest;
      for (final entity in testDir.listSync(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final modified = entity.lastModifiedSync();
        if (newest == null || modified.isAfter(newest)) newest = modified;
      }
      if (newest != null && newest.isAfter(captured)) {
        return 'stale (test/ changed at ${newest.toIso8601String()} after '
            'capture at $capturedAt)';
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // config
  // ---------------------------------------------------------------------------

  Future<DoctorCheckResult> _checkConfig({required bool fix}) async {
    const id = 'config';
    final configFile = File(p.join(_root, '.zfa.json'));
    if (!configFile.existsSync()) return _pass(id, 'no .zfa.json (optional)');

    Object? json;
    try {
      json = jsonDecode(configFile.readAsStringSync());
    } catch (_) {
      return _fail(id, 'malformed JSON in .zfa.json', 'zfa config init');
    }
    if (json is! Map) {
      return _fail(
        id,
        '.zfa.json must contain a JSON object',
        'zfa config init',
      );
    }

    final plugins = json['plugins'];
    if (plugins is Map) {
      final unknown =
          plugins.keys
              .map((k) => k.toString())
              .where(
                (k) =>
                    k != 'defaults' && !ZfaConfig.builtinPluginIds.contains(k),
              )
              .toList()
            ..sort();
      if (unknown.isNotEmpty) {
        return DoctorCheckResult(
          id: id,
          status: DoctorCheckStatus.warn,
          detail: 'unknown plugin registration(s): ${unknown.join(', ')}',
        );
      }
    }
    return _pass(id, '.zfa.json valid');
  }

  // ---------------------------------------------------------------------------
  // profile
  // ---------------------------------------------------------------------------

  Future<DoctorCheckResult> _checkProfile({required bool fix}) async {
    const id = 'profile';
    if (!Directory(p.join(_root, 'specs')).existsSync()) {
      return _pass(id, 'not a TDD project');
    }
    final profileFile = File(
      p.join(_root, '.specify', 'memory', 'tdd-profile.md'),
    );
    if (profileFile.existsSync()) return _pass(id, 'tdd profile present');

    const suggested = 'zfa tdd init';
    if (fix) {
      try {
        final healer = CommandRunner<void>('zfa', 'doctor profile heal')
          ..addCommand(TddCommand(TddPlugin()));
        await healer.run(['tdd', 'init', '--project', _root]);
      } catch (e, st) {
        st.toString();

        return _fail(
          id,
          'missing .specify/memory/tdd-profile.md (tdd init failed: $e)',
          suggested,
        );
      }
      if (profileFile.existsSync()) {
        return DoctorCheckResult(
          id: id,
          status: DoctorCheckStatus.fixed,
          detail: 'regenerated .specify/memory/tdd-profile.md via tdd init',
          suggestedFix: suggested,
          fixedItems: ['.specify/memory/tdd-profile.md'],
        );
      }
      return _fail(
        id,
        'missing .specify/memory/tdd-profile.md '
        '(tdd init did not create it)',
        suggested,
      );
    }
    return _fail(id, 'missing .specify/memory/tdd-profile.md', suggested);
  }

  // ---------------------------------------------------------------------------
  // runtime-skew (issue #1197)
  // ---------------------------------------------------------------------------

  /// The generator/runtime version-skew triangle (issue #1197, feeding
  /// #1184's staleness check): target pubspec pin vs installed core
  /// (what the package config resolves to) vs the running generator.
  /// Also enforces the floors stamped into generation receipts
  /// (`min_core_version`): a receipt generated against a newer core
  /// than the installed one is a diagnosed downgrade, not a mystery.
  Future<DoctorCheckResult> _checkRuntimeSkew() async {
    const id = 'runtime-skew';
    final pubspecFile = File(p.join(_root, 'pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.skipped,
        detail: 'no pubspec.yaml (not a Dart project)',
      );
    }

    String? pin;
    try {
      final doc = loadYaml(pubspecFile.readAsStringSync()) as YamlMap;
      final pinValue = (doc['dependencies'] as YamlMap?)?['zuraffa'];
      if (pinValue is String) pin = pinValue;
    } catch (_) {
      // The deps check already reports pubspec problems — stay silent.
    }

    final core = SkewContract.resolveCore(_root);
    if (core == null) {
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.warn,
        detail:
            'installed zuraffa core not resolved (no pub get?); skew vs '
            'generator v$version unknown — pin: ${pin ?? 'none'}',
        suggestedFix: 'dart pub get',
      );
    }

    final notes = <String>[
      'generator v$version | installed core v${core.version ?? 'unknown'}'
          '${core.fromPackageConfig ? '' : ' (generator checkout)'}'
          ' | pin: ${pin ?? 'none'}',
    ];

    // The major floor: a core from another major cannot carry what this
    // generator emits — the same verdict `zfa make` refuses on.
    if (!SkewContract.supports(core)) {
      return _fail(
        id,
        '${notes.single}; installed core v${core.version} is not a '
        '$generatorMajor.x core, and generator v$version emits the '
        '$generatorMajor.x API, so generated artifacts will not resolve',
        coreRepinPrescription,
      );
    }

    // Advisory triangle drift (warn-only — availability is enforced at
    // the emission sites and via receipt floors below).
    var warn = false;
    if (pin != null) {
      final pinMajor = int.tryParse(
        RegExp(r'\d+').firstMatch(pin)?.group(0) ?? '',
      );
      final cliMajor = int.tryParse(version.split('.').first);
      if (pinMajor != null && cliMajor != null && pinMajor < cliMajor) {
        notes.add('pubspec pin $pin is behind CLI v$version');
        warn = true;
      }
      // Installed vs pin: a stale `pub upgrade` (the #1184 staleness
      // case) leaves the package config behind the declared pin.
      final pinMin = _pinMinVersion(pin);
      if (pinMin != null &&
          core.version != null &&
          compareVersions(core.version!, pinMin) < 0) {
        notes.add('installed core v${core.version} is older than the pin $pin');
        warn = true;
      }
      if (core.version != null &&
          compareVersions(core.version!, supportedCoreFloor) < 0) {
        notes.add(
          'installed core v${core.version} predates the supported floor '
          'v$supportedCoreFloor',
        );
        warn = true;
      }
    }

    // Receipt floors: a generation stamped against a newer core than
    // the installed one is a real skew (the #1197 downgrade case).
    final receiptViolations = _receiptFloorViolations(core);
    if (receiptViolations.isNotEmpty) {
      notes.addAll(receiptViolations);
      return _fail(id, notes.join('; '), 'dart pub upgrade zuraffa');
    }

    if (warn) {
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.warn,
        detail: notes.join('; '),
        suggestedFix: 'dart pub upgrade zuraffa',
      );
    }
    return _pass(id, notes.single);
  }

  /// Strips the constraint characters off a pubspec version pin
  /// (`^6.1.0`, `>=6.0.0 <7.0.0` → first bare version) and returns it,
  /// or null when the pin carries no parseable version ('any').
  String? _pinMinVersion(String pin) {
    final cleaned = pin.replaceAll(RegExp(r'[\^~><=\[\]]'), '').trim();
    for (final token in cleaned.split(RegExp(r'\s+'))) {
      if (token.isEmpty) continue;
      if (RegExp(r'^\d+(\.\d+){0,2}$').hasMatch(token)) return token;
      return null;
    }
    return null;
  }

  /// Scans `.zfa/receipts/**` for stamps the installed core no longer
  /// satisfies. Returns human-readable violation lines (empty = ok).
  List<String> _receiptFloorViolations(InstalledCore core) {
    final violations = <String>[];
    final receiptsDir = Directory(p.join(_root, '.zfa', 'receipts'));
    if (!receiptsDir.existsSync()) return violations;
    final files =
        receiptsDir
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((f) => f.path.endsWith('.json'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      Object? json;
      try {
        json = jsonDecode(file.readAsStringSync());
      } catch (_) {
        continue; // unreadable receipts are not a skew problem
      }
      if (json is! Map) continue;
      final floor = json['min_core_version'];
      if (floor is! String) continue;
      final installed = core.version;
      if (installed == null) continue; // advisory only when unknown
      if (compareVersions(installed, floor) < 0) {
        violations.add(
          '${p.relative(file.path, from: _root)}: min_core_version $floor '
          'exceeds installed core v$installed (receipt generated against '
          'a newer core — generated artifacts may not resolve)',
        );
      }
    }
    return violations;
  }

  // ---------------------------------------------------------------------------
  // binary-staleness (issue #1184)
  // ---------------------------------------------------------------------------

  /// Issue #1184: `~/.local/bin/zfa` is a compiled snapshot; when the
  /// operator runs it inside a zuraffa checkout whose HEAD differs from the
  /// commit recorded at build time (`scripts/rebuild.sh` writes
  /// `zfa.build_commit` next to the binary), it silently runs stale code.
  ///
  /// WARN, not FAIL: the binary still executes, and failing would flip
  /// doctor's exit contract for every stale-install workflow. Every
  /// unknowable input (source run, no marker, no zuraffa checkout, no git
  /// HEAD) is a SKIP, never a false alarm.
  Future<DoctorCheckResult> _checkBinaryStaleness() async {
    const id = 'binary-staleness';
    final result = await BinaryStaleness(
      binaryDir: _binaryDir,
    ).probeDetailed(cwd: _root);

    if (result.isSkipped) {
      return DoctorCheckResult(
        id: id,
        status: DoctorCheckStatus.skipped,
        detail: _skipDetail(result.skipReason!),
      );
    }

    final report = result.report!;
    if (!report.isStale) {
      return _pass(
        id,
        'installed zfa matches this checkout '
        '(${BinaryStaleness.shortCommit(report.buildCommit)})',
      );
    }
    return DoctorCheckResult(
      id: id,
      status: DoctorCheckStatus.warn,
      detail:
          'installed zfa (${BinaryStaleness.shortCommit(report.buildCommit)}) '
          'is older than this checkout '
          '(${BinaryStaleness.shortCommit(report.checkoutHead)})',
      suggestedFix: 'scripts/rebuild.sh',
    );
  }

  // ---------------------------------------------------------------------------
  // boundary-hygiene (issue #2166)
  // ---------------------------------------------------------------------------

  /// Issue #2166 (ZFA-018): surfaces misplaced `.fromWire` /
  /// `.fromTrusted` calls and behavioral bool flags missing
  /// `@ZorphyDomainBool()` through `zfa doctor`, prescribing
  /// `zfa proof chain` as the remedy.
  DoctorCheckResult _checkBoundaryHygiene() {
    const id = 'boundary-hygiene';
    final report = BoundaryHygieneAuditor(projectRoot: _root).audit();
    if (report.ok && report.unreadable.isEmpty) {
      return _pass(id, 'no boundary, trust-ingress, or bool-flag violations');
    }
    final parts = report.findings
        .take(5)
        .map((f) => '${f.check.category} at ${f.file}:${f.line}')
        .join('; ');
    final detail = report.findings.isEmpty
        ? 'unreadable paths: ${report.unreadable.join(', ')}'
        : '$parts'
              '${report.findings.length > 5 ? ' (+${report.findings.length - 5} more)' : ''}';
    return _fail(id, detail, 'zfa proof chain');
  }

  String _skipDetail(StalenessSkipReason reason) => switch (reason) {
    StalenessSkipReason.sourceRun =>
      'no installed binary (running from source — nothing to '
          'staleness-check)',
    StalenessSkipReason.noMarker =>
      'no $zfaBuildCommitMarker marker next to the installed '
          'binary — rebuild once via scripts/rebuild.sh to enable '
          'staleness checks',
    StalenessSkipReason.noCheckout =>
      'not inside a zuraffa checkout — staleness not applicable',
    StalenessSkipReason.noHead =>
      'cannot resolve git HEAD for the zuraffa checkout',
  };
}

/// The `--format json` verdict object for the named environment checks:
/// `{"schema":"doctor.v1","checks":[...],"ok":<bool>}` (issue #793, per #778).
Map<String, dynamic> doctorChecksJson(List<DoctorCheckResult> results) => {
  'schema': 'doctor.v1',
  'checks': results.map((r) => r.toJson()).toList(),
  'ok': results.every((r) => r.ok),
};
