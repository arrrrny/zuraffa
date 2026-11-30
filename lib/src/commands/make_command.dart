import 'dart:convert';
import 'dart:io';
import 'dart:async';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;
import 'package:path/path.dart' as p;
// Show-listed: the zorphy barrel also exports PluginRegistry and
// PluginContext, which collide with zuraffa's own plugin-system types.
import 'package:zorphy/zorphy.dart'
    show EntityConfig, EntityCreator, FieldDefinition;

import '../plugins/skin/vocabulary/composite_scaffolder.dart';
import '../plugins/skin/vocabulary/ui_node_registry.dart';
import '../config/zfa_config.dart';
import '../cli/plugin_loader.dart';
import '../core/branding/branding_writer.dart';
import '../core/dependencies/generated_import_scanner.dart';
import '../core/dependencies/pubspec_auto_add.dart';
import '../core/dependencies/pubspec_zuraffa_ensure.dart';
import '../core/plugin_system/plugin_interface.dart';
import '../core/plugin_system/plugin_context.dart';
import '../core/project/project_root.dart';
import '../core/plugin_system/plugin_registry.dart';
import '../core/plugin_system/plugin_manager.dart';
import '../engine/engine_checker.dart';
import '../engine/engine_receipt_writer.dart';
import '../feature_flags/feature_flag.dart';
import '../feature_flags/feature_flag_config.dart';
import '../models/generated_file.dart';
import '../plugins/provider/provider_receipt.dart';
import '../plugins/provider/provider_verifier.dart';
import '../plugins/repository/plan/repository_emission_plan.dart';
import '../plugins/repository/repository_plugin.dart';
import '../plugins/mock/services/mock_certification.dart';
import '../plugins/usecase/usecase_expectation_post_pass.dart';
import '../utils/entity_field_resolver.dart';
import '../utils/string_utils.dart';
import '../utils/framework_export_surface.dart';
import '../utils/id_gate_diagnostic.dart';
import '../cli/exit_protocol.dart';

/// Command to run multiple plugins explicitly.
/// Usage: `zfa make <Name> <plugin1> <plugin2> ... [flags]`
/// Example: `zfa make User route di --force`
class MakeCommand extends Command<void> {
  static const String fixedOutputDir = 'lib/src';

  /// Plugins that build a persisted/root CRUD surface around an entity.
  /// Value objects (zuraffa#307) are immutable composition types — none of
  /// these apply to them, so `zfa make` drops them with a notice instead of
  /// generating dead repository/usecase/controller/presenter code.
  static const Set<String> _valueObjectRootPlugins = {
    'repository',
    'datasource',
    'usecase',
    'controller',
    'presenter',
    'view',
    'route',
    'state',
    'provider',
    'observer',
    'cache',
    'gql',
    'graphql',
    'di',
    'service',
    'api',
    'sync',
    'skin',
    'test', // value objects generate no usecases, so there are no usecase tests to emit
  };

  /// Plugins whose generated output embeds the entity's identity in
  /// signatures (getById/update/delete params, id-typed route params,
  /// id-keyed queries, ...). Issue #508: the #307 loud no-id failure must
  /// fire only when at least one of these is active — id-NEUTRAL plugins
  /// (`test`, `mock`, `gym`, `di`, `cache`, ...) regenerate from
  /// already-generated artifacts and legitimately work for id-less
  /// entities.
  ///
  /// The named five from the issue plus every other plugin verified to
  /// emit id-typed members: service and provider (UpdateParams/DeleteParams
  /// interfaces), route and view (id-typed route params), gql/graphql
  /// (id-keyed operations), sqlite (id-keyed CRUD), api (bridges id-typed
  /// usecase params), sync (getByIds keys).
  static const Set<String> _idDependentPlugins = {
    'repository',
    'datasource',
    'usecase',
    'controller',
    'presenter',
    'service',
    'provider',
    'route',
    'view',
    'gql',
    'graphql',
    'sqlite',
    'api',
    'sync',
  };

  /// The id-dependent plugins that can generate WITHOUT a backing entity —
  /// the only companions the #2023 standalone-usecase flip may ride with
  /// (2025 review). Each entry has a no-entity generation path; `sqlite`,
  /// `gql`, `api` and `sync` are excluded because their builders import
  /// the entity file unconditionally, so a flipped run would emit imports
  /// of a file that does not exist.
  static const Set<String> _noEntityCompatiblePlugins = {
    'usecase',
    'repository',
    'datasource',
    'controller',
    'presenter',
    'service',
    'provider',
    'route',
    'view',
    'graphql',
  };

  static const Set<String> _ignoredJsonOptionKeys = {
    'domainRoot',
    'domain-root',
    'domain_root',
    'domainOutput',
    'domain-output',
    'domain_output',
    'entityOutput',
    'entity-output',
    'entity_output',
    'output',
    'output-dir',
    'output_dir',
    'useZorphy',
    'zorphy',
  };

  /// Spec 1002: plugins the engine preset hard-excludes — every
  /// Flutter-importing presentation plugin. The engine slice is pure
  /// Dart (no view, no presenter, no controller, no state, no route, no
  /// skin), so these are dropped with a notice even when a config
  /// default or an alias pulled them into the plan.
  static const Set<String> _engineExcludedPluginIds = {
    'view',
    'presenter',
    'controller',
    'state',
    'route',
    'skin',
  };

  /// Spec 1002: the default method set for `zfa make engine <Entity>`
  /// when neither `--methods` nor a `--from-json` config supplies one.
  static const List<String> _engineDefaultMethods = [
    'get',
    'getList',
    'create',
    'update',
    'delete',
  ];

  /// Issue #1185: plugin ids that make a `zfa make` run view-bearing.
  /// When the resolved plan carries any of these, the run produces
  /// presentation-layer output whose usecase bindings hang off the
  /// method set.
  static const Set<String> _viewBearingPluginIds = {
    'view',
    'presenter',
    'controller',
  };

  /// Issue #1185: the default method set for entity-backed view-bearing
  /// runs when neither `--methods` nor a `--from-json` config supplies
  /// one — the same set the presenter/controller plugins already fall
  /// back to when no method set reaches them
  /// (`['get', 'update', 'toggle']`), made authoritative in one place
  /// the way spec 1002 did for the engine preset. Applied AFTER plan
  /// resolution so it can never change the resolved plugin chain, and
  /// only for entity-backed runs: with `--no-entity` there is no entity
  /// surface to hang methods on, so the honest default stays "no entity
  /// methods" and the guarded presenter path emits the bare VPC scaffold.
  static const List<String> _viewDefaultMethods = ['get', 'update', 'toggle'];

  final PluginRegistry registry;
  late final PluginManager manager;

  MakeCommand(
    this.registry, {
    String? projectRoot,
    PubspecProcessRunner? processRunner,
  }) : _processRunner = processRunner {
    argParser.addFlag(
      'ui',
      negatable: false,
      help:
          'Scaffold a composite UI component (spec 024): node entity + '
          'renderer extension + schema registration',
    );
    final resolvedProjectRoot = projectRoot ?? _findProjectRoot();
    manager = PluginManager(
      registry: registry,
      config: ZfaConfig.load(projectRoot: resolvedProjectRoot),
      pluginConfig: PluginConfig.load(projectRoot: resolvedProjectRoot),
      projectRoot: resolvedProjectRoot,
    );
    _addCoreOptions();
    _addPluginOptions();
  }

  String _findProjectRoot() {
    // Route through ProjectRoot.find, which tolerates an invalid CWD
    // (deleted temp dir under `dart test`, chdir into a gone path in
    // CI/containers) instead of throwing PathNotFoundException.
    // See issue #441.
    return ProjectRoot.find();
  }

  /// Issue #1265: the `pub add` spawner for the mechanical auto-add of
  /// undeclared generated-import packages. Injectable so tests stay
  /// hermetic (the doctor_checks.dart `ZfaProcessRunner` convention);
  /// null delegates to the default `Process.run` spawner.
  final PubspecProcessRunner? _processRunner;

