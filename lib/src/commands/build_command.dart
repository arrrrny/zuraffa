import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'build_slang_stage.dart';
import 'build_yaml_guard.dart';
import '../core/ast/file_parser.dart';
import '../core/dependencies/builder_dependency_preflight.dart';
import '../core/generation/tracked_generated_output_guard.dart';
import '../core/generator_options.dart';
import '../core/project/project_root.dart';
import '../dda/plugins/route/route_build_stage.dart';
import '../feature_flags/feature_flag_config.dart';
import '../feature_flags/registry_emitter.dart';
import '../models/generator_config.dart';
import '../plugins/cache/builders/cache_builder.dart';
import '../utils/zorphy_annotations.dart';

class BuildCommand extends Command {
  final FileParser _fileParser = const FileParser();

  @override
  final String name = 'build';

  @override
  final String description =
      'Run zuraffa_build to generate code from annotations (calls build_runner)';

  BuildCommand() {
    argParser.addFlag(
      'clean',
      abbr: 'c',
      help: 'Delete the build cache before building (fixes stale cache errors)',
      negatable: false,
    );
    argParser.addOption(
      'flavor',
      help:
          'Build a named flavor (spec 030): resolves the features:/'
          'flavors: sections of .zfa.json into this build\'s feature-set — '
          'disabled features generate nothing and the generated '
          'FeatureFlags registry reflects the flavor.',
    );
    argParser.addFlag(
      'dry-run',
      negatable: false,
      help: 'Preview what would change without writing files',
    );
    argParser.addFlag(
      'check',
      negatable: false,
      help:
          'Regenerate and fail when git-tracked generated outputs change '
          '(publish freshness gate for issue #2351).',
    );
    argParser.addFlag(
      'force',
      negatable: false,
      help: 'Bypass AST merge and regenerate all files from scratch',
    );
    argParser.addFlag(
      'analyze',
      abbr: 'a',
      help:
          'Run `dart analyze` after build and fail on errors '
          '(default: on; use --no-analyze to skip). Catches non-compiling '
          'generated code immediately (issue #395).',
      defaultsTo: true,
    );
    argParser.addFlag(
      'dda-routes',
      help:
          'Run the DDA @Route stage: scan @Route/@ZfaRoute annotations and '
          'compile lib/src/routing/zfa_router.g.dart (spec 033, issue #187). '
          'Validation errors fail the build.',
      defaultsTo: true,
    );
    argParser.addFlag(
      'dda-routes-only',
      negatable: false,
      help:
          'Run ONLY the DDA @Route stage — skip build_runner and the '
          'post-build verifiers entirely.',
    );
  }

