import 'dart:io';
import 'package:args/command_runner.dart';
import 'package:path/path.dart' as path;

import '../../commands/mock_command.dart';
import '../../core/generator_options.dart';
import '../../core/plugin_system/capability.dart';
import '../../core/plugin_system/cli_aware_plugin.dart';
import '../../core/plugin_system/plugin_interface.dart';
import '../../core/plugin_system/plugin_context.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import '../../core/project/project_root.dart';
import '../../models/generated_file.dart';
import '../../models/generator_config.dart';
import '../../skew/skew_contract.dart';
import '../../utils/entity_analyzer.dart';
import '../../utils/entity_field_resolver.dart';
import '../../utils/entity_utils.dart';
import '../../utils/file_utils.dart';
import '../../utils/string_utils.dart';
import '../../utils/project_flavor.dart';
import '../method_append/builders/inject_builder.dart';
import '../method_append/builders/method_append_builder.dart';
import '../method_append/capabilities/inject_capability.dart';
import '../method_append/capabilities/method_capability.dart';
import '../di/builders/simulation_binding_builder.dart';
import 'builders/mock_builder.dart';
import 'capabilities/create_mock_capability.dart';
import 'capabilities/certify_mock_capability.dart';
import 'capabilities/dependency_mock_capability.dart';
import 'capabilities/explain_mock_capability.dart';
import 'capabilities/json_mock_capability.dart';

/// Manages mock data and provider generation for testing.
class MockPlugin extends FileGeneratorPlugin implements CliAwarePlugin {
  final String outputDir;
  final GeneratorOptions options;
  late final MockBuilder mockBuilder;
  final MethodAppendBuilder methodAppendBuilder;
  final InjectBuilder injectBuilder;
  final FileSystem fileSystem;

  MockPlugin({
    required this.outputDir,
    this.options = const GeneratorOptions(),
    MethodAppendBuilder? methodAppendBuilder,
    InjectBuilder? injectBuilder,
    FileSystem? fileSystem,
  }) : fileSystem = fileSystem ?? FileSystem.create(),
       methodAppendBuilder =
           methodAppendBuilder ??
           MethodAppendBuilder(outputDir: outputDir, options: options),
       injectBuilder =
           injectBuilder ??
           InjectBuilder(outputDir: outputDir, options: options) {
    mockBuilder = MockBuilder(
      outputDir: outputDir,
      options: options,
      fileSystem: this.fileSystem,
    );
  }

  @override
  List<ZuraffaCapability> get capabilities => [
    CreateMockCapability(this),
    CertifyMockCapability(this),
    DependencyMockCapability(this),
    JsonMockCapability(this),
    // Spec 1121: the explain surface is a capability so `zfa manifest`
    // surfaces it; its CLI grammar is the manual MockExplainCommand.
    MockExplainCapability(),
    MethodCapability(
      this,
      methodAppendBuilder: methodAppendBuilder,
      targetType: 'mock',
    ),
    InjectCapability(this, injectBuilder: injectBuilder, targetType: 'mock'),
  ];

  @override
  Command createCommand() => MockCommand(this);

  @override
  String get id => 'mock';

  @override
  String get name => 'Mock Plugin';

  @override
  String get version => '1.0.0';

  @override
  String? get configKey => 'mockByDefault';

  @override
  JsonSchema get configSchema => {
    'type': 'object',
    'properties': {
      'mock-data-only': {
        'type': 'boolean',
        'default': false,
        'description': 'Only generate mock data, not providers',
      },
      'mock-json': {
        'type': 'boolean',
        'default': false,
        'description': 'Generate JSON mock data with fromJson-based helpers',
      },
      // Spec 1110 (issue #1110): declared on the plugin schema so
      // MakeCommand auto-exposes `--fail` and buildContext flows the
      // parsed value into the generation context.
      'fail': {
        'type': 'boolean',
        'default': false,
        'description':
            'Emit the <Entity>FailingMockProvider: a throwing double whose '
            'every method throws the sealed failure type (the failure-path '
            'twin of the certified mock; spec 1110)',
      },
    },
  };