  void _addCoreOptions() {
    argParser.addOption(
      'output',
      abbr: 'o',
      help:
          'Output directory for generated files (fixed to lib/src in v5; custom values are ignored)',
      defaultsTo: fixedOutputDir,
    );
    argParser.addFlag(
      'dry-run',
      negatable: false,
      help: 'Preview generated files without writing to disk',
    );
    argParser.addFlag(
      'force',
      abbr: 'f',
      negatable: false,
      help: 'Overwrite existing files',
    );
    argParser.addFlag(
      'verbose',
      abbr: 'v',
      negatable: false,
      help: 'Enable detailed logging',
    );
    argParser.addFlag(
      'revert',
      negatable: false,
      help: 'Revert generated files (delete them)',
    );
    argParser.addOption(
      'format',
      help: 'Output format: text, json',
      defaultsTo: 'text',
    );
    argParser.addOption(
      'from-json',
      abbr: 'j',
      help: 'JSON configuration file',
    );
    argParser.addFlag(
      'from-stdin',
      negatable: false,
      help: 'Read JSON configuration from stdin',
    );
    argParser.addOption('preset', help: 'Generation preset to expand');
    argParser.addMultiOption('with', help: 'Additional plugins or aliases');
    argParser.addMultiOption('without', help: 'Plugins or aliases to exclude');
    argParser.addFlag(
      'plan',
      negatable: false,
      help: 'Print the normalized execution plan and exit',
    );
    argParser.addFlag(
      'explain',
      negatable: false,
      help: 'Explain the normalized execution plan and exit',
    );
    argParser.addFlag(
      'json',
      negatable: false,
      help:
          'Emit the resolved plan — including the repository emission plan '
          '(spec 0973) — as a single JSON object; implies --format json for '
          'plan/explain output',
    );

    argParser.addMultiOption('methods', help: 'Entity methods to generate');
    // Named --engine-feature, not --feature: the `feature` plugin id
    // already occupies the --feature flag (enable/disable that plugin)
    // in _addPluginOptions.
    argParser.addOption(
      'engine-feature',
      help:
          'Feature directory the engine receipt is written to '
          '(specs/<feature>/tdd/engine.receipt.json; issue #1109). '
          'Defaults to the active feature contract, the pinned '
          '.specify/feature.json, or the entity snake name.',
    );
    argParser.addMultiOption(
      'usecases',
      help: 'UseCases to inject into presenter/controller',
    );
    argParser.addMultiOption(
      'variants',
      help: 'Polymorphic variants to generate',
    );
    argParser.addOption('domain', help: 'Domain subfolder');
    argParser.addOption('repo', help: 'Repository to inject');
    argParser.addOption('service', help: 'Service to inject');
    argParser.addOption('id-field', help: 'ID field name', defaultsTo: 'id');
    argParser.addOption(
      'id-field-type',
      help: 'ID field type',
      defaultsTo: 'String',
    );
    argParser.addOption(
      'query-field',
      help: 'Query field name',
      defaultsTo: 'id',
    );
    argParser.addOption('query-field-type', help: 'Query field type');
    argParser.addFlag('no-entity', negatable: false, help: 'Skip entity');
    argParser.addFlag('vpc', negatable: false, help: 'Generate full VPC set');
    argParser.addFlag('vpcs', negatable: false, help: 'Generate full VPC set');
    argParser.addFlag('state', negatable: false, help: 'Generate state class');
    // Issue #2139: `provider create` exposes `--[no-]data`, so the make-side
    // fallback for a provider must accept the same `--no-data` negation —
    // otherwise the equivalent commands have incompatible option grammars and
    // `zfa make <Name> --provider ... --no-data` dies with exit 2
    // `Cannot negate option "--no-data"`. The data-layer overgeneration this
    // pairs with is the separate known issue #2131; this only aligns the grammar.
    argParser.addFlag('data', negatable: true, help: 'Generate data layer');
    argParser.addFlag(
      'datasource',
      negatable: false,
      help: 'Generate data source',
    );
    argParser.addFlag('cache', negatable: false, help: 'Enable caching');
    argParser.addFlag(
      'sqlite',
      negatable: false,
      help: 'Generate a SQLite-backed local data source (package:sqlite3)',
    );
    argParser.addFlag(
      'sync',
      negatable: false,
      help: 'Enable offline-first sync',
    );
    argParser.addFlag(
      'bidirectional',
      negatable: false,
      help: 'Enable bidirectional sync (push + pull)',
    );
    argParser.addOption(
      'sync-batch-size',
      help: 'Sync batch size (default: 50)',
      defaultsTo: '50',
    );
    argParser.addOption(
      'sync-max-retries',
      help: 'Max sync retry attempts (default: 5)',
      defaultsTo: '5',
    );
    argParser.addFlag('route', negatable: false, help: 'Generate route');
    argParser.addFlag('mock', negatable: false, help: 'Generate mock data');
    argParser.addFlag('test', negatable: false, help: 'Generate tests');
    argParser.addFlag(
      'append',
      negatable: false,
      help: 'Append to existing repo/service',
    );
    argParser.addFlag(
      'xray',
      negatable: false,
      help: 'Generate views with X-Ray scope/node decoration (issue #360)',
    );
    argParser.addFlag(
      'skin',
      negatable: false,
      help:
          'Generate views with the runtime skin-contract auditor wrap '
          '(issues #1102/#1166); the auditor kit file is emitted when '
          'missing',
    );
    argParser.addMultiOption(
      'anchor',
      help:
          'A zfa: anchor the generated --skin view declares (repeatable; '
          'issue #1112) — emits the anchorExists contract row and the '
          'debugTap<PascalAnchor>() VM-service driver function per anchor.',
    );
    // Issue #1194 (part of #908 P0 "make-default→mock + mocked tier"):
    // the mocked tier is the DEFAULT — a fresh data-preset slice boots on
    // certified mocks (--dart-define=SIMULATION=true). This flag opts
    // OUT for teams who want compile-only slices (no mock datasource,
    // no simulation binding, no seeds).
    argParser.addFlag(
      'compile-only',
      negatable: false,
      help:
          'Opt out of the mocked tier (issue #1194): generate the slice '
          'without the certified mock datasource / simulation-mode '
          'binding — compile-only, not demo-green. The mocked tier is the '
          'default (boots on certified mocks via '
          '--dart-define=SIMULATION=true).',
    );
    // Issue #1149 (kill list): the gql plugin was deleted and `--with=gql`
    // aliases to `graphql` for one deprecation cycle. The boolean flag
    // used to be auto-registered from the (now gone) plugin id, so it is
    // declared here explicitly to keep `--gql` / `--no-gql` scripts
    // working during that cycle. PlanResolver maps it onto graphql.
    argParser.addFlag(
      'gql',
      help:
          'Deprecated alias for --graphql (issue #1149): the gql plugin '
          'was folded into graphql. Use --graphql instead.',
      defaultsTo: true,
      negatable: true,
    );
  }

  void _addPluginOptions() {
    final addedOptions = <String>{
      'output',
      'dry-run',
      'force',
      'verbose',
      'revert',
      'format',
      'from-json',
      'from-stdin',
      'preset',
      'with',
      'without',
      'plan',
      'explain',
      'json',
      'methods',
      'usecases',
      'variants',
      'domain',
      'repo',
      'service',
      'id-field',
      'id-field-type',
      'query-field',
      'query-field-type',
      'no-entity',
      'vpc',
      'vpcs',
      'state',
      'data',
      'datasource',
      'cache',
      'sqlite',
      'sync',
      'bidirectional',
      'sync-batch-size',
      'sync-max-retries',
      'route',
      'mock',
      'test',
      'append',
      'xray',
      'skin',
      'anchor',
      'compile-only',
    };

    for (final plugin in registry.plugins) {
      // Add a flag for the plugin itself to allow --no-<plugin> muting
      if (!addedOptions.contains(plugin.id)) {
        argParser.addFlag(
          plugin.id,
          help: 'Enable or disable ${plugin.name}',
          defaultsTo: true,
          negatable: true,
        );
        addedOptions.add(plugin.id);
      }

      // Add flags/options from plugin schema
      final schema = plugin.configSchema;
      if (schema.containsKey('properties')) {
        final properties = Map<String, dynamic>.from(
          schema['properties'] as Map,
        );
        for (final entry in properties.entries) {
          final key = entry.key;
          if (addedOptions.contains(key)) continue;

          final config = Map<String, dynamic>.from(entry.value as Map);
          final type = config['type'];
          final help = config['description'] ?? '';
          final def = config['default'];

          if (type == 'boolean') {
            argParser.addFlag(key, help: help, defaultsTo: def ?? false);
          } else if (type == 'string' ||
              type == 'integer' ||
              type == 'number') {
            argParser.addOption(key, help: help, defaultsTo: def?.toString());
          } else if (type == 'array') {
            argParser.addMultiOption(
              key,
              help: help,
              defaultsTo: (def as List?)?.cast<String>(),
            );
          }
          addedOptions.add(key);
        }
      }
    }
  }

  @override
  String get name => 'make';

  @override
  String get description => 'Run multiple generator plugins explicitly.';

  @override
  String get invocation => 'zfa make <Name> <plugin1> <plugin2> ... [options]';

  /// Returns true if dry-run mode is enabled.
  bool get isDryRun => argResults?['dry-run'] == true;

  /// Returns true if force mode is enabled.
  bool get isForce => argResults?['force'] == true;

  /// Returns true if verbose logging is enabled.
  bool get isVerbose => argResults?['verbose'] == true;

  /// Returns true if revert mode is enabled.
  bool get isRevert => argResults?['revert'] == true;

  /// Returns the resolved output directory.
  String get outputDir => fixedOutputDir;

  /// Test seam: constructs a MakeCommand bound to a temp project root for
  /// the `--ui` composite flow (spec 024).
  @visibleForTesting
  factory MakeCommand.forTesting({required String projectRoot}) {
    final command = MakeCommand(PluginRegistry.instance);
    command._uiProjectRootOverride = projectRoot;
    return command;
  }

  String? _uiProjectRootOverride;

  /// Issue #1194: the tier this run landed in ('MOCKED' or
  /// 'COMPILE-ONLY'), or null when the plan had no data tier. Recorded in
  /// the run context (→ proof.v1 receipt input + run artifact) and
  /// surfaced in the JSON summary.
  String? _tierLabel;

  /// Read by [_logSummary] so the JSON summary carries the tier.
  @visibleForTesting
  String? get contextTierLabel => _tierLabel;

  /// Runs the `zfa make <Name> --ui` composite scaffolding flow (spec 024
  /// FR-002). Exposed for in-process tests; the CLI path reaches it via
  /// the `--ui` flag.
  @visibleForTesting
  Future<void> runForUi(String name) async {
    await _scaffoldComposite(name);
  }

  Future<void> _scaffoldComposite(String name) async {
    final projectRoot = _uiProjectRootOverride ?? Directory.current.path;
    try {
      final registry = NodeRegistry.load(projectRoot: projectRoot);
      final result = await CompositeScaffolder().scaffold(
        name,
        projectRoot: projectRoot,
        registry: registry,
        force: argResults?['force'] == true,
      );
      for (final file in result.writtenFiles) {
        print('  ✨ Created: $file');
      }
      print('✅ Composite "$name" is now a first-class UI vocabulary entry.');
      print('   Re-run `zfa ui schema` to include it in the export.');
    } on CompositeScaffoldException catch (e) {
      print('❌ $e');
      exitCode = 1;
    }
  }