  @override
  Future<void> run() async {
    final entityCount = await countEntities();
    final dartFileCount = await countDartFiles();
    final clean = argResults!['clean'] as bool;
    final dryRun = argResults!['dry-run'] as bool;
    final check = argResults!['check'] as bool;
    final force = argResults!['force'] as bool;
    final analyze = argResults!['analyze'] as bool;
    final ddaRoutes = argResults!['dda-routes'] as bool;
    final ddaRoutesOnly = argResults!['dda-routes-only'] as bool;

    // ── Spec 030 (FR-003): per-flavor builds. Resolve + validate the
    // feature-set BEFORE any stage runs so a bad config fails fast.
    final flavor = argResults?['flavor'] as String?;
    final ResolvedFeatureSet? featureSet = await _resolveFeatureSet(flavor);
    if (flavor != null && featureSet == null) {
      // _resolveFeatureSet already printed the reason (unknown flavor,
      // no features section, or invalid config) and exited non-zero.
      return;
    }

    // Issue #2351 (review): the publish-freshness baseline is captured BEFORE
    // any generating stage — the DDA route stage and emitFeatureFlagsRegistry
    // both rewrite git-tracked generated files (e.g. feature_flags.g.dart), so
    // a snapshot taken after them would compare a regenerated file against
    // itself and pass while leaving that tracked file changed. The spec-1540
    // recovery snapshot (trackedSnapshot) keeps its own, later boundary below.
    final trackedGuard = TrackedGeneratedOutputGuard(
      projectRoot: ProjectRoot.safeCurrentPath(),
    );
    final freshnessSnapshot = dryRun
        ? TrackedGeneratedSnapshot.disabled
        : await trackedGuard.capture();

    // ── DDA @Route stage (spec 033 / issue #187) ──
    // Runs FIRST so route misconfigurations fail fast, before any
    // expensive build_runner work.
    if (ddaRoutesOnly) {
      if (ddaRoutes) {
        final result = await runDdaRouteStage(
          dryRun: dryRun,
          featureSet: featureSet,
        );
        if (!result.success) {
          exit(1);
        }
        if (!dryRun) {
          await emitFeatureFlagsRegistry(featureSet, flavorName: flavor);
        }
        print('✅ DDA route stage completed');
      } else {
        print('⏭  DDA route stage disabled (--no-dda-routes) — nothing to do.');
      }
      return;
    }
    if (ddaRoutes) {
      final result = await runDdaRouteStage(
        dryRun: dryRun,
        featureSet: featureSet,
      );
      if (!result.success) {
        exit(1);
      }
    }
    if (!dryRun) {
      await emitFeatureFlagsRegistry(featureSet, flavorName: flavor);
    }

    if (clean) {
      await _cleanBuildCache();
    }

    // Self-healing pre-flight (zuraffa#276): ensure build.yaml registers the
    // zorphy builder, otherwise build_runner exits 0 having written 0 outputs
    // and we'd silently report success. Run BEFORE announcing the build so a
    // misconfigured project fails fast without invoking build_runner.
    if (dryRun) {
      print('🔍 Dry-run mode: previewing changes...');
      print('   Entities: $entityCount, Dart files: $dartFileCount');
      if (check) {
        print(
          '   🧪 Check mode: will fail if tracked generated outputs change',
        );
      }
      if (force) {
        print('   ⚠️  --force: will regenerate all files from scratch');
      } else {
        print(
          '   🧠 Smart merge: will preserve user code and @preserve blocks',
        );
      }
      reportBuildYamlDryRun();
      // Issue #1141 (criterion 3): the slang codegen stage previews when
      // translation sources exist — a dry-run never invokes codegen.
      await SlangBuildStage(
        projectRoot: ProjectRoot.safeCurrentPath(),
        dryRun: true,
      ).run();
      print('');
    } else {
      print('   Entities: $entityCount, Dart files: $dartFileCount');
      if (force) {
        print('   ⚠️  Force mode: regenerating from scratch');
      }
      final guardResult = await ensureBuildYaml();
      if (!guardResult) {
        // ensureBuildYaml already printed an actionable error.
        exit(1);
      }
      // Issue #1141 (criterion 3, extending #834): the slang codegen
      // stage runs BEFORE build_runner when lib/i18n translation
      // sources exist, so the generated view's accessor import
      // resolves at build time — no manual i18n edits. Skipped
      // (zero drift) without sources; deferred when build.yaml wires
      // slang_build_runner; refused with a fix line when the toolchain
      // is unresolvable.
      final slangStage = await SlangBuildStage(
        projectRoot: ProjectRoot.safeCurrentPath(),
      ).run();
      if (!slangStage.success) {
        // The stage already printed the failure + fix line.
        exit(1);
      }
      print('🔨 Running build_runner build...');
    }

    // Dry-run stops after the pre-flight preview — it must never invoke
    // build_runner (the preview above is the entire contract; a dry-run
    // that mutates the build cache or fails on a pubspec-less workspace
    // is not dry). Found by the spec-025 package-SDK e2e.
    if (dryRun) {
      print('✅ Dry-run completed');
      return;
    }

    // Issue #1732: the Hive registrar's import block and adapter spec list
    // are written by the adapter/migrate flow only, while its `.g.dart` part
    // is build_runner output driven by the entity source. A hand-added (or
    // newly nested) entity therefore leaves the part referencing a type the
    // host library cannot resolve (`'Pagination' isn't a type`) and the
    // analyze gate below then fails on generated code it cannot heal.
    // Refresh the registrar from the current entity graph BEFORE
    // build_runner regenerates the part, so the two halves stay in step.
    await refreshHiveRegistrar();

    // Spec 1540 (restore-or-refuse): snapshot every git-tracked
    // generated-name file (tracked ∧ present) BEFORE build_runner runs, so
    // its stale-output cleanup cannot silently orphan a hand-authored
    // placeholder (issue #1540). Disabled (no-op snapshot) outside git. The
    // guard is created above (before the generating stages) and shared with
    // the freshness baseline; this is the later recovery boundary.
    final trackedSnapshot = await trackedGuard.capture();

    final build = await _runBuild();
    final exitCode = build.exitCode;

    // Issue #2351 (review): a tracked generated file the build DELETED is
    // stale-by-deletion. Capture that set against the pre-generation baseline
    // BEFORE the spec-1540 restore below puts the bytes back, so --check can
    // fail on it while placeholder restoration keeps the tree healthy.
    final deletedByBuild = check
        ? trackedGuard.detectDeleted(freshnessSnapshot)
        : const <String>[];

    // Spec 1540: restore-or-refuse BEFORE any gate or failure verdict —
    // a deletion the build caused must never be the reason the build's own
    // completeness gate dead-ends the loop without a remedy.
    if (!await recoverTrackedGeneratedOutputs(trackedGuard, trackedSnapshot)) {
      exit(1);
    }

    if (exitCode == 0) {
      print('');
      // Safety net (zuraffa#276): if build_runner wrote 0 outputs while
      // @Zorphy sources exist, FAIL LOUDLY with an actionable error instead
      // of silently reporting success. The pre-flight check catches a missing
      // build.yaml / unregistered zorphy builder, but a build.yaml whose
      // `generate_for` glob doesn't match the annotated sources still
      // produces 0 outputs — this catches that residual class of misconfig.
      if (!dryRun) {
        if (!verifyOutputsOrFail(buildOutput: build.output) ||
            !verifyDeclaredPartsOrFail() ||
            (check &&
                !await verifyGeneratedOutputsFreshOrFail(
                  snapshot: freshnessSnapshot,
                  deletedByBuild: deletedByBuild,
                ))) {
          exit(1);
        }
        if (analyze && !await verifyAnalyzeOrFail()) {
          exit(1);
        }
      }
      // Issue #1796: only celebrate once the analyze gate (and the output
      // checks above) have actually passed — never print "Build completed
      // successfully" for a run that then fails the gate.
      print('✅ Build completed successfully');
    } else if (!clean) {
      // Issue #1953: the failed build must not keep half-applied rewrites —
      // restore-or-refuse before the classification and the clean-cache
      // retry, so the retry starts from the exact pre-build tree.
      if (!await recoverRewrittenTrackedOutputs(
        trackedGuard,
        trackedSnapshot,
      )) {
        exit(1);
      }
      // Issue #1303: a pub RESOLUTION failure is not a cache problem —
      // cache state cannot fix resolution, so the clean-cache retry only
      // burns a full rebuild before dying the same way. Refuse the retry
      // with the honest classification + remedy; every OTHER failure
      // keeps the retry exactly as before (unchanged #276 contract).
      if (reportsPubResolutionError(build.output)) {
        print(
          '\n⚠️  Build failed (exit $exitCode) — pub resolution error '
          'detected.',
        );
        print(
          '   A pub resolution failure is not a cache problem: skipping '
          'the clean-cache retry (cache state cannot fix resolution).',
        );
        print(
          '--> fix: resolve the pubspec problem reported above (e.g. a '
          'stale dependency_overrides path), then re-run `zfa build`.',
        );
        // Issue #1953: re-print the captured diagnostic tail — the pub
        // error survives wrapper/CI truncation of the live stream exactly
        // like every other terminal failure path.
        printBuildFailureDiagnostic(build.output);
        exit(1);
      }
      print(
        '\n⚠️  Build failed (exit $exitCode). Retrying with clean cache...',
      );
      await _cleanBuildCache();
      final retry = await _runBuild();
      final retryCode = retry.exitCode;
      // Issue #2351 (review): the retry build can delete tracked outputs
      // exactly like the initial one — capture that set against the
      // pre-generation baseline before the restore below, so --check fails on
      // a deletion even after placeholder restoration.
      final retryDeletedByBuild = check
          ? trackedGuard.detectDeleted(freshnessSnapshot)
          : const <String>[];
      // Spec 1540: the retry build can delete tracked outputs exactly like
      // the initial one — restore-or-refuse again before any verdict.
      if (!await recoverTrackedGeneratedOutputs(
        trackedGuard,
        trackedSnapshot,
      )) {
        exit(1);
      }
      if (retryCode == 0) {
        if (!verifyOutputsOrFail(buildOutput: retry.output) ||
            !verifyDeclaredPartsOrFail() ||
            (check &&
                !await verifyGeneratedOutputsFreshOrFail(
                  snapshot: freshnessSnapshot,
                  deletedByBuild: retryDeletedByBuild,
                ))) {
          exit(1);
        }
        if (analyze && !await verifyAnalyzeOrFail()) {
          exit(1);
        }
        print('\n✅ Build completed successfully after cache clean');
      } else {
        // Issue #1953: the retry can rewrite tracked outputs exactly like
        // the initial build — restore-or-refuse before the retry verdict.
        if (!await recoverRewrittenTrackedOutputs(
          trackedGuard,
          trackedSnapshot,
        )) {
          exit(1);
        }
        print('\n❌ Build failed with exit code $retryCode');
        // Issue #1953: re-print the captured diagnostic tail — the
        // combining-builder/registrar error surfaces only in build_runner's
        // final summary lines, which wrapper/CI truncation of the live
        // stream otherwise loses entirely.
        printBuildFailureDiagnostic(retry.output);
        // Fail loudly: a failed build must never exit 0 — the spec-025
        // package pipeline (and every CI format/test gate) trusts this
        // exit code as the build verdict.
        exit(1);
      }
    } else {
      if (!await recoverRewrittenTrackedOutputs(
        trackedGuard,
        trackedSnapshot,
      )) {
        exit(1);
      }
      print('\n❌ Build failed with exit code $exitCode');
      printBuildFailureDiagnostic(build.output);
      exit(1);
    }
  }