  @override
  Future<List<GeneratedFile>> generateWithContext(PluginContext context) async {
    final config = GeneratorConfig(
      name: context.core.name,
      outputDir: context.core.outputDir,
      dryRun: context.core.dryRun,
      force: context.core.force,
      verbose: context.core.verbose,
      revert: context.core.revert,
      // #294: default to the canonical CRUD method set used by the
      // di/usecase/test/state/controller/datasource/repository plugins
      // (['get', 'update', 'toggle']) so `--preset=crud --with=mock`
      // generates a fully-implemented mock datasource instead of an
      // empty class that fails `implements` with `non_abstract_class_inherits_abstract_member`.
      // Issue #1027: service mode conforms to the declared service
      // interface instead — the entity-CRUD default would crash there.
      methods:
          context.data['methods']?.cast<String>().toList() ??
          (context.get<bool>('no-entity') == true ||
                  context.data['service'] != null
              ? []
              : ['get', 'update', 'toggle']),
      domain: context.data['domain'],
      repo: context.data['repo'],
      generateMock: true,
      generateMockDataOnly: context.get<bool>('mock-data-only') ?? false,
      generateMockJson: context.get<bool>('mock-json') ?? false,
      mockJsonDomain: context.data['mock-json-domain'],
      noEntity: context.data['no-entity'] == true,
      // Spec 1110 (issue #1110): the `--fail` mock preset flows from the
      // CLI (make engine Login --fail / mock create Login --fail) through
      // the shared context into the generator chain.
      failMock: context.data['fail'] == true,
      // #294: read id-field / query-field from the CLI/MakeCommand-resolved
      // context so generators don't hardcode `EntityFields.id` for
      // entities whose id field is e.g. `depotId`.
      idField: context.data['id-field'] ?? 'id',
      idFieldType: context.data['id-field-type'] ?? 'String',
      queryField: context.data['query-field'] ?? 'id',
      queryFieldType: context.data['query-field-type'],
      generateData: context.data['data'] == true,
      generateDataSource: context.data['datasource'] == true,
      generateRepository: context.data['repository'] == true,
      appendToExisting:
          context.data['append'] == true ||
          context.data['method_append'] == true,
      paramsType: context.data['params'],
      returnsType: context.data['returns'],
      useCaseType: context.data['type'] ?? 'usecase',
      // Issue #2042: the CodeGenerator pipeline (zuraffa_flutter's entry
      // point) hands the VPC flags to plugins through the context data —
      // `GeneratorConfig.toJson()` emits them as 'vpcs'/'view'/'presenter'/
      // 'controller'/'state' and the view/presenter/controller/route plugins
      // read those exact keys. The mock plugin dropped them, so the five
      // flags reached `MockBuilder`'s #2040 presentation-only guard as their
      // `false` defaults and the mock data fixture stayed skipped on this
      // path (a direct `MockBuilder` call carries the flags itself, which is
      // why the #2040 regression test kept passing). Mirror the siblings.
      generateVpcs: context.get<bool>('vpc') ?? context.data['vpcs'] == true,
      generateView: context.data['view'] == true,
      generatePresenter: context.data['presenter'] == true,
      generateController: context.data['controller'] == true,
      generateState: context.data['state'] == true,
    );

    return generate(config, context: context);
  }