  @override
  Future<void> run() async {
    final jsonConfig = await _loadJsonConfig();
    final rest = argResults!.rest;

    // Spec 024 FR-002: `zfa make <Name> --ui` scaffolds a composite UI
    // component — intercepted before the entity pipeline (composites are
    // vocabulary entries, not entities).
    if (argResults?['ui'] == true) {
      if (rest.isEmpty) {
        print('❌ Usage: zfa make <Name> --ui');
        exitCode = ExitProtocol.usage;
        return;
      }
      await _scaffoldComposite(rest.first);
      return;
    }

    if (rest.isEmpty && jsonConfig == null) {
      print('❌ Usage: zfa make <Name> <plugin1> <plugin2> ... [options]');
      print('Example: zfa make User route di');
      exitCode = 1;
      return;
    }

    // ── Spec 1002: the `engine` mode token ────────────────────────────
    // `zfa make engine <Entity> [plugins...] [options]` runs the engine
    // preset in one shot: entity create (auto) → the engine plugin chain
    // (usecase, service, provider, repository, datasource, mock, di) →
    // mock certification → engine check → engine.receipt.json. The token
    // is the exact lowercase `engine` in the entity position; an entity
    // literally named `Engine` (PascalCase) still routes through the
    // classic grammar, so no existing invocation changes meaning.
    final engineMode = rest.isNotEmpty && rest.first == 'engine';
    if (engineMode && rest.length < 2) {
      print('❌ Usage: zfa make engine <Entity> [options]');
      print(
        'Example: zfa make engine Login '
        '--methods=get,getList,create,update,delete',
      );
      exitCode = ExitProtocol.usage;
      return;
    }
    if (engineMode) {
      String? explicitPreset;
      if (argResults?.wasParsed('preset') == true) {
        explicitPreset = argResults?['preset'] as String?;
      }
      if (explicitPreset != null && explicitPreset != 'engine') {
        print(
          '❌ --preset=$explicitPreset conflicts with the `engine` mode '
          'token (the engine preset is implied by the token itself).',
        );
        exitCode = ExitProtocol.usage;
        return;
      }
    }

    final entityName = engineMode
        ? rest[1]
        : (rest.isNotEmpty
              ? rest.first
              : (jsonConfig?['name']?.toString() ?? ''));
    if (entityName.isEmpty) {
      print('❌ Missing required feature/entity name.');
      exitCode = 1;
      return;
    }

    // ── Spec 030 (FR-004, US2.AC2): a feature disabled via the `features:`
    // section of .zfa.json generates NOTHING — the run is skipped before
    // planning and before the entity-exists guard, so a disabled slice
    // leaves no trace in the build output (SC-001). Name mapping is by
    // convention: `ProAnalytics` slice <-> `pro-analytics` flag.
    final flagSkipReason = _disabledFeatureSkipReason(entityName);
    if (flagSkipReason != null) {
      print('⏭ Skipped: $flagSkipReason');
      return;
    }

    final explicitPluginIds = engineMode
        ? rest.skip(2).toList()
        : rest.skip(1).toList();
    final normalizedOptions = _normalizedOptions(jsonConfig);
    // Issue #1020: the `module` preset emits only the FeaturePlugin
    // orchestrator and has no backing entity, so treat it as
    // --no-entity to avoid the missing-entity guard.
    String? requestedPreset;
    if (argResults?.wasParsed('preset') == true) {
      requestedPreset = argResults?['preset'] as String?;
    } else {
      requestedPreset = normalizedOptions['preset'] as String?;
    }
    if (requestedPreset == 'module') {
      normalizedOptions['no-entity'] = true;
    }
    // Issue #2023: a standalone use case that supplies its own --params and
    // --returns carries the full signature and has no backing entity by
    // design — treat it as --no-entity instead of demanding
    // `zfa entity create` first. The flip MUST land here, before the
    // #1185 default-methods injection below reads noEntityRequested: the
    // same ordering the #1020 module preset flip above uses, so a flipped
    // run can never inherit an injected method set. Non-engine only — the
    // engine lane auto-creates its missing entity and keeps precedence in
    // the #496 guard below.
    if (!engineMode &&
        _isStandaloneUsecaseRequest(explicitPluginIds, normalizedOptions) &&
        !EntityFieldResolver.entityFileExists(
          entityName: entityName,
          projectRoot: manager.projectRoot,
        )) {
      normalizedOptions['no-entity'] = true;
    }
    if (engineMode) {
      // The engine preset is implied by the mode token; the plan resolves
      // through the same PresetRegistry entry `--preset=engine` uses.
      normalizedOptions['preset'] = 'engine';
      // Issue #1109 markers read downstream:
      //   - 'engine': the test plugin forces the pure-Dart `package:test`
      //     framework import (the engine lane is CORE — zero flutter_test,
      //     even when the host project is a Flutter app).
      //   - 'feature': the explicit --engine-feature override for the v2
      //     engine receipt's specs/<feature>/tdd/ location.
      normalizedOptions['engine'] = true;
      if (argResults?.wasParsed('engine-feature') == true) {
        normalizedOptions['feature'] = argResults?['engine-feature'] as String?;
      }
      // Spec 1002 default method set — only when neither the CLI flag
      // nor a --from-json config supplied one.
      if (!argResults!.wasParsed('methods') &&
          !normalizedOptions.containsKey('methods')) {
        normalizedOptions['methods'] = List<String>.from(_engineDefaultMethods);
      }
    }
    final plan = manager.resolvePlan(
      name: entityName,
      explicitPluginIds: explicitPluginIds,
      argResults: argResults!,
      options: normalizedOptions,
    );

    // Issue #1185: default the method set for entity-backed view-bearing
    // runs the way spec 1002 did for the engine preset. Without it, a
    // `--with=vpc --view` run with no method set used to reach
    // PresenterPlugin._buildMethods with an empty usecase list and crash
    // with "Bad state: No element" on the unguarded `useCases.first`.
    // The default is injected AFTER plan resolution (PlanResolver
    // ._hasEntityMethods implies the usecase plugin from a non-empty
    // method set — that stays the user's explicit choice) and skipped for
    // --no-entity runs, where the guarded plugin path emits the bare VPC
    // scaffold the same way `--methods=get --no-entity` always has.
    final noEntityRequested =
        argResults?['no-entity'] == true ||
        normalizedOptions['no-entity'] == true;
    if (plan.pluginIds.any(_viewBearingPluginIds.contains) &&
        !argResults!.wasParsed('methods') &&
        !normalizedOptions.containsKey('methods') &&
        !noEntityRequested) {
      normalizedOptions['methods'] = List<String>.from(_viewDefaultMethods);
    }

    final planOnly =
        argResults?['plan'] == true || argResults?['explain'] == true;

    // #496: fail fast when the entity source file is missing (and --no-entity
    // is not set). Without this guard `zfa make <NonExistentEntity>` resolves a
    // plan, prints it, and silently proceeds with a default `id` field,
    // generating broken code for an entity that was never created. This must
    // run before the `--plan`/`--explain` early return below so planning also
    // fails fast. Only the MISSING-FILE case fails here — when the file EXISTS
    // but has no id field, the no-id handling further down (#307/#508/#514)
    // still applies unchanged.
    //
    // Spec 1002 exception: the engine chain STARTS with `entity create` — a
    // missing entity is generated (with a minimal `id: String` identity)
    // instead of rejected, so `zfa make engine Login` is a true one-shot. In
    // plan-only mode nothing is written, so the guard is simply skipped.
    if (!noEntityRequested &&
        !EntityFieldResolver.entityFileExists(
          entityName: entityName,
          projectRoot: manager.projectRoot,
        )) {
      if (engineMode && planOnly) {
        // Planning never writes files: the engine plan can be inspected
        // before the entity exists (the generation path auto-creates it).
      } else if (engineMode) {
        await _createEngineEntity(entityName);
      } else {
        // A standalone-usecase request never reaches this branch: the
        // #2023 flip above marks it --no-entity before this guard reads
        // noEntityRequested, so the guard is skipped for it entirely.
        throw MakeCommandException(
          'Cannot run `zfa make` for "$entityName": no entity source file '
          'was found. Create the entity first with '
          '`zfa entity create -n $entityName` (or pass --no-entity if you '
          'intentionally want to generate code without a backing entity).',
        );
      }
    }

    if (planOnly) {
      _printPlan(
        plan,
        emission: _repositoryEmissionSection(plan, normalizedOptions),
      );
      return;
    }

    final activePlugins = plan.activePlugins;
    if (activePlugins.isEmpty) {
      // Issue #1496: the dead-end message now names the remedy — the two
      // supported ways to select plugins when the config enables none.
      print('❌ No active plugins to run.');
      print('   The plan resolved to zero plugins (no flags, and .zfa.json');
      print('   enables none by default).');
      print('--> fix: pass --preset=crud for the standard data slice, or');
      print('   --with=<plugin> to select individual plugins (e.g.');
      print('   --with=usecase,repository). See `zfa make --help`.');
      return;
    }

    // Spec 1002: the engine slice is pure Dart — drop every
    // Flutter-importing presentation plugin with a notice, even when a
    // config default, an alias, or a positional extra pulled it in.
    if (engineMode) {
      final flutterPlugins =
          activePlugins
              .where((plugin) => _engineExcludedPluginIds.contains(plugin.id))
              .map((plugin) => plugin.id)
              .toList()
            ..sort();
      if (flutterPlugins.isNotEmpty) {
        print(
          'ℹ️  engine preset: dropping Flutter-importing plugins '
          '(${flutterPlugins.join(", ")}) — the engine slice stays pure '
          'Dart (spec 1002).',
        );
        activePlugins.removeWhere(
          (plugin) => _engineExcludedPluginIds.contains(plugin.id),
        );
      }
    }

    final context = manager.buildContext(
      name: entityName,
      argResults: argResults!,
      activePlugins: activePlugins,
      overrideOutputDir: fixedOutputDir,
    );
    context.data.addAll(normalizedOptions);

    // Issue #2126: a bare `--service` used as a boolean (e.g.
    // `zfa make Foo --service --provider ...`) swallows the next token as
    // the option's value because `--service` is an `addOption`, not a
    // flag. `--service --provider` parses service='--provider', and
    // `effectiveService` then appends 'Service' → '--providerService',
    // whose snake-case is the invalid placeholder '-_-provider_service'
    // (the issue's exact crash). A `--service` value that is really a
    // swallowed flag (starts with '-') or is empty means the user wanted
    // the feature's OWN service — route it through useService so
    // effectiveService resolves to '<Name>Service', the behavior the
    // issue's `ImportOrders` receipt shows.
    _normalizeBareServiceFlag(argResults!, context.data);

    // Issue #2140: the provider plugin carries the feature-service binding
    // (`useService: true` → effectiveService resolves to '<Name>Service')
    // on ITS OWN config, but the usecase plugin builds a separate
    // GeneratorConfig from context.data — which never sees that binding.
    // A `zfa make X --provider ... --no-entity` run (usecase active via
    // the default tier) then hit the non-entity guard with NEITHER a
    // domain NOR a service, dying on "you must specify a domain using
    // --domain." Mirror the provider's service binding into context.data
    // so every plugin in the plan binds to the SAME feature service the
    // provider targets. Gated to the no-entity shape — an entity-based
    // CRUD run keeps its repository path — and never overrides an
    // explicit dependency choice (--service <Name>, --repo, bare
    // --service, --from-json use-service). The repository schema declares
    // `use-service` with default false, so an ABSENT key and an explicit
    // false are indistinguishable: read the VALUE, not the key.
    final service = context.data['service'] is String
        ? context.data['service'] as String?
        : null;
    final useServiceAlready =
        context.data['use-service'] == true ||
        context.data['useService'] == true;
    final providerExplicit =
        argResults!.wasParsed('provider') && argResults!['provider'] == true;
    if (service == null &&
        !useServiceAlready &&
        context.data['no-entity'] == true &&
        context.data['repo'] == null &&
        providerExplicit) {
      context.data['use-service'] = true;
      context.data['useService'] = true;
    }

    // Review fix (zuraffa#2145 reroute): tell the usecase plugin whether
    // the service plugin is part of THIS plan. The service plugin runs
    // after the usecase plugin and can still emit a missing
    // `<Name>Service` interface, so the usecase's method resolution must
    // defer instead of failing on the on-disk state (the #2126 bare
    // `--service` ordering). A direct plugin generate never sets this —
    // the loud #1799 failure is unchanged there.
    context.data['service-plugin-in-plan'] = plan.pluginIds.contains('service');

    // #360: honor .zfa.json xray default for the view plugin.
    // --xray flag always wins; otherwise fall back to config. An explicit
    // `false` already present in context.data (e.g. set by a plugin or
    // via --from-json) is preserved — the config fallback only fires when
    // the key is absent.
    final xrayFlag = argResults!['xray'] as bool? ?? false;
    if (xrayFlag || !context.data.containsKey('xray')) {
      final xrayConfig = ZfaConfig.load(projectRoot: manager.projectRoot);
      context.data['xray'] = xrayFlag || (xrayConfig?.xrayByDefault ?? false);
    }

    // #294/#307: auto-resolve the entity's actual id-like field from the
    // entity source file so the generated presenter/test/datasource
    // code references a Field constant that exists on the entity's
    // Fields class. Without this, generators hardcode `EntityFields.id`
    // and produce broken code for entities whose id is e.g. `depotId`.
    // User-provided --id-field / --query-field always wins.
    //
    // #307: the old resolver fell back to the FIRST field as the id —
    // for id-less entities whose first field is an enum (ChatMessage.role,
    // TelemetryEvent.type) that produced enum-typed ids and missing enum
    // imports. The fallback is gone: an entity must declare an identity
    // (a `principalKey` field, `id`, or a `*Id` field), and value objects
    // are treated as embedded types (their root plugins are dropped
    // below).
    if (context.data['no-entity'] != true) {
      final resolution = EntityFieldResolver.resolveIdField(
        entityName: entityName,
        projectRoot: manager.projectRoot,
      );
      if (resolution != null) {
        if (resolution.isValueObject) {
          final dropped =
              activePlugins
                  .where((p) => _valueObjectRootPlugins.contains(p.id))
                  .map((p) => p.id)
                  .toList()
                ..sort();
          if (dropped.isNotEmpty) {
            print(
              'ℹ️  "$entityName" is a value object — skipping root plugins '
              '(no repository/usecase/controller/presenter for embedded '
              'types): ${dropped.join(', ')}',
            );
            activePlugins.removeWhere(
              (p) => _valueObjectRootPlugins.contains(p.id),
            );
          }
        } else if (resolution.hasId) {
          if (!argResults!.wasParsed('id-field') &&
              (context.data['id-field'] == null ||
                  context.data['id-field'] == 'id')) {
            context.data['id-field'] = resolution.idField!.name;
            context.data['id-field-type'] = resolution.idField!.nonNullableType;
            if (context.core.verbose) {
              print(
                '🔍 Resolved id field for "$entityName": '
                '${resolution.idField!.name} '
                '(${resolution.idField!.nonNullableType})',
              );
            }
          }
          if (!argResults!.wasParsed('query-field') &&
              (context.data['query-field'] == null ||
                  context.data['query-field'] == 'id')) {
            context.data['query-field'] = resolution.idField!.name;
            // query-field-type falls back to id-field-type inside
            // GeneratorConfig's constructor (see generator_config.dart).
          }
        } else {
          // Loud failure (issue #307): an entity with no id-like field
          // would silently produce enum-typed ids / broken signatures if
          // we fell back to the first field.
          //
          // Issue #508: that requirement only applies to id-DEPENDENT
          // plugins — the ones whose generated signatures embed the id.
          // Id-neutral plugins (test/mock regeneration from
          // already-generated usecases, di, ...) legitimately work for
          // id-less entities and must proceed.
          final activeIdDependent = activePlugins
              .where((plugin) => _idDependentPlugins.contains(plugin.id))
              .toList();

          if (activeIdDependent.isNotEmpty) {
            // #514: an id-dependent plugin may be active only because a config
            // default enabled it (e.g. `usecase` is on by default in
            // apps/zikzak_demo) — not because the user asked for it. When the
            // user's explicit intent is id-neutral (`--test` / `--mock`) and
            // they did NOT explicitly request any id-dependent plugin
            // (no --methods / --usecase / --service / --with / positional),
            // drop the implied id-dependent plugins so the id-neutral
            // regeneration proceeds — mirroring the value-object drop above.
            // An id-dependent plugin the user explicitly requested keeps the
            // loud failure armed (e.g. `--test --methods=get` must still fail).
            final explicitIdDependent = _explicitIdDependentPluginIds(
              explicitPluginIds,
              normalizedOptions,
            );
            final impliedIdDependent = activeIdDependent
                .where((p) => !explicitIdDependent.contains(p.id))
                .toList();
            final idNeutralIntent =
                argResults!['test'] == true || argResults!['mock'] == true;

            if (impliedIdDependent.isNotEmpty &&
                explicitIdDependent.isEmpty &&
                idNeutralIntent) {
              final dropped = impliedIdDependent.map((p) => p.id).toList()
                ..sort();
              print(
                'ℹ️  "$entityName" has no id field — dropping id-dependent '
                'plugins implied by config defaults (${dropped.join(', ')}) '
                'so id-neutral (--test/--mock) regeneration can proceed.',
              );
              activePlugins.removeWhere((p) => impliedIdDependent.contains(p));
            } else {
              printIdGateDiagnostic(entityName);
              print('');
              // Thrown (not `exit(1)`) so the CLI runner's catch-all prints the
              // diagnostic and exits 1 — while `runCapturing` tests can assert
              // on the message without killing the test isolate.
              throw MakeCommandException(
                'Cannot generate architecture for "$entityName": the entity '
                'has no id field.',
              );
            }
          }

          // #508 id-neutral path: the generators still need a query/filter
          // key so the regenerated tests reference a Field constant that
          // exists (and the seeded mock data matches the get/update/toggle
          // filters). Resolve a representative REAL field — never an
          // enum-typed field, never a synthetic id. User-provided
          // --query-field always wins.
          if (!argResults!.wasParsed('query-field') &&
              (context.data['query-field'] == null ||
                  context.data['query-field'] == 'id')) {
            final representative =
                EntityFieldResolver.resolveRepresentativeField(
                  entityName: entityName,
                  projectRoot: manager.projectRoot,
                );
            if (representative != null) {
              context.data['query-field'] = representative.name;
              context.data['query-field-type'] = representative.nonNullableType;
              if (context.core.verbose) {
                print(
                  '🔍 Resolved query field for "$entityName" (id-less, '
                  'id-neutral plugins): ${representative.name} '
                  '(${representative.nonNullableType})',
                );
              }
            }
          }
        }
      }
    }

    if (context.core.verbose) {
      print(
        '🚀 Running plugins: ${activePlugins.map((p) => p.id).join(", ")} for $entityName...',
      );
    }

    // ── Issue #1194 (part of #908 P0): the make-default mocked tier ──
    // A fresh data-preset slice lands in the MOCKED tier: the mock plugin
    // emits the certified mock datasource + mock data seeds + the
    // simulation-mode binding (registerLazySingleton<EntityDataSource>
    // (() => EntityMockDataSource()) behind the real interface), and di
    // wires registerSimulationBindings into di/index.dart — the app boots
    // on mocks via --dart-define=SIMULATION=true on first run, before any
    // real adapter is written. `--compile-only` opts out (compile-only
    // slice: no mocked tier, the pre-#1194 shape). The tier is recorded in
    // the run context so the proof.v1 generation receipt, the run
    // artifact, and the JSON summary all carry it (receipt/ladder
    // vocabulary: MOCKED; swapping to REAL is `zfa tdd realize`'s job —
    // companion issue).
    final compileOnly =
        normalizedOptions['compile-only'] == true ||
        argResults!['compile-only'] == true;
    final mockedTier = !compileOnly && activePlugins.any((p) => p.id == 'mock');
    _tierLabel = compileOnly
        ? 'COMPILE-ONLY'
        : mockedTier
        ? 'MOCKED'
        : null;
    if (compileOnly) {
      context.data['tier'] = 'COMPILE-ONLY';
    } else if (mockedTier) {
      context.data['tier'] = 'MOCKED';
    }

    try {
      final files = await manager.run(context, activePlugins);

      // Spec #972 FR-4 — same-plan interface-expectation post-pass.
      //
      // When the usecase plugin's source-interface guard failed open
      // (the interface was absent at generation time), the run recorded
      // what it ASSUMED the same plan would declare. Verify that now,
      // against the tree as committed: if the responsible plugin
      // (repository/service) did not declare the requested methods, the
      // generated usecases cannot compile — fail the run loudly with the
      // exact repair command instead of letting `zfa build` break later.
      if (!isDryRun && !isRevert) {
        final failures = await _verifyUsecaseExpectations(
          context,
          activePlugins,
        );
        if (failures.isNotEmpty) {
          for (final failure in failures) {
            print(failure.detail);
            print('   ${failure.fixLine}');
          }
          exitCode = 1;
          return;
        }
      }

      // Spec #979 (orders 2 + 4) — provider post-pass hook: persist the
      // deterministic provider receipt and run the stub-escape +
      // conformance gates. Fresh stubs are RECORDED and NAMED (stub-first
      // semantics preserved — the TDD flow fills them); a provider the run
      // did not rewrite whose stubs survived, or a missing interface
      // method, fails the run with --> fix: lines (a stub is not allowed
      // to hide, and a hollow provider must not reach production).
      if (!isDryRun && !isRevert) {
        final providerGateFailed = await _providerPostPass(
          entityName,
          files,
          activePlugins,
        );
        if (providerGateFailed) {
          exitCode = 1;
          return;
        }
      }

      // Issue #1190 — pubspec ↔ generated-imports post-pass: the files
      // this run wrote may import packages the target's pubspec doesn't
      // declare, which floods the first run with
      // depend_on_referenced_packages infos (and fails strict CI).
      // Surface the exact `pub add` one-liner on completion instead of
      // leaving the user to translate analyzer noise.
      final pubsyncGap = (!isDryRun && !isRevert && files.isNotEmpty)
          ? _pubsyncGapForFiles(files)
          : null;

      // Issue #1530 — ENSURE `zuraffa` when the files this run wrote
      // import `package:zuraffa/...`: the core package was never
      // declared by the standard wiring for Flutter targets (only
      // `zuraffa_flutter` / `zuraffa_ui`), so generated imports fired
      // `depend_on_referenced_packages` and `zfa build`'s analyze gate
      // went red on zfa-generated code. The ensure is the offline-safe
      // textual declaration (the `zfa tdd init --skin` patcher
      // discipline for `zuraffa_ui`): no process spawn, idempotent,
      // hand-edit preserving. Runs BEFORE the #1265 auto-add so the
      // ensured declaration is not re-`pub add`ed.
      var zuraffaEnsured = false;
      if (pubsyncGap != null) {
        try {
          final ensureOutcome = await const PubspecZuraffaEnsure()
              .ensureForImports(
                manager.projectRoot,
                pubsyncGap.importedPackages,
              );
          if (ensureOutcome.added) {
            zuraffaEnsured = true;
            print(
              '✅ Ensured zuraffa: ${ensureOutcome.constraint} in '
              'pubspec.yaml dependencies — generated files import '
              'package:zuraffa (issue #1530). Run pub get to re-resolve.',
            );
          }
        } on FormatException catch (e) {
          print(
            '   ⚠️ pubspec.yaml could not be patched to declare zuraffa: '
            '$e',
          );
        } on UnsupportedError catch (e) {
          print(
            '   ⚠️ pubspec.yaml could not be patched to declare zuraffa: '
            '${e.message}',
          );
        } on StateError catch (e) {
          print(
            '   ⚠️ pubspec.yaml could not be patched to declare zuraffa: '
            '${e.message}',
          );
        }
      }

      // Issue #1265 — auto-add, don't warn-only: the make generator now
      // DECLARES what it emits. One mechanical `<flutter|dart> pub add`
      // heals the hosted gap (the same fix path `zfa doctor
      // generated-imports --fix` uses); the ⚠️ diagnostic remains only
      // for what the add could not heal (offline, SDK-provided packages).
      // The #1530 ensure's declaration counts as an auto-declared dep
      // (the JSON contract: "packages the run declared in pubspec.yaml
      // itself, so agents don't re-run `pub add` for them").
      var pubsyncAutoAdded = <String>[
        if (zuraffaEnsured) PubspecZuraffaEnsure.packageName,
      ];
      final autoAddPackages = (pubsyncGap?.pubAddPackages ?? const <String>[])
          .where(
            (name) =>
                !(zuraffaEnsured && name == PubspecZuraffaEnsure.packageName),
          )
          .toList();
      if (pubsyncGap != null &&
          pubsyncGap.hasMissing &&
          autoAddPackages.isNotEmpty) {
        final outcome = await PubspecAutoAdd.add(
          projectRoot: manager.projectRoot,
          packages: autoAddPackages,
          isFlutter: pubsyncGap.isFlutterProject,
          runner: _processRunner,
        );
        pubsyncAutoAdded = [...pubsyncAutoAdded, ...outcome.added];
        if (outcome.added.isNotEmpty) {
          for (final line in PubspecGapReporter.successLines(
            added: outcome.added,
            commandLine: outcome.commandLine!,
          )) {
            print(line);
          }
        }
      }

      // The ⚠️ diagnostics downstream must reflect the POST-ensure
      // pubspec state: when the ensure declared `zuraffa`, the stale
      // pre-ensure gap would print a `doesn't declare zuraffa` warning
      // contradicting the receipt line above it — filter it out.
      final effectiveGap = (pubsyncGap != null && zuraffaEnsured)
          ? PubspecDependencyGap(
              importedPackages: pubsyncGap.importedPackages,
              missing: pubsyncGap.missing
                  .where((name) => name != PubspecZuraffaEnsure.packageName)
                  .toList(),
              isFlutterProject: pubsyncGap.isFlutterProject,
            )
          : pubsyncGap;

      _logSummary(
        files,
        context.core.verbose,
        plan: plan,
        pubsyncGap: effectiveGap,
        pubsyncAutoAdded: pubsyncAutoAdded,
      );

      // ── Issue #1194: certified mocks BY DEFAULT ──────────────────────
      // A mocked-tier run structurally certifies the emitted mock against
      // the interface it implements (AST member conformance + fixture
      // digests of the final on-disk bytes) and ships the
      // `.zfa/receipts/mock-<entity>.json` receipt — the same
      // certification `zfa mock create --certify` computes. A fresh slice
      // is demo-green without a separate certify step. Best-effort by
      // design (issue #807 convention): the artifacts already exist, so a
      // receipt failure degrades to a warning instead of failing the run.
      if (mockedTier && !isDryRun && !isRevert) {
        await _certifyEmittedMock(
          entityName: entityName,
          files: files,
          context: context,
        );
      }

      // Issue #1194: name the tier in the run output so the developer
      // knows which tier they are on and how to run/swap it. JSON mode
      // carries the tier inside the summary document instead.
      if (argResults?['format'] != 'json') {
        if (mockedTier) {
          print(
            '🧪 Tier: MOCKED — boots on certified mocks with '
            '--dart-define=SIMULATION=true (zfa tdd realize swaps to '
            'REAL).',
          );
        } else if (compileOnly) {
          print(
            '⚙️  Tier: COMPILE-ONLY (--compile-only) — no mocked tier '
            'emitted; the slice is compile-green, not demo-green.',
          );
        }
      }

      // Spec 1002: the engine tail — mock certification, engine check,
      // and the auto-receipt — runs after the generation transaction
      // committed, so the checker reads the real on-disk tree.
      var engineCheckPassed = true;
      if (engineMode && !planOnly && !isRevert && !isDryRun) {
        engineCheckPassed = await _runEngineTail(
          entityName: entityName,
          files: files,
          context: context,
        );
      }
      if (!engineCheckPassed) {
        // The generation succeeded but the engine check found dangling
        // wiring — report failure to automation (the receipt records the
        // findings) and skip the success branding below.
        return;
      }
    } catch (e, st) {
      st.toString();

      print('❌ Generation failed: $e');
      if (context.core.verbose) {
        rethrow;
      }
      exitCode = 1;
      return;
    }

    // 5b. Apply Zuraffa branding (spec 053): icons, assets, README.
    //     Skipped in plan/explain mode; idempotent so safe to call on
    //     any project regardless of whether setup already ran branding.
    if (argResults?['plan'] != true &&
        argResults?['explain'] != true &&
        argResults?['revert'] != true) {
      final verbose = argResults!['verbose'] as bool? ?? false;
      final dryRun = argResults!['dry-run'] as bool? ?? false;
      final isFlutter = context.data['isFlutter'] as bool? ?? true;
      final brandingWriter = BrandingWriter(zuraffaRoot: findZuraffaRoot());
      if (isFlutter) {
        await brandingWriter.writeFlutterBranding(
          projectRoot: manager.projectRoot,
          dryRun: dryRun,
          verbose: verbose,
        );
      } else {
        await brandingWriter.writeDartBranding(
          projectRoot: manager.projectRoot,
          dryRun: dryRun,
          verbose: verbose,
        );
      }
    }

    if (argResults?['format'] != 'json') {
      print('✅ Done.');
    }
  }

