import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../config/zfa_config.dart';

import 'package:zuraffa_core/zuraffa_core.dart';
import '../core/dependencies/dependency_wirer.dart';
import '../core/dependencies/generated_import_scanner.dart';
import '../core/dependencies/pubspec_auto_add.dart';
import '../core/plugin_system/capability_invocation_wrapper.dart';
import '../core/project/receipt_store.dart';
import '../models/generated_file.dart';
import '../package/package_mode.dart';
import '../plugins/app_shell/builders/app_shell_builder.dart';
import '../skin/builders/skin_contract_kit_builder.dart';
import '../skew/skew_contract.dart';
import '../utils/file_utils.dart';
import '../utils/project_flavor.dart';
import '../core/project/project_root.dart';
import '../version.dart';

/// `zfa app shell` — generates the app-shell glue files for a zfa-only
/// Flutter app.
///
/// Emits three files that wire the generated DI tree and routing tree
/// into a runnable Flutter app:
///
///  * `lib/main.dart` — `void main()` → `await setupDependencies()` →
///    `runApp(const <shellWidgetName>())`.
///  * `<outputDir>/app/<shellStem>.dart` — the `<shellWidgetName>` widget
///    (`MaterialApp.router` bound to [appRouter]). Both derive from the
///    target package name (issue #1465); `my_app` keeps the legacy
///    `my_app.dart` / `MyApp`.
///  * `<outputDir>/routing/app_router.dart` —
///    `final GoRouter appRouter = GoRouter(routes: getAllRoutes());`.
///
/// The `app/` and `routing/` glue files land under `--output` (default
/// `lib/src`, and it must be under `lib/` so `main.dart`'s `package:`
/// imports resolve).
///
/// This closes the last hand-written gap in the zfa-only workflow:
/// after `zfa setup` + `zfa entity create` + `zfa make` + `zfa build`
/// + this command, a full app compiles and runs with zero hand-written
/// Dart. See issue #345.
///
/// The command refuses to overwrite an existing `lib/main.dart` unless
/// `--force` is passed (user apps often customize main with error
/// zones, observability, or `WidgetsFlutterBinding.ensureInitialized()`
/// calls). The shell file and `app_router.dart` are pure glue and are
/// always overwritten.
class AppShellCommand extends Command<void> {
  AppShellCommand({
    FileSystem? fileSystem,
    AppShellBuilder? builder,
    PubspecProcessRunner? processRunner,
  }) : _fileSystem = fileSystem ?? const DefaultFileSystem(),
       _builder = builder ?? const AppShellBuilder(),
       _processRunner = processRunner {
    argParser
      ..addFlag('dry-run', negatable: false, help: 'Preview without writing')
      ..addFlag(
        'force',
        abbr: 'f',
        negatable: false,
        help: 'Overwrite an existing lib/main.dart',
      )
      ..addFlag('verbose', abbr: 'v', negatable: false, help: 'Verbose output')
      ..addFlag(
        'mock',
        negatable: false,
        help:
            'Emit a mock-mode hint in main.dart (the mock-vs-real decision '
            'is made at DI-generation time via `zfa di <Entity> --use-mock`; '
            'this flag only adds a documenting comment).',
      )
      ..addFlag(
        'xray',
        negatable: false,
        help:
            'Wire the X-Ray bridge server into main.dart (debug mode) and wrap the shell widget in XRayScope. Defaults to the xray key in .zfa.json plugins.defaults. Emits the <outputDir>/xray/xray_decks.dart barrel so the import in main.dart always resolves.',
      )
      ..addFlag(
        'skin-audit',
        negatable: false,
        help:
            'Mount the runtime skin-contract auditor (issue #1102): the '
            'GoRouter carries the SkinRouteContractObserver (route '
            'contract from getAllRoutes(), navigator root conforms by '
            'construction) and the shell widget wraps the router in the '
            'SkinAuditChrome violation banner via MaterialApp.builder '
            '(debug-only). Emits the <outputDir>/skin/'
            'skin_contract_auditor.dart kit when missing (hand edits are '
            'preserved).',
      )
      ..addFlag(
        'zuraffa-app',
        negatable: false,
        help:
            'Mount the CERTIFIED app shell (issue #1260): the shell file '
            'builds ZuraffaApp — the skin lane\'s certified shell '
            '(route-contract observer + audit bus + violation chrome in '
            'one place, package:zuraffa_ui) — with the generated GoRouter '
            'tree functional beneath it via Router.withConfig. Requires '
            'the target pubspec to declare zuraffa_ui (refused with the '
            'exact remedy otherwise).',
      )
      ..addOption('title', help: 'Application title (default: "Zuraffa App")')
      ..addOption(
        'output',
        abbr: 'o',
        help:
            'Output directory (project-root-relative, must be under lib/) '
            'for the src/ glue files (default: lib/src; the main.dart '
            'entrypoint always lands at lib/main.dart).',
        defaultsTo: 'lib/src',
      )
      ..addOption(
        'root',
        help:
            'Project root to generate the app shell in (default: current '
            'directory). Lets tests run against an explicit sandbox instead '
            'of relying on the process working directory.',
      );
  }