  /// Refreshes the Hive registrar's import block and adapter spec list from
  /// the current entity graph (issue #1732).
  ///
  /// The registrar host library (`<outputDir>/cache/hive_registrar.dart`)
  /// carries an import block for every entity and nested entity type it
  /// registers, plus the `AdapterSpec<X>()` list its `.g.dart` part is
  /// generated from. Only the adapter/migrate flow (`zfa cache adapter`)
  /// ever rewrote that host file; `zfa build` only ran build_runner, which
  /// regenerates the `.g.dart` part from the entity source and so picks up a
  /// newly referenced (or newly nested) entity type on its own. A hand-added
  /// entity therefore left the part reading `fields[n] as Pagination?` while
  /// the host library never imported `Pagination` — the generated part does
  /// not compile and the analyze gate below refuses a tree it cannot heal.
  ///
  /// Regenerating here — before build_runner runs — keeps the two halves in
  /// step. The regeneration is the SAME code path `zfa cache adapter` uses,
  /// so the two can never drift.
  ///
  /// A silent no-op (returns `false`, writes nothing) when the project has
  /// no registrar, so every non-cache project is byte-identical to before.
  /// It is also a no-op when the registrar exists but no `*_cache.dart`
  /// source does: the regeneration DELETES an orphaned registrar, and a
  /// `zfa build` must never delete a file the operator did not ask it to.
  ///
  /// Returns `true` when a registrar was regenerated.
  @visibleForTesting
  Future<bool> refreshHiveRegistrar({String? projectRoot}) async {
    final root = projectRoot ?? ProjectRoot.safeCurrentPath();
    final outputDir = GeneratorConfig.fixedOutputDir;
    final cacheDirPath = p.join(root, outputDir, 'cache');
    final registrarPath = p.join(cacheDirPath, 'hive_registrar.dart');
    final registrar = File(registrarPath);
    if (!registrar.existsSync()) return false;

    // Never let `zfa build` delete an orphaned registrar: refresh only when
    // there is a `*_cache.dart` source to rebuild the adapter set from.
    final cacheDir = Directory(cacheDirPath);
    final hasCacheFiles =
        cacheDir.existsSync() &&
        cacheDir.listSync().whereType<File>().any((f) {
          final name = p.basename(f.path);
          return name.endsWith('_cache.dart') &&
              !name.endsWith('index.dart') &&
              !name.endsWith('timestamp_cache.dart');
        });
    if (!hasCacheFiles) return false;

    // Issue #1953: a registrar carrying bytes this generator never emits is
    // a hand-authored placeholder (the
    // docs/hand-authored-g-dart-placeholders.md pattern). Refreshing it
    // wholesale re-imports `package:zuraffa/zuraffa.dart` un-hided and drops
    // curated imports — the exact clobber that leaves the tree broken when
    // the combining builder then fails on the rewritten file. Refuse as a
    // loud no-op pointing at the documented build.yaml fix instead.
    final existing = registrar.readAsStringSync();
    if (registrarIsHandAuthored(existing)) {
      print(
        '\n🛑 Refusing to refresh the Hive registrar: $registrarPath is '
        'hand-authored — it carries content the registrar generator never '
        'emits (a comment beyond the GENERATED markers, an import '
        'combinator other than the barrel’s own generated #2008 hide '
        'clause, a missing '
        "`part 'hive_registrar.g.dart';`, or a missing GENERATED wrap).",
      );
      print(
        '   Regenerating would clobber that curation; the rewritten imports '
        '(an un-hided `package:zuraffa/zuraffa.dart`) have broken builds at '
        'the source_gen:combining_builder step (issue #1953).',
      );
      print('--> fix: keep the file as-is — `zfa build` will not touch it.');
      print(
        '--> fix: if build_runner claims the file anyway, exclude it from '
        'BOTH builders in build.yaml:',
      );
      print('       json_serializable:');
      print('         generate_for:');
      print('           exclude: [lib/src/cache/hive_registrar.dart]');
      print('       source_gen:combining_builder:');
      print('         generate_for:');
      print('           exclude: [lib/src/cache/hive_registrar.dart]');
      print(
        '   See $kHandAuthoredPlaceholderDoc for the '
        'hand-authored-placeholder pattern.',
      );
      return false;
    }

    final before = existing;
    final outputPath = p.join(root, outputDir);
    await CacheBuilder(
      outputDir: outputPath,
      options: const GeneratorOptions(force: true),
    ).regenerateHiveRegistrar(
      GeneratorConfig(
        name: 'hive_registrar',
        outputDir: outputPath,
        enableCache: true,
        cacheStorage: 'hive',
      ),
    );

    if (registrar.existsSync() && registrar.readAsStringSync() != before) {
      print(
        '🔄 Refreshed Hive registrar ($registrarPath) — its import block '
        'was stale (issue #1732)',
      );
    }
    return true;
  }

  /// Spec 1540 (restore-or-refuse): detects git-tracked generated-name
  /// files the build deleted, restores their exact pre-build bytes, and
  /// reports what it did. Returns false — the caller must exit non-zero —
  /// when a deletion could NOT be restored, printing the exact
  /// `git checkout -- <path>` remedy instead of leaving the tree broken
  /// for the completeness gate to dead-end on (issue #1540).
  ///
  /// Never prints when nothing tracked was deleted (the happy path —
  /// including every non-git project — is byte-identical to pre-1540).
  @visibleForTesting
  Future<bool> recoverTrackedGeneratedOutputs(
    TrackedGeneratedOutputGuard guard,
    TrackedGeneratedSnapshot snapshot,
  ) async {
    final deleted = guard.detectDeleted(snapshot);
    if (deleted.isEmpty) return true;
    final result = await guard.restore(snapshot, deleted);
    if (result.restored.isNotEmpty) {
      print(
        '\n♻️  Restored ${result.restored.length} git-tracked '
        'generated-name file(s) deleted by the build (spec 1540):',
      );
      for (final path in result.restored) {
        print('     - $path');
        final owner = TrackedGeneratedOutputGuard.owningLibraryFor(path);
        if (owner != null) {
          print('       owning library: $owner');
        }
      }
      print(
        '   A git-tracked generated-name file with no owning generator run is a '
        'hand-authored placeholder — build_runner cleanup deletes it on every '
        'build.',
      );
      final owner = TrackedGeneratedOutputGuard.owningLibraryFor(
        result.restored.first,
      );
      if (owner != null) {
        print(
          '   Prevent the recurring deletion by excluding the owning library '
          'from BOTH builders in build.yaml:',
        );
        print('       json_serializable:');
        print('         generate_for:');
        print('           exclude: [$owner]');
        print('       source_gen:combining_builder:');
        print('         generate_for:');
        print('           exclude: [$owner]');
      }
      print(
        '   See $kHandAuthoredPlaceholderDoc for the '
        'hand-authored-placeholder pattern.',
      );
    }
    if (result.failed.isNotEmpty) {
      print(
        '\n❌ zfa build deleted ${result.failed.length} git-tracked '
        'generated-name file(s) and could not restore them — refusing to '
        'report success on a broken tree (spec 1540):',
      );
      print(
        TrackedGeneratedOutputGuard.restoreRemedyLines(
          result.failed,
        ).join('\n'),
      );
      return false;
    }
    return true;
  }

  /// Issue #1953 (restore-or-refuse extended to REWRITES): on a FAILED
  /// build, detects git-tracked generated-name files whose bytes the build
  /// changed, restores their exact pre-build bytes, and points at the
  /// `build.yaml` `generate_for.exclude` that prevents the clobber from
  /// recurring. Returns false — the caller must exit non-zero — when a
  /// restore could not be written back.
  ///
  /// Only ever called on a failed build: on success a rewrite is a
  /// generator legitimately producing its output (the spec-1540 A4
  /// contract — a regenerated tracked file is never flagged), and the
  /// happy path must stay byte-identical.
  @visibleForTesting
  Future<bool> recoverRewrittenTrackedOutputs(
    TrackedGeneratedOutputGuard guard,
    TrackedGeneratedSnapshot snapshot,
  ) async {
    final rewritten = guard.detectRewritten(snapshot);
    if (rewritten.isEmpty) return true;
    final result = await guard.restore(snapshot, rewritten);
    if (result.restored.isNotEmpty) {
      print(
        '\n♻️  Restored ${result.restored.length} git-tracked generated-name '
        'file(s) REWRITTEN by the failed build — a failed build must not '
        'keep half-applied rewrites (issue #1953):',
      );
      for (final path in result.restored) {
        print('     - $path');
      }
      print(
        TrackedGeneratedOutputGuard.rewriteRemedyLines(
          result.restored,
        ).join('\n'),
      );
    }
    if (result.failed.isNotEmpty) {
      print(
        '\n❌ zfa build REWROTE ${result.failed.length} git-tracked '
        'generated-name file(s) and could not restore them — refusing to '
        'leave the tree mutated by a failed build (issue #1953):',
      );
      print(
        TrackedGeneratedOutputGuard.restoreRemedyLines(
          result.failed,
        ).join('\n'),
      );
      return false;
    }
    return true;
  }

  /// Issue #1953: re-prints the tail of the captured build output after the
  /// terminal failure verdict. The combining-builder/registrar error
  /// surfaces only in build_runner's final summary lines; when a timeout
  /// wrapper or CI cap truncates the live stream, the actual diagnostic is
  /// otherwise lost entirely. Silent on empty output.
  @visibleForTesting
  void printBuildFailureDiagnostic(String output, {int tailLines = 40}) {
    final trimmed = output.trim();
    if (trimmed.isEmpty) return;
    final lines = const LineSplitter().convert(trimmed);
    final tail = lines.length <= tailLines
        ? lines
        : lines.sublist(lines.length - tailLines);
    print('');
    print('── build failure diagnostic (last ${tail.length} line(s)) ──');
    for (final line in tail) {
      print(line);
    }
  }