  /// Issue #1190: diffs the package imports of the files THIS RUN wrote
  /// against the target pubspec.yaml. Only created/overwritten/updated
  /// `.dart` files contribute (skipped files keep their pre-run state and
  /// deleted/reverted files no longer exist); unreadable paths are
  /// skipped — `zfa doctor generated-imports` re-scans the whole tree.
  PubspecDependencyGap? _pubsyncGapForFiles(List<GeneratedFile> files) {
    final dartFiles = <File>[];
    for (final file in files) {
      if (file.action == 'deleted' || file.action == 'reverted') continue;
      if (file.action == 'skipped') continue;
      final normalized = file.path.replaceAll('\\', '/');
      if (!normalized.endsWith('.dart')) continue;
      final absolute = path.isAbsolute(file.path)
          ? file.path
          : p.join(manager.projectRoot, file.path);
      final f = File(absolute);
      if (f.existsSync()) dartFiles.add(f);
    }
    if (dartFiles.isEmpty) return null;
    return GeneratedImportScanner.analyzeFiles(
      dartFiles: dartFiles,
      projectRoot: manager.projectRoot,
    );
  }

  /// Spec #972 FR-4: runs the usecase interface-expectation post-pass
  /// for the expectations this plan recorded (see
  /// [UseCasePlugin.generateWithContext]). Failures mean a same-plan
  /// misfire: the generated usecases call methods the responsible plugin
  /// never declared.
  Future<List<UsecaseExpectationFailure>> _verifyUsecaseExpectations(
    PluginContext context,
    List<ZuraffaPlugin> activePlugins,
  ) async {
    final expectations = expectationsFromContextData(context.data);
    if (expectations.isEmpty) return const [];
    return UsecaseExpectationPostPass().verify(
      projectRoot: manager.projectRoot,
      expectations: expectations,
      activePluginIds: activePlugins.map((p) => p.id).toSet(),
    );
  }