  final FileSystem _fileSystem;
  final AppShellBuilder _builder;

  /// Issue #1265: the `pub add` spawner for the mechanical auto-add of
  /// the packages the shell emits imports for (go_router). Injectable so
  /// tests stay hermetic (the doctor `ZfaProcessRunner` convention);
  /// null delegates to the default `Process.run` spawner.
  final PubspecProcessRunner? _processRunner;

  @override
  String get name => 'shell';

  @override
  String get description =>
      'Generate the app shell (main.dart + shell widget + app_router.dart)';

  @override
  String get invocation => 'zfa app shell [options]';

  @override
  Future<void> run() async {
    final dryRun = argResults!['dry-run'] as bool;
    final force = argResults!['force'] as bool;
    final verbose = argResults!['verbose'] as bool;
    final mock = argResults!['mock'] as bool;
    final title = argResults!['title'] as String?;
    final outputDir = argResults!['output'] as String;
    final xrayFlag = argResults!['xray'] as bool? ?? false;
    final skinAudit = argResults!['skin-audit'] as bool? ?? false;
    final zuraffaApp = argResults!['zuraffa-app'] as bool? ?? false;

    // --output must live under lib/: main.dart (always at lib/main.dart)
    // imports the glue files via package: URIs, which only resolve inside
    // lib/. Reject anything else instead of silently emitting a main.dart
    // whose imports point at files that were never written.
    final normalizedOutput = p.normalize(outputDir);
    final insideLib =
        normalizedOutput == 'lib' || p.isWithin('lib', normalizedOutput);
    if (!insideLib) {
      throw AppShellException(
        'Invalid --output "$outputDir": the src/ glue files must live '
        'under lib/ so main.dart can import them via package: URIs.\n'
        '   Use a path like "lib/src" (default) or "lib/custom".',
      );
    }

    final projectRoot =
        (argResults!['root'] as String?) ?? ProjectRoot.safeCurrentPath();

    // Spec 025 (FR-003): package-mode projects never get an app shell —
    // main.dart/the app shell/app_router.dart are app artifacts. A package
    // contributes architecture through its registrar + module instead.
    if (PackageMode.isEnabled(projectRoot)) {
      throw AppShellException(
        'Cannot generate an app shell in a Zuraffa package '
        '($projectRoot carries the `zfa.package_mode` marker).\n'
        '   Packages contribute architecture via their package registrar '
        'and runtime module — the consuming app owns the shell.',
      );
    }

    final config = ZfaConfig.load(projectRoot: projectRoot);
    final xray = xrayFlag || (config?.xrayByDefault ?? false);

    // Issue #1197: --skin-audit emits imports of package:zuraffa/skin.dart.
    // When the target's resolved core predates the skin barrel, refuse
    // up front (before any file is written) with the actionable skew
    // report instead of emitting an app shell that cannot compile.
    if (skinAudit) {
      try {
        SkewContract.requireSurfaces(
          projectRoot: projectRoot,
          command: 'zfa app shell --skin-audit',
          requiredUris: ['skin.dart'],
        );
      } on VersionSkewException catch (e) {
        throw AppShellException(e.toString());
      }
    }

    // Issue #1197: --xray emits an import of the core-internal
    // XRayOverlayState registry (src/plugins/xray/xray_overlay.dart,
    // spec 036) — also post-v6.1.0. Same two-end floor, same refusal.
    if (xray) {
      try {
        SkewContract.requireSurfaces(
          projectRoot: projectRoot,
          command: 'zfa app shell --xray',
          requiredUris: ['src/plugins/xray/xray_overlay.dart'],
        );
      } on VersionSkewException catch (e) {
        throw AppShellException(e.toString());
      }
    }

    final pubspecPath = p.join(projectRoot, 'pubspec.yaml');
    final pubspecFile = File(pubspecPath);
    if (!await _fileSystem.exists(pubspecPath) && !pubspecFile.existsSync()) {
      throw AppShellException(
        'No pubspec.yaml found at $pubspecPath.\n'
        '   Run `zfa app shell` from the root of a Flutter/Dart project.',
      );
    }

    final pubspecContent = await _fileSystem.read(pubspecPath);

    // Issue #1260: the certified shell emits an import of
    // package:zuraffa_ui/zuraffa_ui.dart. When the target's pubspec does
    // not declare zuraffa_ui, that import cannot resolve: refuse up front
    // (before any file is written) with the actionable remedy instead of
    // emitting an app that cannot compile (#938 errors-are-an-API
    // discipline). Deterministic: the check only READS the pubspec.
    // This preflight intentionally precedes the pure-Dart return so an
    // explicitly requested --zuraffa-app is rejected with its required
    // dependency remedy instead of being silently skipped.
    if (zuraffaApp) {
      YamlNode? doc;
      try {
        doc = loadYaml(pubspecContent);
      } on YamlException {
        doc = null;
      }
      final dependencies = doc is YamlMap ? doc['dependencies'] : null;
      final declaresZuraffaUi = dependencies is YamlMap
          ? dependencies.containsKey('zuraffa_ui')
          : false;
      if (!declaresZuraffaUi) {
        throw AppShellException(
          'The certified shell requires the skin lane\'s certified '
          'dependency (issue #1260).\n'
          '   pubspec.yaml does not declare zuraffa_ui, and --zuraffa-app '
          'emits `import \'package:zuraffa_ui/zuraffa_ui.dart\';` — an '
          'import that would die at compile.\n'
          '   --> fix: flutter pub add zuraffa_ui',
        );
      }
    }

    // #512: the app shell wires a Flutter `MaterialApp.router` entrypoint and
    // depends on zuraffa_flutter. In a pure-Dart target package (pubspec.yaml
    // without a `flutter:` dependency) emitting main.dart/the shell/app_router.dart
    // breaks `dart analyze` (Constitution VII: Engine Purity). Skip with a clear
    // warning. (No pubspec found => unknown flavor => preserve historical
    // Flutter generation.)
    final flavor = await detectProjectFlavor(projectRoot, _fileSystem);
    if (flavor == ProjectFlavor.pureDart) {
      print(
        '⚠️ Skipping app-shell generation: target project is a pure-Dart '
        'package (no `flutter:` in pubspec.yaml). The app shell wires a '
        'Flutter `MaterialApp.router` and depends on zuraffa_flutter '
        '(Constitution VII: Engine Purity). Run `zfa app shell` inside a '
        'Flutter project.',
      );
      return;
    }

    final appName = AppShellBuilder.parseAppName(pubspecContent);
    if (appName == null || !RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(appName)) {
      throw AppShellException(
        'Could not parse a valid Dart package name from $pubspecPath.\n'
        '   Expected a top-level `name: <identifier>` field.',
      );
    }

    // Validate the generated DI + routing barrels exist. The shell cannot
    // compile without setupDependencies() and getAllRoutes(); pointing the
    // user at the right `zfa` command is the actionable error.
    final diIndexPath = p.join(projectRoot, outputDir, 'di', 'index.dart');
    final routingIndexPath = p.join(
      projectRoot,
      outputDir,
      'routing',
      'index.dart',
    );

    // Read the DI barrel once and verify it actually *declares*
    // `setupDependencies` (not just mentions the name in a comment or
    // re-export). Issue #370: the old check only asserted the file
    // contained the substring `setupDependencies`, so a signature
    // mismatch between the shell's no-arg call and the DI's
    // `setupDependencies(GetIt getIt)` declaration slipped through to
    // `flutter analyze`. Detecting the real declaration here lets us
    // mirror its signature in main.dart and fail loudly at generation
    // time when the declaration is missing or unparseable.
    final diExists = await _fileSystem.exists(diIndexPath);
    final diIndexContent = diExists ? await _fileSystem.read(diIndexPath) : '';
    final diHasDeclaration = AppShellBuilder.hasSetupDependenciesDeclaration(
      diIndexContent,
    );
    if (!diExists || !diHasDeclaration) {
      throw AppShellException(
        '$diIndexPath does not declare setupDependencies(...).\n'
        '   Generate DI first:  zfa di <Entity>   (or `zfa make <Entity> '
        '--with=di`).',
      );
    }
    final diTakesGetIt = AppShellBuilder.setupDependenciesTakesGetIt(
      diIndexContent,
    );
    final diIsAsync = AppShellBuilder.setupDependenciesIsAsync(diIndexContent);

    final routingMissing =
        !await _fileSystem.exists(routingIndexPath) ||
        !(await _fileSystem.read(routingIndexPath)).contains('getAllRoutes');
    if (routingMissing) {
      throw AppShellException(
        '$routingIndexPath does not export getAllRoutes().\n'
        '   Generate routes first:  zfa route <Entity>   (or `zfa make '
        '<Entity> --with=route`).',
      );
    }

    if (verbose) {
      print('🚀 Generating app shell for package "$appName"...');
      print('   output:  $outputDir');
      print('   title:   ${title ?? "Zuraffa App"}');
      print('   mock:    $mock');
      print(
        '   di:      setupDependencies(${diTakesGetIt ? 'GetIt getIt' : ''})'
        '${diIsAsync ? ' async' : ''} -> main.dart calls '
        '${diIsAsync ? 'await ' : ''}'
        'setupDependencies(${diTakesGetIt ? 'GetIt.instance' : ''})',
      );
    }

    final files = <GeneratedFile>[];

    // Issue #1265: the exact sources this run emits — the pubspec gap
    // post-pass below diffs the package: imports they carry against the
    // target's declared dependencies. In-memory (not re-read from disk)
    // so --dry-run previews the same gap the real run would heal.
    final emittedSources = <String>[];

    // 1. lib/src/routing/app_router.dart — pure glue, always overwritten.
    final appRouterPath = p.join(
      projectRoot,
      outputDir,
      'routing',
      'app_router.dart',
    );
    // #1673: the day-zero placeholder's AppBar shows the shell title.
    final appRouterContent = _builder.buildAppRouter(
      skinAudit: skinAudit,
      title: title,
    );
    emittedSources.add(appRouterContent);
    files.add(
      await FileUtils.writeFile(
        appRouterPath,
        appRouterContent,
        'app_router',
        force: true,
        dryRun: dryRun,
        verbose: verbose,
        fileSystem: _fileSystem,
      ),
    );

    // 2. the name-derived shell widget — pure glue, always overwritten.
    // Issue #1465: the file stem and class derive from the package name
    // (zik_zak → zik_zak.dart / ZikZakApp); `my_app` collapses to the
    // legacy literals. A shell written by an older zfa still lives at the
    // old fixed my_app.dart — never deleted or silently overwritten; the
    // notice below names it so the user can clean it up.
    final naming = AppShellNaming.fromAppName(appName);
    final shellStem = naming.stem;
    final shellWidget = naming.widgetClass;
    final myAppPath = p.join(projectRoot, outputDir, 'app', '$shellStem.dart');
    final myAppContent = _builder.buildMyApp(
      title: title,
      naming: naming,
      xray: xray,
      skinAudit: skinAudit,
      zuraffaApp: zuraffaApp,
    );
    emittedSources.add(myAppContent);
    files.add(
      await FileUtils.writeFile(
        myAppPath,
        myAppContent,
        shellStem,
        force: true,
        dryRun: dryRun,
        verbose: verbose,
        fileSystem: _fileSystem,
      ),
    );

    // 2d. <outputDir>/skin/skin_contract_auditor.dart — the runtime
    //     skin-contract auditor kit (issue #1102). Only emitted when
    //     --skin-audit is set so the shell/app_router imports resolve;
    //     existing kits are preserved (the #1005 hand-written-seam
    //     precedent — hand edits survive regeneration; --force
    //     regenerates main.dart but never needs a different kit).
    if (skinAudit) {
      final skinKitPath = p.join(
        projectRoot,
        outputDir,
        SkinContractKitBuilder.kitDir,
        SkinContractKitBuilder.kitFileName,
      );
      final skinKitExists = await _fileSystem.exists(skinKitPath);
      if (!skinKitExists) {
        final skinKitContent = const SkinContractKitBuilder().build();
        emittedSources.add(skinKitContent);
        files.add(
          await FileUtils.writeFile(
            skinKitPath,
            skinKitContent,
            'skin_contract_kit',
            force: true,
            dryRun: dryRun,
            verbose: verbose,
            fileSystem: _fileSystem,
          ),
        );
      } else if (verbose) {
        print('  skipped: $skinKitPath already exists (hand edits preserved).');
      }
    }

    // 2b. <outputDir>/xray/xray_decks.dart - X-Ray Control Deck
    // registration barrel. Only emitted when --xray is set so the
    // import in main.dart resolves. Existing barrels are preserved
    // unless --force is passed (zfa xray deck appends to it over
    // time and we must not clobber those registrations).
    if (xray) {
      final xrayDecksPath = p.join(
        projectRoot,
        outputDir,
        'xray',
        'xray_decks.dart',
      );
      final xrayDecksExists = await _fileSystem.exists(xrayDecksPath);
      if (!xrayDecksExists) {
        final decksContent = _builder.buildXRayDecksBarrel();
        emittedSources.add(decksContent);
        files.add(
          await FileUtils.writeFile(
            xrayDecksPath,
            decksContent,
            'xray_decks',
            force: true,
            dryRun: dryRun,
            verbose: verbose,
            fileSystem: _fileSystem,
          ),
        );
      } else if (verbose) {
        print(
          '  skipped: $xrayDecksPath already exists (use --force to overwrite).',
        );
      }

      // 2c. lib/xray_bridge_launcher_stub.dart — the web-safe default
      //     branch of the conditional import in main.dart (issue #469).
      //     Without this file the emitted `import 'xray_bridge_launcher_
      //     stub.dart'` never resolves and the generated app cannot
      //     analyze/build on any platform. Existing stubs are preserved
      //     (idempotent leaf file; `--force` regenerates main.dart but
      //     never needs a different stub).
      final stubPath = p.join(
        projectRoot,
        'lib',
        'xray_bridge_launcher_stub.dart',
      );
      final stubExists = await _fileSystem.exists(stubPath);
      if (!stubExists) {
        final stubContent = _builder.buildXRayBridgeLauncherStub();
        emittedSources.add(stubContent);
        files.add(
          await FileUtils.writeFile(
            stubPath,
            stubContent,
            'xray_bridge_launcher_stub',
            force: true,
            dryRun: dryRun,
            verbose: verbose,
            fileSystem: _fileSystem,
          ),
        );
      } else if (verbose) {
        print(
          '  skipped: $stubPath already exists (use --force to overwrite).',
        );
      }
    }

    // 3. lib/main.dart — entrypoint; respect --force like every other glue
    //    file but print a clearer message when skipping. Issue #626: the
    //    untouched flutter-create Hello-World stub (`MainApp` + 'Hello
    //    World') is scaffolder output, not user customization — the shell
    //    replaces it without --force so the documented upgrade of the
    //    day-zero minimal shell completes with the verbatim Next Steps.
    final mainPath = p.join(projectRoot, 'lib', 'main.dart');
    final mainExists = await _fileSystem.exists(mainPath);
    var replacingHelloWorldStub = false;
    if (mainExists && !force) {
      final existingMain = await _fileSystem.read(mainPath);
      replacingHelloWorldStub = AppShellBuilder.isFlutterCreateHelloWorldStub(
        existingMain,
      );
    }
    final coreImport = flavor == ProjectFlavor.flutter
        ? 'package:zuraffa_flutter/zuraffa_flutter.dart'
        : 'package:zuraffa/zuraffa.dart';
    final mainContent = _builder.buildMain(
      appName: appName,
      naming: naming,
      mockHint: mock,
      outputDir: outputDir,
      diTakesGetIt: diTakesGetIt,
      diIsAsync: diIsAsync,
      xray: xray,
      coreImport: coreImport,
    );
    emittedSources.add(mainContent);
    files.add(
      await FileUtils.writeFile(
        mainPath,
        mainContent,
        'main',
        force: force || replacingHelloWorldStub,
        dryRun: dryRun,
        verbose: verbose,
        fileSystem: _fileSystem,
      ),
    );

    _logSummary(files, dryRun: dryRun, verbose: verbose);

    // SPEC 1132 / EPIC 1 lane 3 (issue #1138 family): `zfa app shell` is
    // a standalone generation path — it ships a proof.v1 receipt
    // before reporting success, so `zfa proof check` can fail the tree
    // on drift. The #996 contract: best-effort on the success path ONLY
    // (a receipt failure never flips a green verb red), no receipt on
    // dry-run, and only for artifacts this run actually wrote
    // (created/overwritten — #769: no artifact, no receipt).
    if (!dryRun) {
      try {
        final receiptFiles = <GenerationReceiptFile>[];
        for (final file in files) {
          if (file.action != 'created' && file.action != 'overwritten') {
            continue;
          }
          final onDisk = File(file.path);
          if (!onDisk.existsSync()) continue;
          final bytes = onDisk.readAsBytesSync();
          receiptFiles.add(
            GenerationReceiptFile(
              path: _relativeToRoot(file.path),
              action: file.action,
              sha256: crypto.sha256.convert(bytes).toString(),
              bytes: bytes.length,
              snapshot: bytes.length <= ReceiptStore.maxSnapshotBytes
                  ? onDisk.readAsStringSync()
                  : null,
            ),
          );
        }
        receiptFiles.sort((a, b) => a.path.compareTo(b.path));
        if (receiptFiles.isNotEmpty) {
          final runHash = CapabilityInvocationWrapper.computeRunHash(
            files: receiptFiles,
            entity: appName,
            methodset: const [],
          );
          await ReceiptStore(projectRoot: projectRoot).saveCapability(
            GenerationReceipt(
              command: 'app shell',
              target: appName,
              repro: 'zfa app shell',
              at: DateTime.now().toUtc(),
              generatorVersion: version,
              input: {
                'entity': appName,
                'output': outputDir,
                'force': force,
                'mock': mock,
                'title': title,
                'xray': xray,
                'skinAudit': skinAudit,
                'zuraffaApp': zuraffaApp,
              },
              files: receiptFiles,
              plugin: 'app',
              capability: 'shell',
              entity: appName,
              methodset: const [],
              runHash: runHash,
            ),
          );
        }
      } catch (e, st) {
        st.toString();

        // Best-effort (#996): the artifacts exist; never fail here.
        stderr.writeln('⚠️  app shell receipt not written: $e');
      }
    }

    if (mainExists && !force && !dryRun) {
      if (replacingHelloWorldStub) {
        print(
          '\nℹ️  lib/main.dart was the flutter-create Hello-World stub '
          '— replaced by the zfa shell (issue #626).',
        );
      } else {
        print(
          '\nℹ️  lib/main.dart already exists — skipped (use --force to '
          'overwrite). $shellStem.dart and app_router.dart were regenerated.',
        );
      }
    }

    // Issue #1465 migration: a shell generated by an older zfa lives at
    // the old fixed `my_app.dart` path. Regeneration now writes the
    // name-derived file; the legacy file is user-facing surface main.dart
    // may still import, so it is never deleted or silently overwritten —
    // the notice names it and leaves the decision to the user.
    if (shellStem != 'my_app' &&
        !dryRun &&
        await _fileSystem.exists(
          p.join(projectRoot, outputDir, 'app', 'my_app.dart'),
        )) {
      print(
        '\nℹ️  Found the legacy app shell at ${p.join(outputDir, 'app', 'my_app.dart')} '
        '(written by an older zfa). The new shell is '
        '${p.join(outputDir, 'app', '$shellStem.dart')}. The legacy file '
        'was left untouched — delete it (and update lib/main.dart) once '
        'nothing imports it.',
      );
    }

    // Issue #1265 — the shell DECLARES the imports it emits. The router
    // builder hard-requires go_router (app_router.dart imports
    // package:go_router), yet a stock consumer project's pubspec may not
    // declare it — the shell's own output would not compile. Diff the
    // package: imports of the emitted sources against the target pubspec
    // and auto-add the hosted gap via one `<flutter|dart> pub add`
    // invocation; when that is impossible, surface the same
    // `⚠️ doesn't declare … --> fix:` diagnostic `zfa make` prints.
    // --dry-run only previews the gap (no mutation, no spawned process).
    final importedPackages = GeneratedImportScanner.extractPackageImports(
      emittedSources,
      hostPackage: appName,
    ).toList()..sort();
    final missingPackages = GeneratedImportScanner.missingFromPubspec(
      pubspecContent,
      importedPackages,
    ).toList()..sort();
    final isFlutterTarget = DependencyWirer.isFlutterProject(pubspecContent);
    final hostedMissing =
        missingPackages
            .where((name) => !GeneratedImportScanner.isSdkPackage(name))
            .toList()
          ..sort();

    var pubsyncAutoAdded = const <String>[];
    if (!dryRun && hostedMissing.isNotEmpty) {
      final outcome = await PubspecAutoAdd.add(
        projectRoot: projectRoot,
        packages: hostedMissing,
        isFlutter: isFlutterTarget,
        runner: _processRunner,
      );
      pubsyncAutoAdded = outcome.added;
      if (outcome.added.isNotEmpty) {
        for (final line in PubspecGapReporter.successLines(
          added: outcome.added,
          commandLine: outcome.commandLine!,
        )) {
          print(line);
        }
      }
    }

    final addedSet = pubsyncAutoAdded.toSet();
    final remainingPackages =
        missingPackages.where((name) => !addedSet.contains(name)).toList()
          ..sort();
    if (remainingPackages.isNotEmpty) {
      final remainingHosted = remainingPackages
          .where((name) => !GeneratedImportScanner.isSdkPackage(name))
          .toList();
      final remainingSdk = remainingPackages
          .where(GeneratedImportScanner.isSdkPackage)
          .toList();
      for (final line in PubspecGapReporter.gapWarningLines(
        missing: remainingPackages,
        pubAddOneLiner: GeneratedImportScanner.pubAddOneLiner(
          missing: remainingHosted,
          isFlutter: isFlutterTarget,
        ),
        sdkMissingPackages: remainingSdk,
      )) {
        print(line);
      }
    }

    if (!dryRun) {
      print('\n\u2705 App shell generated.');
      if (xray) {
        print(
          '   \u{1FA7B} X-Ray bridge wired: server starts in debug mode, '
          '$shellWidget wrapped in XRayScope.',
        );
        print(
          '   Run `zfa xray deck --entity <Entity>` to populate the Control Deck barrel.',
        );
      }
      print('\n\u2500\u2500 Next steps \u2500\u2500');
      print('   flutter run   # or `flutter build apk` / `dart run`');
    }
  }