  /// Runs the DDA @Route stage (spec 033) against the current project root
  /// and prints a summary. Returns the stage result so tests can assert on
  /// it without process exits; [run] turns failures into exit code 1.
  @visibleForTesting
  Future<RouteBuildResult> runDdaRouteStage({
    String? projectRoot,
    bool dryRun = false,
    ResolvedFeatureSet? featureSet,
  }) async {
    final root = projectRoot ?? ProjectRoot.safeCurrentPath();
    final stage = RouteBuildStage(
      projectRoot: root,
      dryRun: dryRun,
      featureSet: featureSet,
    );
    final result = await stage.run();
    for (final file in result.generatedFiles) {
      print('   ✅ $file');
    }
    for (final file in result.deletedFiles) {
      print('   🧹 $file (removed — no @Route annotations remain)');
    }
    for (final warning in result.warnings) {
      print('   ⚠️  $warning');
    }
    if (!result.success) {
      print(
        '\n❌ @Route build-time validation failed '
        '(${result.errors.length} error(s)):',
      );
      for (final error in result.errors) {
        print('   - $error');
      }
      print(
        '\n   Fix the annotations listed above and re-run zfa build. See:\n'
        '   https://zuraffa.com/docs/routing (@Route decorator).',
      );
    }
    return result;
  }

  /// Spec 030 (FR-003, US1.AC4): resolves the effective feature-set for
  /// [flavor]. Returns null when no feature-flag config exists (build
  /// proceeds unchanged). An INVALID config or an unknown [flavor] is
  /// fatal: prints the reason naming the offender and exits non-zero —
  /// the build must never silently ignore a broken feature declaration.
  Future<ResolvedFeatureSet?> _resolveFeatureSet(String? flavor) async {
    final root = ProjectRoot.safeCurrentPath();
    final FeatureFlagConfig config;
    try {
      config = FeatureFlagConfig.load(projectRoot: root);
    } on FeatureConfigException catch (e) {
      print('❌ $e');
      exit(1);
    }
    if (config.isEmpty) {
      if (flavor != null) {
        print(
          '❌ --flavor "$flavor" requested but .zfa.json declares no '
          'features: section.',
        );
        exit(1);
      }
      return null;
    }
    try {
      final resolved = config.resolve(flavor: flavor);
      if (flavor != null) {
        print(
          '🏷  Flavor "$flavor": ${resolved.enabled.length} feature(s) '
          'enabled, ${resolved.disabled.length} disabled',
        );
      }
      return resolved;
    } on FeatureConfigException catch (e) {
      print('❌ $e');
      exit(1);
    }
  }

  /// Spec 030 (FR-005): emits the target app's feature_flags.g.dart from
  /// [featureSet]. Skipped when no feature flags are declared (build
  /// output identical to a no-features project — US2.AC4).
  Future<void> emitFeatureFlagsRegistry(
    ResolvedFeatureSet? featureSet, {
    String? projectRoot,
    String? flavorName,
  }) async {
    if (featureSet == null) return;
    final root = projectRoot ?? ProjectRoot.safeCurrentPath();
    final outDir = Directory(p.join(root, 'lib', 'src', 'core'));
    if (!outDir.existsSync()) {
      outDir.createSync(recursive: true);
    }
    final outFile = File(p.join(outDir.path, 'feature_flags.g.dart'));
    final source = emitRegistry(
      className: 'FeatureFlags',
      resolved: featureSet,
      flavor: flavorName,
    );
    await outFile.writeAsString(source);
    print('   ✅ ${outFile.path} (FeatureFlags registry)');
  }

  /// Ensures `build.yaml` is in a state that lets build_runner produce zorphy
  /// outputs. Returns `true` when the build may proceed; `false` when the
  /// project has a `build.yaml` that omits the zorphy builder (the caller
  /// should abort — the user must fix their config).
  @visibleForTesting
  Future<bool> ensureBuildYaml({String? projectRoot}) async {
    final status = BuildYamlGuard.check(projectRoot: projectRoot);
    switch (status) {
      case BuildYamlStatus.ok:
        return true;
      case BuildYamlStatus.missing:
        print(
          '🛠  No build.yaml found — scaffolding one that registers the zorphy builder.',
        );
        await BuildYamlGuard.scaffold(projectRoot: projectRoot);
        print('   Created: build.yaml');
        return true;
      case BuildYamlStatus.missingZorphyBuilder:
        print(BuildYamlGuard.missingZorphyBuilderMessage);
        return false;
      case BuildYamlStatus.notApplicable:
        // Issue #1709: the project does not use the zuraffa code-generation
        // pipeline — nothing for the zorphy builder to generate, so the
        // build proceeds with the project's own builders instead of
        // dead-ending on a build.yaml that was never meant to register it.
        print(BuildYamlGuard.notApplicableNote);
        return true;
    }
  }

  /// Dry-run counterpart of [ensureBuildYaml]: reports what would happen
  /// without writing.
  @visibleForTesting
  void reportBuildYamlDryRun({String? projectRoot}) {
    final status = BuildYamlGuard.check(projectRoot: projectRoot);
    switch (status) {
      case BuildYamlStatus.ok:
        break;
      case BuildYamlStatus.missing:
        print('   Would scaffold: build.yaml (registers zorphy builder)');
        break;
      case BuildYamlStatus.missingZorphyBuilder:
        print(
          '   ⚠️  build.yaml exists but omits the zorphy builder — build would write 0 outputs.',
        );
        print('       Add `zorphy:zorphy` under targets.\$default.builders.');
        break;
      case BuildYamlStatus.notApplicable:
        // Issue #1709: no zorphy usage → the omitted registration is not a
        // misconfiguration; the build would proceed with the project's own
        // builders. The preview shares the guard's reason clause so it cannot
        // drift from the runtime note.
        print('   ${BuildYamlGuard.notApplicableDryRunNote}');
        break;
    }
  }

  /// Returns `true` when the build produced the expected generated
  /// outputs (or when there are no zorphy-annotated sources to generate
  /// from). Returns `false` and prints an actionable error when build_runner
  /// exited 0 but wrote 0 outputs despite zorphy-annotated sources being
  /// present — the "silent success with 0 outputs" misconfiguration from
  /// zuraffa#276 that the static pre-flight cannot detect.
  ///
  /// Issue #1322: the safety net FIRST distinguishes the
  /// missing-builder-dependency class — a builder registered in build.yaml
  /// whose package is not resolvable in `.dart_tool/package_config.json`,
  /// corroborated by build_runner's `Ignoring options for unknown builder`
  /// signal in [buildOutput] — and names the missing package with the
  /// exact `dart pub add --dev <pkg>` fix, instead of blaming the
  /// `generate_for` globs. The glob remedy remains the message for every
  /// OTHER class (globs, builder-name typos, unverifiable state).
  @visibleForTesting
  bool verifyOutputsOrFail({String? projectRoot, String buildOutput = ''}) {
    try {
      final hasZorphySources = hasZorphyAnnotatedSources(
        projectRoot: projectRoot,
      );
      final hasOutputs = hasGeneratedOutputs(projectRoot: projectRoot);
      if (hasZorphySources && !hasOutputs) {
        final missing = BuilderDependencyPreflight.missingBuilderPackages(
          projectRoot: projectRoot,
          buildOutput: buildOutput,
        );
        if (missing.isNotEmpty) {
          print(
            BuilderDependencyPreflight.missingBuilderDependencyLines(
              missing: missing,
              buildOutput: buildOutput,
            ).join('\n'),
          );
          return false;
        }
        print(
          '\n❌ build_runner wrote 0 outputs although zorphy sources exist.\n'
          '   This usually means build.yaml registers `zorphy:zorphy` but its\n'
          '   `generate_for` glob does not include the annotated files. Fix by\n'
          '   ensuring `generate_for` covers `lib/src/**` (and `test/**`):\n'
          '\n'
          '       builders:\n'
          '         zorphy:zorphy:\n'
          '           enabled: true\n'
          '           generate_for:\n'
          '             - lib/src/**\n'
          '             - test/**\n'
          '\n'
          '   Or run `zfa setup` to regenerate a known-good build.yaml, then\n'
          '   re-run `zfa build`.',
        );
        return false;
      }
    } catch (_) {
      // Best-effort safety net — never fail the build from an unexpected error
      // in the detection path itself.
    }
    return true;
  }