  /// Spec #979 (orders 2 + 4): the provider post-pass — receipt + gates.
  ///
  /// Returns true when the run must FAIL (committed stubs survived, or a
  /// conformance miss). Fresh stubs (a provider this run wrote OR whose
  /// converging re-run re-emitted the committed bytes — stub-first
  /// semantics) are recorded in the deterministic receipt and named in
  /// the output, and do NOT fail the run: stubs are allowed to exist,
  /// never to hide.
  Future<bool> _providerPostPass(
    String entityName,
    List<GeneratedFile> files,
    List<ZuraffaPlugin> activePlugins,
  ) async {
    if (!activePlugins.any((p) => p.id == 'provider')) return false;

    final entity = StringUtils.convertToPascalCase(entityName);
    final report = await const ProviderVerifier().verify(
      projectRoot: manager.projectRoot,
      entity: entity,
    );

    // The provider plugin declined to generate (e.g. no service named —
    // its own skip semantics, the #412 full-bundle shape): nothing was
    // committed, nothing to gate.
    if (report.providerFile == null) return false;

    final providerFile = report.providerFile!;
    final relative = _projectRelative(providerFile);

    // Did THIS run (re)write the provider? (make reports paths relative
    // to the project root, e.g. lib/src/data/providers/...)
    final runEntry = files.where((f) {
      final fRel = f.path.replaceAll('\\', '/');
      return fRel == relative ||
          fRel.endsWith('/$relative') ||
          providerFile.endsWith('/${fRel.split('/').last}') &&
              f.type == 'provider';
    }).toList();
    final fresh = runEntry.any((f) {
      switch (f.action) {
        case 'created':
        case 'overwritten':
        case 'updated':
          return true;
        case 'skipped':
          // Issue #2129: a skip with the re-emitted content attached is a
          // CONVERGING re-run, not an escape — FileUtils.writeFile skips ANY
          // existing file without --force, but the plugin still emitted the
          // skeleton and the skip entry carries it. When that content equals
          // the committed bytes, the stubs on disk are this run's own
          // stub-first output (fresh generation, again); when the content
          // disagrees (or is absent — a file the run never emitted), the
          // skeleton on disk was committed by someone else and the escape
          // gate holds. An unreadable provider file (deleted mid-run,
          // permission denied, path is a directory) is treated as "not
          // reproduced" — the escape gate holds and the stub-escape verdict
          // below carries the actionable fix, instead of a read error
          // masking the generation failure the gate exists to report.
          String? committed;
          try {
            committed = File(providerFile).readAsStringSync();
          } catch (_) {
            return false;
          }
          return f.content != null && f.content == committed;
        default:
          return false;
      }
    });

    // Receipt: proof.v1 digests of the final bytes + the ledger data
    // (interface / methods / stub count) — best-effort by design.
    // ProviderReceiptWriter digests only created/overwritten/updated
    // entries, so a converging re-run's skipped-only runEntry would
    // yield a digest-empty receipt (the synthetic fallback below only
    // fires on an EMPTY runEntry). Digested set = the rewritten entries
    // when any, else the on-disk provider bytes (this run's own output
    // either way — the converging re-run re-emitted them).
    final digested = runEntry
        .where(
          (f) =>
              f.action == 'created' ||
              f.action == 'overwritten' ||
              f.action == 'updated',
        )
        .toList();
    try {
      await ProviderReceiptWriter().write(
        projectRoot: manager.projectRoot,
        entity: entity,
        files: digested.isNotEmpty
            ? digested
            : [
                // Committed, untouched by this run (or a converging skip) —
                // digest the current bytes so the receipt stays truthful.
                GeneratedFile(
                  path: providerFile,
                  type: 'provider',
                  action: 'updated',
                ),
              ],
        interface: report.interface,
        methods: report.methods,
        stubCount: report.stubCount,
        input: {'name': entity, 'via': 'zfa make $entityName'},
      );
    } catch (e, st) {
      st.toString();

      print('⚠️  Provider receipt not written: $e');
    }

    // ── Conformance gate (order 4): always a failure ───────────────────
    final conformance = report.findings
        .where(
          (f) =>
              f.kind == ProviderVerifyFinding.kindMissingMethod ||
              f.kind == ProviderVerifyFinding.kindMissingService,
        )
        .toList();
    if (conformance.isNotEmpty) {
      print(
        '❌ Provider conformance failed for "$entity" — '
        '${conformance.length} finding(s):',
      );
      for (final finding in conformance) {
        print('  [${finding.kind}] ${finding.detail}');
        print('    ${finding.fix}');
      }
      return true;
    }

    // ── Stub-escape gate (order 2) ────────────────────────────────────
    final stubs = report.stubFindings.toList();
    if (stubs.isEmpty) return false;

    if (fresh) {
      // Fresh stubs are the intended stub-first output (this run wrote
      // them, or a converging re-run re-emitted the committed bytes —
      // either way NOT a committed escape): NAME them and record them (the
      // receipt above carries the count), do not fail.
      print(
        'ℹ️  Provider $relative generated stub-first: '
        '${stubs.length} method(s) still throw UnimplementedError '
        '(recorded in .zfa/receipts/provider-$entity.json — the TDD '
        'flow fills them):',
      );
      print('    ${stubs.map((s) => s.method).join(', ')}');
      print(
        '    --> fix: `zfa provider verify $entity` fails until every '
        'stub is filled.',
      );
      return false;
    }

    print(
      '❌ Provider stub-escape: the committed provider for "$entity" '
      'still contains UnimplementedError method bodies — the skeleton '
      'survived a full make run (spec 979):',
    );
    for (final finding in stubs) {
      print('  [stub] ${finding.detail}');
      print('    ${finding.fix}');
    }
    return true;
  }