  @override
  Future<List<GeneratedFile>> generate(
    GeneratorConfig config, {
    PluginContext? context,
  }) async {
    // Issue #970: a json-only config (`zfa mock json X`, spec 008) is an
    // explicit mock request too — the old gate returned [] for it, so the
    // CLI printed "✅ JSON mock data generated" while writing ZERO files
    // (the exact lying-success class this spec kills). Every other caller
    // (make pipeline) sets generateMock, so admitting json-only configs
    // changes no working path's output.
    if (!config.generateMock &&
        !config.generateMockDataOnly &&
        !config.generateMockJson &&
        !config.revert) {
      return [];
    }
    if (config.outputDir != outputDir ||
        config.dryRun != options.dryRun ||
        config.force != options.force ||
        config.verbose != options.verbose ||
        config.revert != options.revert) {
      final delegator = MockPlugin(
        outputDir: config.outputDir,
        options: GeneratorOptions(
          dryRun: config.dryRun,
          force: config.force,
          verbose: config.verbose,
          revert: config.revert,
        ),
        fileSystem: context?.fileSystem,
      );
      return delegator.generate(config, context: context);
    }

    if (config.noEntity) {
      return [];
    }

    // Issue #1886: derive the identity member from the entity instead of
    // hardcoding `id`. Standalone `zfa mock create` (and any other caller
    // that did not pre-resolve via MakeCommand) used to leave
    // `config.idField` at its `id` default, so an entity whose identity is
    // e.g. `userId` produced a mock whose `item.id` / `params.id` access
    // did not compile. Resolve here, mirroring MakeCommand, so every entry
    // point shares one resolution. Service-mode mocks conform to the
    // declared service interface and keep the default.
    //
    // PR #1904 review: resolve only while `idField` is still the `id`
    // sentinel, so an explicit `--id-field` from the make pipeline wins
    // (MakeCommand guards its own resolution the same way). Prefer the
    // caller's project root over assuming `outputDir` is `<root>/lib/src`.
    var resolvedConfig = config;
    if (config.service == null && config.idField == 'id') {
      final contextRoot = context?.core.projectRoot;
      final projectRoot = contextRoot != null && contextRoot.isNotEmpty
          ? contextRoot
          : Directory(config.outputDir).parent.parent.path;
      final resolution = EntityFieldResolver.resolveIdField(
        entityName: config.repo != null
            ? config.repo!.replaceAll('Repository', '')
            : config.name,
        projectRoot: projectRoot,
      );
      if (resolution != null && !resolution.isValueObject) {
        if (resolution.hasId && resolution.idField != null) {
          resolvedConfig = config.copyWith(
            idField: resolution.idField!.name,
            idFieldType: resolution.idField!.nonNullableType,
          );
        } else {
          final representative = EntityFieldResolver.resolveRepresentativeField(
            entityName: config.repo != null
                ? config.repo!.replaceAll('Repository', '')
                : config.name,
            projectRoot: projectRoot,
          );
          if (representative != null) {
            resolvedConfig = config.copyWith(
              idField: representative.name,
              idFieldType: representative.nonNullableType,
            );
          } else {
            resolvedConfig = config.copyWith(idFieldType: 'NoParams');
          }
        }
      }
    }
    config = resolvedConfig;

    final fs = context?.fileSystem ?? fileSystem;
    final builder = context != null
        ? MockBuilder(outputDir: outputDir, options: options, fileSystem: fs)
        : mockBuilder;

    // If mocks were explicitly requested, always generate/append.
    //
    // Issue #770: an explicit mock request must never be a silent no-op.
    // (Issue #970 adds the json-only request to that contract.)
    if (config.generateMock ||
        config.generateMockDataOnly ||
        config.generateMockJson) {
      final files = await builder.generate(config);

      // Spec 893 (T002, FR-002): `zfa mock create` generates the DI
      // registration for mocks — the simulation binding is emitted
      // alongside the mock datasource so the flavor is a first-class
      // output of the generation workflow, never hand-wired.
      if (config.generateMock &&
          !config.generateMockDataOnly &&
          !config.revert) {
        final entityName = config.repo != null
            ? config.repo!.replaceAll('Repository', '')
            : config.name;
        // Issue #1747 (review #3): resolve the same target the builder
        // uses (custom-use-case returns type) so the two sites cannot
        // disagree for custom-use-case configs.
        final targetEntity =
            config.isCustomUseCase && config.returnsType != null
            ? EntityUtils.extractEntityTypes(config.returnsType!).firstOrNull ??
                  entityName
            : entityName;
        // Issue #1037: an enum entity has no CRUD datasource surface, so
        // it gets no simulation binding either — and the binding emitter
        // must not run for it. Issue #1747 extends exactly that treatment
        // to any OTHER type whose source carries no CRUD surface (a plain
        // DTO or value class): MockBuilder declines to write the datasource
        // pair for it, so a binding here would import two files that were
        // never emitted and break the build a second way. A pre-#1037 /
        // pre-#1747 run may have left the class-shaped artifacts on disk;
        // purge them (generated-marker files only) and rebuild the
        // simulation index so one re-run heals the tree. The predicate is
        // shared with the builder ([EntityAnalyzer.lacksCrudSurface]) so
        // the two can never disagree.
        final fixtureOnlyEntity =
            EntityAnalyzer.isEnum(targetEntity, outputDir, fileSystem: fs) ||
            (!config.hasService &&
                EntityAnalyzer.lacksCrudSurface(
                  targetEntity,
                  outputDir,
                  fileSystem: fs,
                ) &&
                !EntityAnalyzer.hasDeclaredDataSourceInterface(
                  targetEntity,
                  outputDir,
                  fileSystem: fs,
                ) &&
                EntityAnalyzer.methodsRequireCrudSurface(config.methods));
        if (fixtureOnlyEntity) {
          final purged = await _purgeCrudDatasourceArtifacts(
            targetEntity,
            fs,
            dryRun: options.dryRun,
          );
          // The index must never outlive its bindings: a pre-#1037 run can
          // leave it importing this entity's binding even when the binding
          // file is already gone (a previous heal removed it), so the
          // stale-reference check runs independently of this run's purge
          // count (#1037).
          final healer = SimulationBindingEmitter(
            outputDir: outputDir,
            options: options,
            fileSystem: fs,
          );
          final indexPath = path.join(healer.simulationDir, 'index.dart');
          var indexReferencesEntity = false;
          if (await fs.exists(indexPath)) {
            try {
              indexReferencesEntity = (await fs.read(indexPath)).contains(
                '${StringUtils.camelToSnake(targetEntity)}'
                '_simulation_datasource_di.dart',
              );
            } catch (_) {
              indexReferencesEntity = false;
            }
          }
          if (purged.isNotEmpty || indexReferencesEntity) {
            final index = await healer.regenerateIndex(pendingFiles: const []);
            if (index != null) {
              files.add(index);
            } else {
              // Every binding is gone — regenerateIndex detects nothing
              // and returns null, so the stale index is rewritten as the
              // empty skeleton instead of being left behind (#1037).
              if (await fs.exists(indexPath)) {
                final flavor = await detectProjectFlavor(outputDir, fileSystem);
                final coreImport = flavor == ProjectFlavor.flutter
                    ? 'package:zuraffa_flutter/zuraffa_flutter.dart'
                    : 'package:zuraffa/zuraffa.dart';
                final simulationImport = 'package:zuraffa/simulation.dart';
                files.add(
                  await FileUtils.writeFile(
                    indexPath,
                    SimulationBindingEmitter.builder.buildIndexFile(
                      registrations: const [],
                      coreImport: coreImport,
                      simulationImport: simulationImport,
                    ),
                    'di_simulation_index',
                    force: true,
                    dryRun: options.dryRun,
                    verbose: options.verbose,
                    fileSystem: fs,
                  ),
                );
              }
            }
          }
        } else {
          final emitter = SimulationBindingEmitter(
            outputDir: outputDir,
            options: options,
            fileSystem: fs,
          );
          // Issue #1197: the simulation binding imports
          // package:zuraffa/simulation.dart (spec 893). Refuse when the
          // target's resolved core predates the simulation barrel
          // instead of emitting a binding that cannot compile.
          SkewContract.requireSurfaces(
            projectRoot: context?.core.projectRoot.isNotEmpty == true
                ? context!.core.projectRoot
                : ProjectRoot.safeCurrentPath(),
            command: 'zfa mock (simulation binding)',
            requiredUris: ['simulation.dart'],
          );
          // Issue #1031: the simulation binding must follow the shape the
          // mock lane actually generated. Service mode emits
          // `<Name>Service` + `<Name>MockProvider` and never a datasource
          // pair, so it gets the service-shaped binding
          // (`<Name>Service` -> `<Name>MockProvider`); the datasource shape
          // (`<Entity>DataSource` -> `<Entity>MockDataSource`) stays
          // authoritative for the entity/datasource lane only.
          final serviceName = config.effectiveService;
          final serviceSnake = config.serviceSnake;
          final providerName = config.effectiveProvider;
          final GeneratedFile binding;
          if (config.hasService &&
              serviceName != null &&
              serviceSnake != null &&
              providerName != null) {
            // Mirror DiPlugin._generateServiceDI's import resolution:
            // prefer the domain-scoped service file when it exists on
            // disk, else the domain-less layout.
            final domainServicePath = path.join(
              outputDir,
              'domain',
              'services',
              config.effectiveDomain,
              '$serviceSnake.dart',
            );
            final serviceImport = await fs.exists(domainServicePath)
                ? '../../domain/services/${config.effectiveDomain}/$serviceSnake.dart'
                : '../../domain/services/$serviceSnake.dart';
            // MockProviderBuilder always writes the mock provider under
            // data/providers/<domain>/ in service mode (`hasService`).
            final mockProviderName = providerName.replaceAll(
              'Provider',
              'MockProvider',
            );
            final mockProviderSnake = StringUtils.camelToSnake(
              mockProviderName,
            );
            final mockProviderImport =
                '../../data/providers/${config.effectiveDomain}/$mockProviderSnake.dart';
            binding = await emitter.emitServiceBinding(
              serviceName: serviceName,
              mockProviderName: mockProviderName,
              serviceImport: serviceImport,
              mockProviderImport: mockProviderImport,
            );
          } else {
            binding = await emitter.emitBinding(entityName: entityName);
          }
          files.add(binding);
          final simulationIndex = await emitter.regenerateIndex(
            pendingFiles: [binding],
          );
          if (simulationIndex != null) {
            files.add(simulationIndex);
          }
          // Keep an existing app-level composition root wired with
          // `registerSimulationBindings(getIt);` (idempotent append).
          //
          // Spec 1002: skip the append when the di plugin is co-active in
          // THIS run — di runs after mock (DiPlugin.runAfter includes
          // 'mock') and its own main-index regeneration already wires
          // `registerSimulationBindings` via the simulation-index
          // detection (spec 893 FR-002). Running the append here as well
          // would create a second transaction operation for
          // `di/index.dart` and fail the commit with "Multiple
          // operations" — the di+mock-in-one-run conflict the engine
          // preset had to fix.
          final diCoActive = context?.isActive('di') ?? false;
          if (!diCoActive) {
            final mainIndex = await emitter.syncMainIndex();
            if (mainIndex != null) {
              files.add(mainIndex);
            }
          }
        }
      }

      return files;
    }

    // If not explicitly requested, only run if we are appending to existing mocks
    if (config.appendToExisting) {
      final entityName = config.repo != null
          ? config.repo!.replaceAll('Repository', '')
          : config.name;
      final entitySnake = StringUtils.camelToSnake(entityName);
      final mockPath = path.join(
        outputDir,
        'data',
        'datasources',
        entitySnake,
        '${entitySnake}_mock_datasource.dart',
      );

      final providerSnake = config.providerSnake;
      if (providerSnake != null) {
        final providerMockPath = path.join(
          outputDir,
          'data',
          'providers',
          config.effectiveDomain,
          '${providerSnake}_mock_provider.dart',
        );
        if (await fs.exists(providerMockPath)) {
          return builder.generate(config);
        }
      }

      if (await fs.exists(mockPath)) {
        return builder.generate(config);
      }
    }

    return [];
  }