  /// Returns `true` when git-tracked generated outputs still have the exact
  /// bytes captured by [snapshot]. A changed tracked output means the package
  /// would publish stale generated code (issue #2351); the pre-build bytes are
  /// restored before returning false so a publish check never leaves a dirty
  /// tree.
  ///
  /// [deletedByBuild] names tracked generated files the build DELETED (already
  /// restored by the spec-1540 recovery before this runs): a tracked output a
  /// fresh build removes is stale-by-deletion, so a non-empty set fails the
  /// check even though restoration kept the tree byte-identical (issue #2351,
  /// review). Placeholder restoration keeps working — the verdict fails, the
  /// tree does not.
  @visibleForTesting
  Future<bool> verifyGeneratedOutputsFreshOrFail({
    String? projectRoot,
    required TrackedGeneratedSnapshot snapshot,
    List<String> deletedByBuild = const <String>[],
  }) async {
    if (!snapshot.enabled) return true;
    final root = projectRoot ?? ProjectRoot.safeCurrentPath();
    final guard = TrackedGeneratedOutputGuard(projectRoot: root);
    final rewritten = guard.detectRewritten(snapshot);
    final changed = <String>{...rewritten, ...deletedByBuild}.toList()..sort();
    if (changed.isEmpty) return true;

    final restored = await guard.restore(snapshot, rewritten);
    print(
      '\n❌ Generated output freshness check failed: ${changed.length} '
      'git-tracked generated file(s) changed during regeneration.',
    );
    for (final path in changed) {
      print('     - $path');
    }
    if (deletedByBuild.isNotEmpty) {
      print(
        '   ${deletedByBuild.length} tracked generated file(s) were DELETED '
        'by the build (and restored); a tracked output a fresh build removes '
        'is stale — regenerate and commit the generated outputs before '
        'publishing.',
      );
    }
    if (restored.restored.isNotEmpty) {
      print(
        '   The stale tracked bytes were restored; regenerate and commit the '
        'generated outputs before publishing.',
      );
    }
    if (restored.failed.isNotEmpty) {
      print(
        '   Could not restore: ${restored.failed.join(', ')}. Restore them '
        'manually before publishing.',
      );
    }
    print(
      '   Run `zfa build`, commit the regenerated files, then re-run the '
      'publish command.',
    );
    return false;
  }