  String _projectRelative(String absolutePath) {
    final rel = path.isAbsolute(absolutePath)
        ? path.relative(absolutePath, from: manager.projectRoot)
        : absolutePath;
    return rel.replaceAll('\\', '/');
  }

  /// Issue #1194 (part of #908 P0 "make-default→mock + mocked tier"):
  /// certified mocks BY DEFAULT. A make run that emitted the mocked tier
  /// structurally certifies the mock against the interface it implements
  /// (AST member conformance + fixture digests of the final on-disk
  /// bytes) and ships the `.zfa/receipts/mock-<entity>.json` receipt —
  /// the same certification `zfa mock create --certify` computes — so a
  /// fresh slice is demo-green (certified mocks, not just mocks) without
  /// a separate certify step. Best-effort by design (issue #807
  /// convention): the artifacts already exist, so a receipt failure
  /// degrades to a warning instead of failing the run.
  Future<void> _certifyEmittedMock({
    required String entityName,
    required List<GeneratedFile> files,
    required PluginContext context,
  }) async {
    // Only certify when the run actually emitted mock artifacts. A
    // value-object or enum-entity run may keep the mock plugin active
    // without a datasource mock; certifying nothing is honest there (the
    // mock data emission, when present, is still covered via the fixture
    // digests below).
    final emittedMock = files.any(
      (f) => f.type == 'mock_datasource' || f.type == 'mock_data',
    );
    if (!emittedMock) return;

    try {
      // Mirror MockPlugin's method resolution so the certification reads
      // the same generation shape the run used.
      final methods =
          context.data['methods']?.cast<String>().toList() ??
          (context.get<bool>('no-entity') == true ||
                  context.data['service'] != null
              ? <String>[]
              : ['get', 'update', 'toggle']);
      final service = context.data['service'] is String
          ? context.data['service'] as String?
          : null;

      final certification = await MockCertificationService.certify(
        entity: entityName,
        outputDir: context.core.outputDir,
        files: files,
        projectRoot: manager.projectRoot,
        service: service,
        domain: context.data['domain'] as String?,
        methods: methods,
        repo: context.data['repo'] as String?,
        commandLabel: 'zfa make',
      );
      await MockCertificationService.writeReceipt(
        projectRoot: manager.projectRoot,
        entity: entityName,
        commandLine: 'zfa make $entityName (mocked tier default)',
        certification: certification,
        files: files,
        capabilityName: 'make',
        methodset: methods,
      );
      if (argResults?['format'] != 'json') {
        print(
          '🧪 Certified mock for "$entityName": '
          '${certification.registryId}',
        );
      }
    } catch (e, st) {
      st.toString();

      print('⚠️  Mock-certification receipt not written: $e');
    }
  }

  Future<Map<String, dynamic>?> _loadJsonConfig() async {
    try {
      if (argResults?['from-stdin'] == true) {
        final input = await stdin.transform(utf8.decoder).join();
        if (input.trim().isEmpty) return null;
        return jsonDecode(input) as Map<String, dynamic>;
      }

      final fromJson = argResults?['from-json'] as String?;
      if (fromJson == null || fromJson.isEmpty) {
        return null;
      }

      final file = File(fromJson);
      if (!file.existsSync()) {
        throw StateError('JSON file not found: $fromJson');
      }
      return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } catch (e, st) {
      st.toString();

      print('❌ Error parsing JSON input: $e');
      exitCode = 1;
      return null;
    }
  }

  /// Id-dependent plugin ids the user EXPLICITLY requested — as opposed to
  /// ones pulled in only by config defaults or presets. Drives the #514 no-id
  /// decision: an implied id-dependent plugin (e.g. `usecase` on by default in
  /// `apps/zikzak_demo`) can be dropped for id-neutral (`--test`/`--mock`)
  /// regeneration, but an explicitly-requested one cannot (it must keep the
  /// #307 loud failure armed).
  Set<String> _explicitIdDependentPluginIds(
    List<String> explicitPluginIds,
    Map<String, dynamic> normalizedOptions,
  ) {
    final explicit = <String>{};
    final ar = argResults!;

    // Positional plugin args (e.g. `zfa make Foo usecase repository`).
    for (final id in explicitPluginIds) {
      if (_idDependentPlugins.contains(id)) explicit.add(id);
    }

    // `--with` (CLI flag or --from-json config key).
    final withIds = _splitListOption(
      ar.options.contains('with') ? ar['with'] : normalizedOptions['with'],
    );
    for (final id in withIds) {
      if (_idDependentPlugins.contains(id)) explicit.add(id);
    }

    // Plugin flags the user actually passed (`--usecase`, `--repository`, ...).
    // The argParser defaults every plugin flag to `true`, so we must consult
    // `wasParsed` — an untouched default must NOT count as explicit.
    for (final id in _idDependentPlugins) {
      if (ar.options.contains(id) && ar.wasParsed(id) && ar[id] == true) {
        explicit.add(id);
      }
    }

    // `--methods` implies the usecase plugin (PlanResolver._hasEntityMethods).
    final methods = _splitListOption(
      ar.options.contains('methods')
          ? ar['methods']
          : normalizedOptions['methods'],
    );
    if (ar.wasParsed('methods') && methods.isNotEmpty) {
      explicit.add('usecase');
    }

    // `--service` implies usecase + service + provider.
    final service = ar.options.contains('service')
        ? ar['service']
        : normalizedOptions['service'];
    if (ar.wasParsed('service') &&
        (service == true || (service is String && service.isNotEmpty))) {
      explicit
        ..add('usecase')
        ..add('service')
        ..add('provider');
    }

    return explicit;
  }