  /// Issue #1037/#1747 self-heal: removes the class-shaped datasource
  /// artifacts an older run left on disk for a type the mock lane now
  /// treats as fixture-only (an enum entity, or any source that declares no
  /// CRUD surface). Only files carrying the generated marker are deleted —
  /// a hand-written file in those paths is never touched. Returns the
  /// removed relative paths (for the honest log the caller prints).
  Future<List<String>> _purgeCrudDatasourceArtifacts(
    String entityName,
    FileSystem fs, {
    bool dryRun = false,
  }) async {
    // Issue #1931: never purge a mock datasource for an entity that
    // declares a `<Entity>DataSource` interface with methods — that
    // interface is exactly what makes the mock datasource meaningful.
    if (EntityAnalyzer.hasDeclaredDataSourceInterface(
      entityName,
      outputDir,
      fileSystem: fs,
    )) {
      return const [];
    }
    const marker = '// GENERATED - DO NOT EDIT';
    final entitySnake = StringUtils.camelToSnake(entityName);
    final candidates = <String>[
      // The shared datasource interface (`<entity>_datasource.dart`) is
      // NOT purged here: it is owned by the datasource plugin and is
      // still referenced by the repository + DI layers even for an
      // entity with no CRUD surface, so deleting it breaks the build
      // (#1747 downstream-compile gate). Only mock-specific artifacts
      // that the mock lane owns are eligible for purge.
      path.join(
        outputDir,
        'data',
        'datasources',
        entitySnake,
        '${entitySnake}_mock_datasource.dart',
      ),
      path.join(
        outputDir,
        'di',
        'simulation',
        '${entitySnake}_simulation_datasource_di.dart',
      ),
      path.join(
        outputDir,
        'data',
        'datasources',
        entitySnake,
        '${entitySnake}_failing_mock_provider.dart',
      ),
    ];
    final purged = <String>[];
    for (final candidate in candidates) {
      if (!await fs.exists(candidate)) continue;
      try {
        final content = await fs.read(candidate);
        if (!content.contains(marker)) continue;
      } catch (_) {
        // Unreadable file in a generated path — leave it; the build gate
        // will name it if it is actually broken.
        continue;
      }
      if (dryRun) {
        // Dry-run: do not delete or trigger index rebuilds.
        continue;
      }
      await fs.delete(candidate);
      purged.add(candidate);
    }
    return purged;
  }
}