  /// Returns `true` when every generated part declared by a source file under
  /// `lib/`/`test/` (a zorphy shared part or a `.g.dart`) actually exists on
  /// disk.
  ///
  /// This is the residual case zuraffa#379: build_runner (AOT) can exit 0 —
  /// or its clean-cache retry can — while a single generator (e.g.
  /// json_serializable failing on a `Function` field) leaves ONE entity's
  /// part file unwritten. `verifyOutputsOrFail` only catches the total-zero
  /// case; this catches the per-file partial case so the build fails loudly
  /// instead of leaving a broken package that references a missing part.
  ///
  /// Only sources that declare a generated part are checked, so
  /// hand-written multi-part libraries are not inspected.
  @visibleForTesting
  bool verifyDeclaredPartsOrFail({String? projectRoot}) {
    final missing = <String>[];
    // Spec 1540: project-relative (forward-slash) paths of the missing
    // parts, in the same reference frame `git ls-files` reports under
    // [projectRoot] — the membership key for the tracked-remedy check.
    final missingRelativePaths = <String>[];
    for (final root in ['lib', 'test']) {
      final rootPath = projectRoot != null ? p.join(projectRoot, root) : root;
      final dir = Directory(rootPath);
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final name = p.basename(entity.path);
        if (_isGeneratedOutput(name, path: entity.path)) continue;
        String src;
        try {
          src = entity.readAsStringSync();
        } catch (_) {
          // Ignore unreadable files.
          continue;
        }
        // AST-based detection: only REAL `part` directives count.
        // A regex over the raw source false-positives on the repo's
        // many in-source templates and fixture strings that CONTAIN a
        // `part 'x.g.dart';` line (entity scaffolding templates,
        // issue-310-style handwritten fixtures) — none of those is a
        // declaration in the containing file.
        final unit = _fileParser.parseSource(src, path: entity.path).unit;
        if (unit == null) continue;
        for (final directive in unit.directives) {
          if (directive is! PartDirective) continue;
          final partName = directive.uri.stringValue;
          if (partName == null) continue;
          if (!_isGeneratedPart(partName)) continue;
          final resolved = p.join(p.dirname(entity.path), partName);
          if (!File(resolved).existsSync()) {
            final declared = p.relative(entity.path);
            // A source whose shared part is missing is not always a broken
            // build: a library with no zorphy archetype has nothing to
            // contribute, and build_runner writes no part for it.
            if (partName.endsWith('.part.dart') &&
                !declaresZorphyArchetype(src)) {
              continue;
            }
            missing.add('$declared -> $partName');
            missingRelativePaths.add(
              p
                  .relative(
                    resolved,
                    from: projectRoot ?? Directory.current.path,
                  )
                  .replaceAll(p.separator, '/'),
            );
          }
        }
      }
    }
    if (missing.isNotEmpty) {
      print(
        '\n❌ Build exited 0 but ${missing.length} declared generated part(s) are '
        'missing — the build output is incomplete.\n'
        '   Missing:\n'
        '${missing.map((m) => '     - $m').join('\n')}\n'
        '   This usually means a generator (e.g. json_serializable) failed on one\n'
        '   source while the rest of the build succeeded. Fix the reported source\n'
        '   and re-run `zfa build`.',
      );
      // Spec 1540 (issue #1540): when a missing declared part is tracked in
      // git, the build just deleted a hand-authored placeholder — the gate
      // must detect it and provide an actionable restore path instead of
      // dead-ending the `zfa tdd` loop with no remedy. Untracked (and
      // non-git) trees keep the message above, unchanged.
      final tracked = TrackedGeneratedOutputGuard.trackedFilesSync(
        projectRoot ?? ProjectRoot.safeCurrentPath(),
      );
      final trackedMissing = missingRelativePaths
          .where(tracked.contains)
          .toList();
      if (trackedMissing.isNotEmpty) {
        print('');
        print(
          TrackedGeneratedOutputGuard.restoreRemedyLines(
            trackedMissing,
          ).join('\n'),
        );
      }
      return false;
    }
    return true;
  }

  /// True when [partName] — the URI of a `part` directive — names a
  /// generated file the build is expected to write.
  ///
  /// A colocated `<library>.zorphy.dart` is the current Zorphy output;
  /// `lib/_br_/.../<library>.part.dart` is its retired shared-part layout.
  /// `.g.dart` is json_serializable's output.
  static bool _isGeneratedPart(String partName) =>
      partName.endsWith('.zorphy.dart') ||
      partName.endsWith('.part.dart') ||
      partName.endsWith('.g.dart');

  /// True when at least one generated file exists under `lib/` or
  /// `test/`: a colocated `.zorphy.dart`, a shared part in `_br_/`, or a
  /// `.g.dart` (the dirs covered by the canonical `generate_for`).
  @visibleForTesting
  bool hasGeneratedOutputs({String? projectRoot}) {
    const roots = <String>['lib', 'test'];
    for (final r in roots) {
      final dirPath = projectRoot != null ? p.join(projectRoot, r) : r;
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is File &&
            _isGeneratedOutput(p.basename(entity.path), path: entity.path)) {
          return true;
        }
      }
    }
    return false;
  }

  /// True when [name] is a generated-output filename. `.zorphy.dart` is the
  /// current colocated Zorphy output and `.g.dart` is json_serializable's;
  /// `.part.dart` counts only in build_runner's reserved `_br_` directories —
  /// a hand-written `part` file elsewhere is source, not build output.
  static bool _isGeneratedOutput(String name, {String? path}) =>
      name.endsWith('.zorphy.dart') ||
      name.endsWith('.g.dart') ||
      (name.endsWith('.part.dart') &&
          (path ?? '').contains('${p.separator}_br_${p.separator}'));

  /// True when at least one non-generated `.dart` source under `lib/`
  /// carries a zorphy annotation. The scan lives in [BuildYamlGuard]
  /// (shared with the #1709 pipeline-usage guard) so the two callers
  /// cannot drift apart.
  @visibleForTesting
  bool hasZorphyAnnotatedSources({String? projectRoot}) =>
      BuildYamlGuard.hasZorphyAnnotatedSources(projectRoot: projectRoot);

  /// Post-build guard (issue #395): runs `dart analyze` and returns `false`
  /// when it reports any ERROR- or WARNING-severity issue (issue #1035:
  /// the gate fails on error/warning only — info lints are style, not
  /// compilation). Info-level lints are surfaced but never cause a
  /// non-zero exit. Pass `--no-analyze` to skip this check entirely.
  ///
  /// This catches non-compiling generated code (e.g. missing imports, wrong
  /// relative import depth) immediately after `zfa build` instead of letting
  /// it surface downstream at `dart run` / CI time.
  @visibleForTesting
  Future<bool> verifyAnalyzeOrFail({String? projectRoot}) async {
    final root = projectRoot ?? ProjectRoot.safeCurrentPath();
    print('\n🔎 Running dart analyze on lib/...');
    final result = await Process.run('dart', [
      'analyze',
      'lib',
    ], workingDirectory: root);
    final stdout = result.stdout as String;
    final stderr = result.stderr as String;
    if (stdout.trim().isNotEmpty) {
      print(stdout.trim());
    }
    if (stderr.trim().isNotEmpty) {
      print(stderr.trim());
    }
    // `dart analyze` exit 0 = no issues; 1 = issues found; 2 = fatal error.
    // The gate fails on ERROR/WARNING severity only (issue #1035): errors
    // mean the tree does not compile and warnings are real defects, while
    // info-level lints are style. Info-level lints are non-fatal by design
    // (do NOT pass `--fatal-infos`, which is a boolean flag that rejects a
    // `=false` value and would make the analyzer fail at flag-parse — see
    // issue #415). We surface everything above but only flip the exit code
    // on error/warning severity lines.
    final counts = countAnalyzerIssues(stdout);
    if (counts.errors > 0 || counts.warnings > 0) {
      print(
        '\n❌ dart analyze reported ${counts.errors} error(s) and '
        '${counts.warnings} warning(s) — generated code does not compile '
        'cleanly.\n'
        '${analyzeGateRemedyLines(stdout).map((l) => '   $l').join('\n')}',
      );
      return false;
    }
    if (counts.infos > 0) {
      print(
        '   ℹ️  dart analyze: ${counts.infos} info lints (style) — info '
        'severity does not fail the analyze gate (issue #1035).',
      );
      return true;
    }
    print('   ✅ dart analyze: no errors');
    return true;
  }

  /// The analyzer severity buckets for [analyzeOutput], parsed from the
  /// single `dart analyze` line format:
  ///   `   error - path:line:col - message - code`
  ///   `   warning - path:line:col - message - code`
  ///   `   info - path:line:col - message - code`
  /// Each severity is matched line-anchored (`^\s*<severity>\s*-\s`) so a
  /// severity word inside a message or summary line can never be counted
  /// (issue #1035).
  static AnalyzerIssueCounts countAnalyzerIssues(String analyzeOutput) =>
      AnalyzerIssueCounts(
        errors: RegExp(
          r'^\s*error\s*-\s',
          multiLine: true,
        ).allMatches(analyzeOutput).length,
        warnings: RegExp(
          r'^\s*warning\s*-\s',
          multiLine: true,
        ).allMatches(analyzeOutput).length,
        infos: RegExp(
          r'^\s*info\s*-\s',
          multiLine: true,
        ).allMatches(analyzeOutput).length,
      );

  /// Returns true when [analyzeOutput] contains at least one line whose
  /// severity marker is `error`. `dart analyze` formats lines as:
  ///   `   error - path:line:col - message - code`
  /// We look for ` - error - ` at the start of a line (after whitespace).
  /// The single contract for the analyzer error-line format: the build
  /// command's post-build guard (issue #395) and the TDD make's
  /// #737-tolerance gate (issue #942 — a failed build whose output
  /// reports errors is a non-compiling generated tree, not tolerable
  /// noise) both read the same format through this parser, so the two
  /// verdicts can never drift apart. Also exposed for unit testing so
  /// the parser can be verified without spawning `dart analyze`.
  static bool analyzeReportsError(String analyzeOutput) =>
      countAnalyzerIssues(analyzeOutput).errors > 0;

  /// The offending file paths in [analyzeOutput] (issue #1412) — the
  /// `path:line:col` field of every ERROR- or WARNING-severity line in the
  /// #1035 single line format:
  ///   `   error - path:line:col - message - code`
  /// deduplicated in first-seen order. Info-level lints are style, never
  /// ownership evidence (issue #1035), and severity words inside messages
  /// or the summary line can never fabricate an offender (the same
  /// line-anchored discipline as [countAnalyzerIssues]). Exposed for unit
  /// testing so the extractor can be verified without spawning
  /// `dart analyze`.
  @visibleForTesting
  static List<String> analyzerOffendingPaths(String analyzeOutput) {
    final re = RegExp(r'^\s*(?:error|warning)\s*-\s*(.+?):\d+:\d+\s*-\s');
    final seen = <String>{};
    for (final line in analyzeOutput.split('\n')) {
      final match = re.firstMatch(line);
      if (match == null) continue;
      final path = match.group(1)!;
      seen.add(path);
    }
    return seen.toList();
  }

  /// Whether [path] is generator output under [outputDir].
  ///
  /// Two attribution surfaces (bug 1675):
  ///
  ///   1. the generated outputs the build command itself owns: the
  ///      `.g.dart` suffix and build_runner's reserved `_br_/` directory
  ///      (the zorphy v3 shared parts);
  ///   2. the directory conventions the `zfa make` plugins write into
  ///      *under the output dir* ([outputDir] — `lib/src` by default):
  ///      `domain`, `data`, `di`, `routing`, `presentation`, `cache`. Files
  ///      `zfa make` just wrote (e.g.
  ///      `lib/src/data/repositories/data_todo_repository.dart`,
  ///      `lib/src/routing/todo_routes.dart`) carry no generated suffix,
  ///      so without surface 2 the analyze gate mislabeled fresh generator
  ///      output as "hand-authored" and told the user to hand-patch files
  ///      the next regeneration would clobber.
  ///
  /// Analyzer paths arrive with `/` separators on POSIX and `\` on Windows,
  /// so separators are normalized before the segment check, and surface 2 is
  /// anchored to the [outputDir] prefix: only files *inside* the generator's
  /// tree can be generator output, so a hand-authored
  /// `test/data/migrator_test.dart` or `lib/data/legacy/migrator.dart` stays
  /// hand-authored.
  ///
  /// Deliberate trade-off, pinned by test (see the bug-1675 suite):
  /// hand-authored code inside an owned segment *under the output dir*
  /// (`lib/src/data/legacy/migrator.dart`) is indistinguishable from make
  /// output by path alone and is therefore attributed to the generator —
  /// the over-attributing direction is the safe one here (v5 fixes that
  /// layout: entities under the domain root, no alternate folder
  /// structures), whereas answering "hand-authored" for real make output is
  /// exactly the #1675 misdirection. Per-file provenance would need the
  /// `.zfa/receipts` run records; this classifier stays pure and
  /// path-based.
  ///
  /// Anything else is hand-authored.
  static bool _isGeneratedPath(
    String path, {
    String outputDir = GeneratorConfig.fixedOutputDir,
  }) {
    // `dart analyze lib` (the gate's actual invocation) reports paths
    // relative to the `lib` directory (`src/...`), while the unit tests and
    // the project-relative convention carry the `lib/` prefix. Normalise
    // both shapes so the classifier recognises generator output regardless
    // of which form the analyzer emits (issue #1796).
    final normalized = path.replaceAll(r'\', '/');
    // Strip a leading './' first so the segment/suffix checks run on a
    // clean path (issue #1868 review: './'-prefixed analyzer paths).
    final stripped = normalized.startsWith('./')
        ? normalized.substring(2)
        : normalized;
    final candidates = <String>{normalized, stripped};
    if (!stripped.startsWith('lib/')) {
      candidates.add('lib/$stripped');
    }
    // build_runner's reserved output namespace (the zorphy v3 shared
    // parts live under `_br_/`, with or without the `lib/` prefix the
    // analyzer may have dropped).
    final inBuildRunnerOutput = candidates.any(
      (c) => c.startsWith('_br_/') || c.contains('/_br_/'),
    );
    final isGeneratedSuffix =
        inBuildRunnerOutput ||
        candidates.any(
          (c) => c.endsWith('.zorphy.dart') || c.endsWith('.g.dart'),
        );
    if (isGeneratedSuffix) {
      return true;
    }
    // Evaluate the segment check against every candidate path.
    for (final cand in candidates) {
      final anchor = _outputDirPrefix(outputDir);
      final prefix = anchor.isEmpty ? '' : '$anchor/';
      for (final segment in _makeOwnedSegments) {
        if (cand.startsWith('$prefix$segment/') ||
            cand.contains('/$prefix$segment/')) {
          return true;
        }
      }
    }
    return false;
  }

  /// [outputDir] normalized to a prefix the anchored segment test can match
  /// against (`'lib/src'`, `'./lib/src/'`, `'lib\\src'` → `'lib/src'`; an
  /// unset/`.` dir → `''`, which degrades to the bare segment boundary).
  static String _outputDirPrefix(String outputDir) {
    final normalized = p.posix.normalize(outputDir.replaceAll(r'\', '/'));
    return normalized == '.' ? '' : normalized;
  }

  /// The output-dir segments the `zfa make` plugin chain writes into
  /// (bug 1675) — the entity/domain tree, the data layer (datasources,
  /// repositories, mocks), the DI wiring, route modules, the presentation
  /// tree (views/pages/state) and the cache artifacts.
  static const List<String> _makeOwnedSegments = [
    'domain',
    'data',
    'di',
    'routing',
    'presentation',
    'cache',
  ];

  /// The analyze gate's ownership-aware remedy lines (issue #1412): the
  /// gate's verdict (the count line above) is a read contract of the
  /// #1407/#1472 readers and never changes, but the remedy under it must
  /// follow the offenders' OWNERSHIP — "Fix the generator" misdirects the
  /// operator when the warnings are in hand-authored files.
  ///
  /// Returns one of:
  ///
  ///   - all offenders generated (or none parseable — the verdict stands,
  ///     the remedy stays honest): the existing single line
  ///     `Fix the generator or run with --no-analyze to skip this check.`
  ///   - any hand-authored offender: a `generator output offending:` line
  ///     (when generated offenders exist), a `hand-authored offending
  ///     (not generator output):` line naming the files (capped at 3 with
  ///     a `+N more` remainder), and `Fix the named files, ...`.
  ///
  /// Pure and `@visibleForTesting` — unit-testable without spawning
  /// `dart analyze` (the same convention as [countAnalyzerIssues]).
  ///
  /// [outputDir] is the generator's output dir the ownership classifier
  /// anchors surface 2 to (`lib/src` by default; see [_isGeneratedPath]).
  @visibleForTesting
  static List<String> analyzeGateRemedyLines(
    String analyzeOutput, {
    String outputDir = GeneratorConfig.fixedOutputDir,
  }) {
    const cap = 3;
    String capped(List<String> paths) {
      final named = paths.take(cap).join(', ');
      final remainder = paths.length - cap;
      return remainder > 0 ? '$named (+$remainder more)' : named;
    }

    final offenders = analyzerOffendingPaths(analyzeOutput);
    final generated = offenders
        .where((f) => _isGeneratedPath(f, outputDir: outputDir))
        .toList();
    final handAuthored = offenders
        .where((f) => !_isGeneratedPath(f, outputDir: outputDir))
        .toList();
    if (handAuthored.isEmpty) {
      return ['Fix the generator or run with --no-analyze to skip this check.'];
    }
    return [
      if (generated.isNotEmpty)
        // Bug 1675: the parenthetical used to enumerate the suffix
        // surfaces only (`.g.dart`, `_br_/` parts) — generated files
        // AND make's directory-convention output both land in this group
        // now, so the label stays accurate without enumerating surfaces.
        'generator output offending (generated by zfa): '
            '${capped(generated)}',
      'hand-authored offending (not generator output): '
          '${capped(handAuthored)}',
      'Fix the named files, or run with --no-analyze to skip this check.',
    ];
  }

  /// Counts the `error -` severity lines in [analyzeOutput] — the same
  /// line format [analyzeReportsError] matches (see its doc). For
  /// verdicts that need the magnitude, not just the boolean: the TDD
  /// make's #942 refusal message reports how many analyzer errors made
  /// the failed build non-tolerable.
  static int countAnalyzerErrors(String analyzeOutput) =>
      countAnalyzerIssues(analyzeOutput).errors;

  /// The build command's analyze-gate refusal verdict (issues #395/#1035).
  /// The message has exactly ONE writer — [verifyAnalyzeOrFail] above:
  /// `❌ dart analyze reported <E> error(s) and <W> warning(s) — generated
  /// code does not compile cleanly.` — and carries the counts the gate
  /// decided on. The errors-only interpretations (the make's #1407 gate and
  /// the refactor pass registry's #1472 arm) both read the verdict through
  /// the two helpers below, so the readers can never drift apart.
  static final RegExp _analyzeGateRefusalPattern = RegExp(
    r'dart analyze reported (\d+) error\(s\) and (\d+) warning\(s\)',
  );

  /// Whether [buildOutput] is the build command's analyze-gate refusal on
  /// WARNINGS ONLY — 0 error(s) and at least one warning — i.e. the tree
  /// compiles (0 errors) and the build failed only because the #1035 gate
  /// treats warnings as fatal.
  ///
  /// Requires BOTH of:
  ///
  ///   - the gate's own refusal message naming 0 errors (the single writer
  ///     documented on [_analyzeGateRefusalPattern]). A build failure
  ///     without that message is some other failure class (build_runner,
  ///     DDA routes, post-build verifiers) and keeps the caller's honest
  ///     failure handling unchanged;
  ///   - [countAnalyzerIssues] (the #1035 single line-format contract)
  ///     finds NO `error -` lines in the raw output. If the gate message
  ///     and the parser disagree, the honest verdict stands (safe-failure,
  ///     never a silent pass).
  ///
  /// Issue #1407 (the make) and issue #1472 (the refactor pass registry)
  /// both read this one implementation.
  static bool analyzeGateWarningsOnlyRefusal(String buildOutput) {
    final match = _analyzeGateRefusalPattern.firstMatch(buildOutput);
    if (match == null) return false;
    final errors = int.tryParse(match.group(1)!) ?? -1;
    final warnings = int.tryParse(match.group(2)!) ?? -1;
    if (errors != 0 || warnings < 1) return false;
    return !analyzeReportsError(buildOutput);
  }

  /// Log a tolerated warnings-only gate refusal: the verdict naming the
  /// gate's own counts — warnings are NOT a compile failure — then the
  /// analyzer `warning -` lines themselves. A voluminous verdict logs a
  /// capped sample plus a remainder count so the transcript stays readable.
  ///
  /// [policy] names the strictness policy and its issue (e.g.
  /// `(issue #1407, errors-only gate)`); [next] names what the caller does
  /// next, so each caller keeps its own honest sentence.
  static void logAnalyzeGateRefusal(
    String buildOutput, {
    required String policy,
    required String next,
  }) {
    final match = _analyzeGateRefusalPattern.firstMatch(buildOutput)!;
    final warnings = int.parse(match.group(2)!);
    print(
      '   analyze gate: 0 error(s), $warnings warning(s) — warnings are '
      'non-blocking $policy: $next',
    );
    final warningLines = RegExp(
      r'^\s*warning\s*-\s.*$',
      multiLine: true,
    ).allMatches(buildOutput).map((m) => m.group(0)!.trim()).toList();
    const maxLogged = 10;
    for (final line in warningLines.take(maxLogged)) {
      print('   $line');
    }
    final remainder = warningLines.length - maxLogged;
    if (remainder > 0) {
      print('   ... $remainder more warning(s)');
    }
  }

  /// Issue #1303: whether [buildOutput] carries a pub RESOLUTION failure
  /// — the version-solving dump class (a stale `dependency_overrides`
  /// path, an unsatisfiable constraint) rather than a compile or cache
  /// problem. The clean-cache retry is REFUSED for this class: cache
  /// state cannot fix resolution, so retrying only burns a full rebuild
  /// before dying the same way. Exposed as a static so the classifier
  /// can be unit-tested without spawning build_runner (same seam as
  /// [analyzeReportsError]).
  static bool reportsPubResolutionError(String buildOutput) =>
      buildOutput.contains('version solving failed') ||
      buildOutput.contains('No pubspec.yaml found for package');

  /// The two markers `SpecLibrary.emitLibrary` wraps EVERY emission in —
  /// the only comment lines a registrar written by this generator can
  /// carry (issue #1953).
  static const String _generatedHeaderMarker = '// GENERATED - DO NOT EDIT';
  static const String _generatedTrailerMarker = '// END GENERATED';

  /// Issue #1953: whether [content] is a HAND-AUTHORED Hive registrar —
  /// a curated placeholder the refresh must refuse to rewrite instead of
  /// clobbering it and failing the build at the combining builder.
  ///
  /// The generator's emission shape is exact: wrapped in
  /// `_generatedHeaderMarker` … `_generatedTrailerMarker`, import
  /// directives without combinators — except a single `hide` clause on
  /// the `package:zuraffa/zuraffa.dart` barrel import the registrar
  /// gained in #2008 (see [_isGeneratorBarrelHideLine]) — and always the
  /// `part 'hive_registrar.g.dart';` directive its merge logic and the
  /// `.g.dart` flow are built around. Anything else the generator never
  /// emits — any other comment, any other `hide`/`show`/`as` combinator,
  /// a missing part or marker wrap — means the file is hand-owned (the
  /// same ownership principle as the `# zfa:generated` build.yaml header:
  /// edit anything and you own the file).
  static bool registrarIsHandAuthored(String content) {
    final hasPart = RegExp(
      r"""^\s*part\s+['"]hive_registrar\.g\.dart['"]\s*;""",
      multiLine: true,
    ).hasMatch(content);
    if (!hasPart) return true;

    final contentful = <String>[];
    for (final rawLine in content.split('\n')) {
      if (rawLine.trim().isNotEmpty) contentful.add(rawLine.trim());
    }
    final hasHeader =
        contentful.isNotEmpty && contentful.first == _generatedHeaderMarker;
    final hasTrailer =
        contentful.isNotEmpty && contentful.last == _generatedTrailerMarker;
    // Every emission carries BOTH markers; a half-wrapped or unwrapped file
    // was not written by this generator.
    if (!hasHeader || !hasTrailer) return true;
    for (var i = 1; i < contentful.length - 1; i++) {
      final line = contentful[i];
      if (line.startsWith('//') || line.startsWith('/*')) return true;
      if (RegExp(r'^(?:import|export)\b.*\s(as|hide|show)\s').hasMatch(line)) {
        // Issue #2008: the registrar generator now hides the adapter
        // entities' own symbols from the barrel import it always emits
        // (the #942 mechanism) — a `hide` clause on exactly
        // `package:zuraffa/zuraffa.dart` is generated shape, not
        // curation. Every other combinator (show/as, or any combinator
        // on any other import or export, including the flutter barrel)
        // remains content this generator never emits.
        if (!_isGeneratorBarrelHideLine(line)) return true;
      }
    }
    return false;
  }

  /// Issue #2008: the one combinator shape the registrar generator emits —
  /// `import 'package:zuraffa/zuraffa.dart' hide A, B;` with a sorted
  /// comma-separated identifier list and nothing else on the line.
  static final RegExp _generatorBarrelHideLine = RegExp(
    r"""^import\s+'package:zuraffa/zuraffa\.dart'\s+hide\s+[A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*\s*;\s*$""",
  );

  static bool _isGeneratorBarrelHideLine(String line) =>
      _generatorBarrelHideLine.hasMatch(line);

  /// One build invocation result: the exit code plus the streamed
  /// stdout+stderr (echoed live AND captured, so the retry decision can
  /// classify the failure — issue #1303 — without changing what the
  /// user sees: every line still prints the moment it arrives).
  Future<_BuildOutput> _runBuild() async {
    // `--delete-conflicting-outputs` was removed in build_runner 2.16.0 and
    // emits a "These options have been removed" warning on every invocation.
    // build_runner now resolves conflicting outputs via the build cache, so
    // the flag is no longer needed.
    final args = <String>['run', 'build_runner', 'build'];

    final process = await Process.start('dart', args);
    final buffer = StringBuffer();
    // Stream live (the inheritStdio behavior the output contract relies
    // on) while capturing for the failure classification (issue #1303).
    final stdoutDone = process.stdout
        .transform(systemEncoding.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          buffer.writeln(line);
          print(line);
        })
        .asFuture<void>();
    final stderrDone = process.stderr
        .transform(systemEncoding.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          buffer.writeln(line);
          // Stderr stays on the stderr fd — the inheritStdio behavior
          // scripts/CI grepping `zfa build` stderr rely on.
          stderr.writeln(line);
        })
        .asFuture<void>();
    final exitCode = await process.exitCode;
    await Future.wait([stdoutDone, stderrDone]);
    return _BuildOutput(exitCode: exitCode, output: buffer.toString());
  }

  Future<void> _cleanBuildCache() async {
    print('🧹 Cleaning build cache...');
    final cacheDir = Directory('.dart_tool/build');
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
      print('   Deleted .dart_tool/build');
    }
  }

  /// Counts scaffolded entity directories under `lib/src/domain/entities`.
  @visibleForTesting
  Future<int> countEntities({String? projectRoot}) async {
    final entitiesPath = projectRoot != null
        ? p.join(projectRoot, 'lib/src/domain/entities')
        : 'lib/src/domain/entities';
    final entitiesDir = Directory(entitiesPath);
    if (!await entitiesDir.exists()) return 0;

    int count = 0;
    await for (final entity in entitiesDir.list()) {
      if (entity is Directory) {
        final entityName = entity.path.split('/').last;
        final dartFile = File('${entity.path}/$entityName.dart');
        if (await dartFile.exists()) {
          count++;
        }
      }
    }
    return count;
  }

  /// Counts `.dart` files under `lib/`.
  @visibleForTesting
  Future<int> countDartFiles({String? projectRoot}) async {
    final libPath = projectRoot != null ? p.join(projectRoot, 'lib') : 'lib';
    final libDir = Directory(libPath);
    if (!await libDir.exists()) return 0;

    int count = 0;
    await for (final entity in libDir.list(recursive: true)) {
      if (entity is File && entity.path.endsWith('.dart')) {
        count++;
      }
    }
    return count;
  }
}

/// The analyzer severity buckets parsed from one `dart analyze` output
/// (issue #1035): the gate needs the per-severity magnitudes, not just a
/// boolean, so info-only trees can pass with an honest note while
/// error/warning trees fail with the exact counts.
@immutable
class AnalyzerIssueCounts {
  const AnalyzerIssueCounts({
    required this.errors,
    required this.warnings,
    required this.infos,
  });

  final int errors;
  final int warnings;
  final int infos;

  /// Info lints are style, not compilation (issue #1035): the gate's
  /// blocking set is error/warning only.
  bool get blocksGate => errors > 0 || warnings > 0;

  @override
  String toString() =>
      'AnalyzerIssueCounts(errors: $errors, warnings: $warnings, '
      'infos: $infos)';
}

/// One `build_runner` invocation's captured verdict (issue #1303): the
/// child's exit code plus its full streamed stdout+stderr, captured ONLY
/// for the failure classification (resolution vs everything else) that
/// decides the clean-cache retry. The visible output is unchanged —
/// every line still prints the moment it arrives.
@immutable
class _BuildOutput {
  const _BuildOutput({required this.exitCode, required this.output});

  final int exitCode;
  final String output;
}