  static List<String> _splitListOption(dynamic value) {
    if (value == null) return const [];
    if (value is List) {
      return value
          .expand((e) => e.toString().split(','))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    if (value is String) {
      return value
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    }
    return [value.toString()];
  }

  Map<String, dynamic> _normalizedOptions(Map<String, dynamic>? jsonConfig) {
    final normalized = <String, dynamic>{};
    if (jsonConfig == null) {
      return normalized;
    }

    jsonConfig.forEach((key, value) {
      final normalizedKey = key.replaceAll('_', '-');
      if (_ignoredJsonOptionKeys.contains(key) ||
          _ignoredJsonOptionKeys.contains(normalizedKey)) {
        return;
      }
      normalized[normalizedKey] = value;
      normalized[key] = value;
    });

    return normalized;
  }

  /// Issue #2126: normalize a bare `--service` used as a boolean.
  ///
  /// `--service` is declared with `argParser.addOption`, so a bare
  /// `--service --provider` makes the `args` package consume `--provider`
  /// as the option's value (service == '--provider'). Downstream,
  /// `GeneratorConfig.effectiveService` appends 'Service' to whatever
  /// does not already end in Service/Provider, and `serviceSnake`
  /// snake-cases the result — `'--providerService'` becomes the invalid
  /// placeholder path `lib/src/domain/services/-_-provider_service.dart`
  /// (the issue's exact crash). A bare `--service` is a boolean in
  /// intent: it selects the feature's OWN service. Route it through
  /// `useService` (which makes `effectiveService` resolve to
  /// '<Name>Service') and clear the bogus name, so the service plugin,
  /// provider plugin and usecase generator all see a concrete, valid
  /// interface name.
  ///
  /// Only a value that is empty or begins with '-' is treated as a
  /// swallowed flag. An explicit `--service <Name>` (or `--service=<Name>`)
  /// keeps its value untouched.
  static void _normalizeBareServiceFlag(
    ArgResults argResults,
    Map<String, dynamic> data,
  ) {
    if (!argResults.wasParsed('service')) return;
    final value = argResults['service'];
    if (value is! String) return;
    final isSwallowedFlag = value.isEmpty || value.startsWith('-');
    if (!isSwallowedFlag) return;
    // Bare boolean `--service`: use the feature's own <Name>Service.
    data['use-service'] = true;
    data['useService'] = true;
    data['service'] = null;
  }

  /// Issue #2023: true when the request explicitly selects the `usecase`
  /// generator AND supplies both its own `--params` and `--returns` types.
  ///
  /// Such a request is a standalone use case by design — it carries the
  /// full signature itself and has no backing entity, so the #496
  /// missing-entity guard must not demand `zfa entity create` first.
  /// Explicit selection follows the same definition
  /// [_explicitIdDependentPluginIds] uses — positional plugin args,
  /// `--with` ids (CLI flag or `--from-json` config), explicitly passed
  /// plugin flags (`--usecase`) and the `--service` implication — so the
  /// `--with=usecase` spelling the #496 dead-end message itself recommends
  /// qualifies too. A config-default-enabled usecase plugin never
  /// qualifies (the #514 family), a method set still forces the
  /// entity-CRUD reading (the CLI flag AND a `--from-json` config carrying
  /// `methods:` — the latter lands in [normalizedOptions], invisible to
  /// `wasParsed`), a request missing either type still fails loudly
  /// like any other entity-backed run, and an explicit set carrying any
  /// plugin without a no-entity generation path (see
  /// [_noEntityCompatiblePlugins]) fails loudly too — its builders would
  /// import the missing entity file.
  bool _isStandaloneUsecaseRequest(
    List<String> explicitPluginIds,
    Map<String, dynamic> normalizedOptions,
  ) {
    // A --methods request is entity-CRUD shaped: the method set drives
    // the entity generator, so params/returns must not mask it. Both
    // spellings count — the CLI flag and a `methods:` key arriving via
    // --from-json.
    if (argResults?.wasParsed('methods') == true ||
        normalizedOptions.containsKey('methods')) {
      return false;
    }
    final explicit = _explicitIdDependentPluginIds(
      explicitPluginIds,
      normalizedOptions,
    );
    if (!explicit.contains('usecase')) return false;
    // 2025 review: the flip is only safe when EVERY explicitly-requested
    // id-dependent plugin can generate without a backing entity. A set
    // carrying any plugin without a no-entity generation path (sqlite,
    // gql, api, sync) keeps the #496 loud failure — its builders would
    // import the missing entity file.
    if (explicit.any((id) => !_noEntityCompatiblePlugins.contains(id))) {
      return false;
    }
    // Same dual-source read the sibling checks use: an explicitly passed
    // CLI flag wins, otherwise a --from-json config value applies.
    String? optionValue(String name) =>
        argResults!.options.contains(name) && argResults!.wasParsed(name)
        ? argResults![name]?.toString()
        : normalizedOptions[name]?.toString();
    final params = optionValue('params');
    final returns = optionValue('returns');
    return params != null &&
        params.isNotEmpty &&
        returns != null &&
        returns.isNotEmpty;
  }

  /// Spec 0973: resolves the repository plugin's emission plan for this
  /// run — what will be emitted and why (which variants, which flags
  /// triggered them) — WITHOUT running generation or changing activation.
  /// Null when the repository plugin is not part of the plan.
  RepositoryEmissionPlan? _repositoryEmissionSection(
    dynamic plan,
    Map<String, dynamic> normalizedOptions,
  ) {
    final argResults = this.argResults;
    if (argResults == null) return null;
    try {
      final repositoryPlugins = plan.activePlugins
          .whereType<RepositoryPlugin>()
          .toList();
      if (repositoryPlugins.isEmpty) return null;

      // Build the same context generation would build (schema defaults,
      // activation sync, normalized options) so the explanation can never
      // drift from what generation actually does.
      final previewContext = manager.buildContext(
        name: plan.name as String,
        argResults: argResults,
        activePlugins: plan.activePlugins,
        overrideOutputDir: fixedOutputDir,
      );
      previewContext.data.addAll(normalizedOptions);
      return repositoryPlugins.first.explainEmission(previewContext);
    } catch (_) {
      // Explaining must never fail the run — omit the section instead.
      return null;
    }
  }

  void _printPlan(dynamic plan, {RepositoryEmissionPlan? emission}) {
    final jsonMode =
        argResults?['format'] == 'json' || argResults?['json'] == true;
    if (jsonMode) {
      print(
        jsonEncode({
          'success': true,
          'plan': plan.toJson(),
          if (emission != null) 'emission': emission.toJson(),
        }),
      );
      return;
    }

    print('🧭 Normalized plan for ${plan.name}:');
    if (plan.preset != null) {
      print('  Preset: ${plan.preset}');
    }
    print('  Requested: ${plan.requestedPluginIds.join(', ')}');
    print('  Resolved: ${plan.pluginIds.join(', ')}');
    if (plan.warnings.isNotEmpty) {
      print('  Warnings:');
      for (final warning in plan.warnings) {
        print('    - $warning');
      }
    }
    if (emission != null) {
      print(emission.renderText());
    }
  }

  void _logSummary(
    List<GeneratedFile> files,
    bool verbose, {
    required dynamic plan,
    PubspecDependencyGap? pubsyncGap,
    List<String> pubsyncAutoAdded = const [],
  }) {
    if (argResults?['format'] == 'json') {
      // Issue #1265: what the run could not declare itself is what
      // remains missing after the auto-add attempt (auto-added packages
      // are reported separately; SDK-provided packages always remain).
      final pubsyncRemaining = _pubsyncRemainingMissing(
        pubsyncGap,
        pubsyncAutoAdded,
      );
      print(
        jsonEncode({
          'success': true,
          'plan': plan.toJson(),
          'files': files.map((file) => file.toJson()).toList(),
          'warnings': plan.warnings,
          // Issue #1194: the tier the run landed in — MOCKED (default,
          // boots on certified mocks) or COMPILE-ONLY (--compile-only
          // opt-out). Absent when the plan had no data tier at all.
          if (contextTierLabel != null) 'tier': contextTierLabel,
          // Issue #1265: packages the run declared in pubspec.yaml
          // itself, so agents don't re-run `pub add` for them.
          if (pubsyncAutoAdded.isNotEmpty)
            'auto_added_pubspec_deps': pubsyncAutoAdded,
          // Issue #1190: machine-consumable pubspec-dep gap — agents can
          // run the one-liner without parsing analyzer output.
          if (pubsyncRemaining.isNotEmpty)
            'missing_pubspec_deps': {
              'packages': pubsyncRemaining,
              'suggested_fix': GeneratedImportScanner.pubAddOneLiner(
                missing: pubsyncRemaining,
                isFlutter: pubsyncGap!.isFlutterProject,
              ),
              'sdk_packages': pubsyncGap.sdkMissingPackages,
            },
        }),
      );
      return;
    }

    if (files.isEmpty) {
      print('ℹ️  No files generated.');
      return;
    }

    final created = files.where((f) => f.action == 'created').length;
    final overwritten = files
        .where((f) => f.action == 'overwritten' || f.action == 'updated')
        .length;
    final skipped = files.where((f) => f.action == 'skipped').length;
    final deleted = files
        .where((f) => f.action == 'deleted' || f.action == 'reverted')
        .length;

    print('\n✅ Generation complete:');
    if (created > 0) print('  ✨ Created: $created files');
    if (overwritten > 0) print('  📝 Overwritten: $overwritten files');
    if (skipped > 0) print('  ⏭ Skipped: $skipped files');
    if (deleted > 0) print('  🗑 Deleted: $deleted files');

    if (!verbose) {
      for (final file in files) {
        final prefix = switch (file.action) {
          'created' => '  ✨',
          'overwritten' => '  📝',
          'updated' => '  📝',
          'deleted' => '  🗑',
          'reverted' => '  🗑',
          _ => '  ⏭',
        };
        if (file.action != 'skipped') {
          print('$prefix ${file.path}');
        }
      }
    }

    // Issue #1190/#1265 — completion-time pubspec-dep suggestion (now
    // only for what the auto-add could not heal).
    _printPubsyncSuggestion(pubsyncGap, pubsyncAutoAdded);
  }

  /// Issue #1265: the gap packages that REMAIN undeclared after the
  /// auto-add attempt — everything the `pub add` did not cover
  /// (failed/offline packages and SDK-provided ones never auto-add).
  List<String> _pubsyncRemainingMissing(
    PubspecDependencyGap? gap,
    List<String> autoAdded,
  ) {
    if (gap == null || !gap.hasMissing) return const [];
    final added = autoAdded.toSet();
    return gap.missing.where((name) => !added.contains(name)).toList()..sort();
  }

  /// Issue #1190/#1265: prints the generated-imports ↔ pubspec gap and
  /// the exact `pub add` one-liner that heals it — but ONLY for the
  /// packages the auto-add could not declare (offline/failed adds and
  /// SDK-provided packages). The wording comes from the shared
  /// [PubspecGapReporter] so every generator stays consistent.
  void _printPubsyncSuggestion(
    PubspecDependencyGap? gap,
    List<String> autoAdded,
  ) {
    if (gap == null || !gap.hasMissing) return;
    final remaining = _pubsyncRemainingMissing(gap, autoAdded);
    if (remaining.isEmpty) return;
    final oneLiner = GeneratedImportScanner.pubAddOneLiner(
      missing: remaining,
      isFlutter: gap.isFlutterProject,
    );
    for (final line in PubspecGapReporter.gapWarningLines(
      missing: remaining,
      pubAddOneLiner: oneLiner,
      sdkMissingPackages: gap.sdkMissingPackages,
    )) {
      print(line);
    }
  }

  /// Spec 1002: engine-chain step 1 — `entity create`. Generates the
  /// entity via the same zorphy `EntityCreator` path `zfa entity create`
  /// uses, with a minimal `id: String` identity so the id-dependent
  /// generators (repository/usecase/datasource/mock signatures, seeded
  /// mock data) have a real identity to reference.
  Future<void> _createEngineEntity(String name) async {
    // Issue #942 preflight (same guard as `zfa entity create`): an entity
    // name colliding with a zuraffa framework export makes every
    // generated file fail with ambiguous_import errors.
    final surface = FrameworkExportSurface.tryResolve(
      projectRoot: manager.projectRoot,
    );
    final collisionSource = surface?.lookup(name);
    if (collisionSource != null) {
      throw MakeCommandException(
        'Cannot create entity "$name": the name collides with the zuraffa '
        'framework export "$name" ($collisionSource).\n'
        '--> fix: rename the entity, e.g. `zfa make engine ${name}Entity`.',
      );
    }

    final outputDir = ZfaConfig.fixedEntityOutput;
    final config = EntityConfig(
      name: name,
      outputDir: outputDir,
      fields: const [FieldDefinition(name: 'id', type: 'String')],
      generateJson: true,
      generateCompareTo: true,
    );
    final creator = EntityCreator(baseOutputDir: outputDir);
    final result = await creator.create(config);
    if (!result.isSuccess) {
      throw MakeCommandException(
        'Engine chain step `entity create` failed for "$name": '
        '${result.error ?? 'unknown zorphy error'}',
      );
    }
    print('✨ Engine chain [entity create]: ${result.filePath}');
  }

  /// Spec 1002: the engine tail — mock certification (per-method),
  /// `engine check` (getIt resolution + purity scan), and the
  /// `engine.receipt.json` auto-receipt. Returns true when the engine
  /// check passed.
  Future<bool> _runEngineTail({
    required String entityName,
    required List<GeneratedFile> files,
    required PluginContext context,
  }) async {
    final projectRoot = manager.projectRoot;
    final methods =
        (context.data['methods'] as List?)?.cast<String>() ?? const <String>[];
    final format = (argResults?['format'] as String?) ?? 'text';

    final checkResult = await EngineChecker.check(
      entity: entityName,
      projectRoot: projectRoot,
      methods: methods,
    );

    final slice = EngineSlicePaths(
      entity: entityName,
      projectRoot: projectRoot,
    );
    final diFiles = slice
        .entityDiFiles()
        .map((file) => p.relative(file.path, from: projectRoot))
        .toList();

    final writer = EngineReceiptWriter(projectRoot: projectRoot);
    final receiptFile = await writer.write(
      command: 'zfa make engine $entityName',
      entityName: entityName,
      entityPath: slice.entityFile,
      methods: methods,
      mockCertified: checkResult.mockCertification?.methods ?? const {},
      mockDatasourcePath: checkResult.mockCertification?.mockDatasourcePath,
      mockDataPath: checkResult.mockCertification?.mockDataPath,
      diFiles: diFiles,
      getItTypes: checkResult.resolvedTypes,
      engineCheckPassed: checkResult.passed,
      engineCheckFailures: checkResult.failures,
      generatedFiles: files.map((file) => file.path).toList(),
      // Spec 1098: attribute the receipt to the active feature contract
      // when one is in play (grouped copy lands under .zfa/receipts/<id>/).
      featureId: context.core.feature?.id,
      // Spec 1110: record which mock double the cycle targets — the
      // --fail preset's throwing twin ('failing') vs the certified mock
      // ('succeeding', the default).
      failureMode: context.data['fail'] == true ? 'failing' : 'succeeding',
    );
    final receiptPath = p.relative(receiptFile.path, from: projectRoot);

    // Issue #1109: the v2 engine receipt — specs/<feature>/tdd/
    // engine.receipt.json with the CERT-GATE shape (per-method
    // mock_certified + mock_class, sorted source_files). Resolution:
    // explicit --engine-feature → active feature contract → pinned
    // .specify/feature.json → the entity snake (fresh projects).
    // Written even when some methods are uncertified — the `false`
    // values are the #1014 CERT-GATE signal.
    final v2Feature = (context.data['feature'] as String?)?.isNotEmpty == true
        ? context.data['feature'] as String
        : context.core.feature?.id ??
              EngineReceiptWriter.pinnedFeature(projectRoot) ??
              EngineReceiptWriter.engineFeatureFallback(entityName);
    final v2ReceiptFile = await writer.writeV2(
      projectRoot: projectRoot,
      feature: v2Feature,
      entityName: entityName,
      methods: [
        for (final method in methods)
          EngineReceiptMethod(
            name: method,
            mockCertified:
                checkResult.mockCertification?.methods[method] == true,
            mockClass: checkResult.mockCertification?.mockClass,
          ),
      ],
      // Contract: project-root relative, deduped, sorted (the writer
      // sorts; generators may report absolute or relative paths). The
      // entity file is included — the chain's `entity create` step
      // writes it before the plugin transaction, so it never appears in
      // the transaction's generated-file list.
      sourceFiles: {
        slice.entityFile,
        ...files
            .map((file) => file.path)
            .map(
              (path) => p.isAbsolute(path)
                  ? p.relative(path, from: projectRoot)
                  : path,
            ),
      }.toList(),
    );
    final v2ReceiptPath = p.relative(v2ReceiptFile.path, from: projectRoot);

    if (format == 'json') {
      print(
        jsonEncode({
          'engine_receipt': receiptPath,
          'engine_receipt_v2': v2ReceiptPath,
          'engine_check': {
            'passed': checkResult.passed,
            'getit_types': checkResult.resolutions.length,
            'getit_types_resolved': checkResult.resolvedTypes.length,
            'mock_certified': checkResult.mockCertification?.certified,
            'failures': [
              for (final failure in checkResult.failures) failure.toJson(),
            ],
          },
        }),
      );
    } else {
      print('\n🔍 Engine check: $entityName');
      final certification = checkResult.mockCertification;
      if (certification != null) {
        for (final entry in certification.methods.entries) {
          print(
            '  ${entry.value ? "✅" : "❌"} mock ${entry.key} '
            '${entry.value ? "certified" : "uncertified"}',
          );
        }
      }
      for (final resolution in checkResult.resolutions) {
        final target =
            resolution.diRegistrationFile ?? resolution.declaringFile;
        print(
          '  ${resolution.resolved ? "✅" : "❌"} '
          'getIt<${resolution.typeName}> (${target ?? "dangling"})',
        );
      }
      print('🧾 Engine receipt: $receiptPath');
      print('🧾 Engine receipt v2: $v2ReceiptPath');
    }

    if (checkResult.passed) {
      if (format != 'json') {
        print(
          '✅ Engine check passed for "$entityName" '
          '(${checkResult.resolvedTypes.length} getIt references resolved).',
        );
      }
      return true;
    }

    if (format != 'json') {
      print(
        '❌ Engine check failed for "$entityName" '
        '(${checkResult.failures.length} finding(s)):',
      );
      for (final failure in checkResult.failures) {
        print('❌ ${failure.message}');
      }
    }
    exitCode = 1;
    return false;
  }

  /// Returns the skip reason when [entityName] normalizes to a feature
  /// disabled in .zfa.json's `features:` section, or null when generation
  /// should proceed (no flags declared, feature enabled/unknown).
  String? _disabledFeatureSkipReason(String entityName) {
    final FeatureFlagConfig flagConfig;
    try {
      flagConfig = FeatureFlagConfig.load(projectRoot: manager.projectRoot);
    } on FeatureConfigException catch (e) {
      throw MakeCommandException(e.message);
    }
    if (flagConfig.isEmpty) return null;

    final flagName = pascalToKebab(entityName);
    final resolved = flagConfig.resolve();
    if (resolved.disabled.contains(flagName)) {
      return 'feature "$flagName" is disabled in .zfa.json — no code '
          'generated for $entityName (enable it with '
          '`zfa feature enable $flagName`)';
    }
    return null;
  }
}

/// Thrown when `zfa make` cannot proceed because of an entity-contract
/// violation (e.g. an id-less entity — issue #307).
///
/// The CLI runner's catch-all prints the message and exits 1; tests using
/// `runCapturing` catch it without terminating the isolate.
class MakeCommandException implements Exception {
  final String message;

  const MakeCommandException(this.message);

  @override
  String toString() => message;
}