  /// Project-relative POSIX path (the make-path receipt convention,
  /// shared with CapabilityInvocationWrapper's normalization): the
  /// digest-and-path contract `zfa proof check` re-derives.
  String _relativeToRoot(String path) {
    if (path.isEmpty) return path;
    final root =
        (argResults!['root'] as String?) ?? ProjectRoot.safeCurrentPath();
    final relative = p.isAbsolute(path) ? p.relative(path, from: root) : path;
    return relative.replaceAll('\\', '/');
  }

  void _logSummary(
    List<GeneratedFile> files, {
    required bool dryRun,
    required bool verbose,
  }) {
    if (dryRun) {
      print('\n📋 Dry run — would write:');
      for (final f in files.where((f) => f.action != 'skipped')) {
        print('   ${f.path}');
      }
      return;
    }

    final created = files.where((f) => f.action == 'created').length;
    final overwritten = files.where((f) => f.action == 'overwritten').length;
    final skipped = files.where((f) => f.action == 'skipped').length;

    if (created > 0) print('  ✨ Created: $created file(s)');
    if (overwritten > 0) print('  📝 Overwritten: $overwritten file(s)');
    if (skipped > 0) print('  ⏭ Skipped: $skipped file(s)');

    if (verbose) {
      for (final file in files) {
        final prefix = switch (file.action) {
          'created' => '  ✨',
          'overwritten' => '  📝',
          'deleted' => '  🗑',
          _ => '  ⏭',
        };
        if (file.action != 'skipped') print('$prefix ${file.path}');
      }
    }
  }
}

/// Top-level `app` command group: `zfa app shell`.
///
/// Introduced in #345 so future app-level generators (e.g. `zfa app
/// theme`, `zfa app icons`) have a natural home.
class AppCommand extends Command<void> {
  AppCommand() {
    addSubcommand(AppShellCommand());
  }

  @override
  String get name => 'app';

  @override
  String get description =>
      'App-level generators (shell, theme, …). Currently exposes `shell`.';
}

/// Thrown when `zfa app shell` cannot proceed because of a missing
/// prerequisite (no pubspec.yaml, no `setupDependencies()`, no
/// `getAllRoutes()`, etc.).
///
/// The CLI runner's catch-all prints the message and exits 1; tests using
/// `runCapturing` catch it without terminating the isolate. Mirrors the
/// `MakeCommandException` pattern in `make_command.dart`.
class AppShellException implements Exception {
  final String message;

  const AppShellException(this.message);

  @override
  String toString() => message;
}
