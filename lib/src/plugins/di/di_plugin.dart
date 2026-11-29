import 'package:analyzer/dart/ast/ast.dart' as ast;
import 'package:args/command_runner.dart';
import 'package:code_builder/code_builder.dart';
import 'package:path/path.dart' as path;

import 'dart:io';

import '../../commands/modular_di_command.dart';
import '../../core/ast/append_executor.dart';
import '../../core/ast/ast_helper.dart';
import '../../core/ast/file_parser.dart';
import '../../core/ast/strategies/append_strategy.dart';
import '../../core/generator_options.dart';
import '../../core/plugin_system/capability.dart';
import '../../core/plugin_system/cli_aware_plugin.dart';
import '../../core/plugin_system/plugin_interface.dart';
import '../../core/plugin_system/plugin_context.dart';
import '../../core/context/file_system.dart';
import '../../core/project/project_root.dart';
import '../../models/generated_file.dart';
import '../../models/generator_config.dart';
import '../../package/package_mode.dart';
import '../../skew/skew_contract.dart';
import '../../utils/file_utils.dart';
import '../../utils/project_flavor.dart';
import '../../utils/string_utils.dart';
import 'builders/di_module_builder.dart';
import 'builders/package_registrar_builder.dart';
import 'builders/registration_builder.dart';
import 'builders/service_locator_builder.dart';
import 'builders/simulation_binding_builder.dart';
import 'capabilities/create_di_capability.dart';
import 'capabilities/register_capability.dart';
import 'capabilities/verify_capability.dart';
import 'detectors/registration_detector.dart';

/// Configures dependency injection registrations for generated code.
class DiPlugin extends FileGeneratorPlugin implements CliAwarePlugin {
  final String outputDir;
  final GeneratorOptions options;
  final RegistrationBuilder registrationBuilder;
  final RegistrationDetector registrationDetector;
  final AppendExecutor appendExecutor;
  final ServiceLocatorBuilder serviceLocatorBuilder;
  final PackageRegistrarBuilder packageRegistrarBuilder;
  final FileSystem fileSystem;

  /// Resolved zuraffa barrel import for the target project flavor.
  /// Set once in [generate] before any sub-generators run.
  String _coreImport = 'package:zuraffa/zuraffa.dart';
  String _simulationImport = 'package:zuraffa/simulation.dart';

  /// Creates a [DiPlugin].
  DiPlugin({
    required this.outputDir,
    this.options = const GeneratorOptions(),
    this.registrationBuilder = const RegistrationBuilder(),
    this.registrationDetector = const RegistrationDetector(),
    this.appendExecutor = const AppendExecutor(),
    this.serviceLocatorBuilder = const ServiceLocatorBuilder(),
    this.packageRegistrarBuilder = const PackageRegistrarBuilder(),
    FileSystem? fileSystem,
  }) : fileSystem = fileSystem ?? FileSystem.create();

  @override
  List<ZuraffaCapability> get capabilities => [
    CreateDiCapability(this),
    RegisterCapability(this),
    // Spec 0974 (issue #974): the verify gate — `zfa di verify`.
    DiVerifyCapability(this),
  ];

  @override
  Command createCommand() => ModularDiCommand(this);

  @override
  String get id => 'di';

  @override
  String get name => 'DI Plugin';

  @override
  String get version => '1.0.0';

  @override
  String? get configKey => 'diByDefault';

  @override
  List<String> get runAfter => [
    'usecase',
    'repository',
    'service',
    'datasource',
    'provider',
    'view',
    'presenter',
    'controller',
    // Spec 1002: `mock` runs BEFORE di. Without this edge the topological
    // sort kept the request order (…datasource, di, mock), di wrote
    // `di/index.dart`, and the mock plugin's simulation-index sync then
    // appended to the same path inside the same transaction — a second
    // operation for `di/index.dart` and a hard "Multiple operations"
    // commit conflict (any `--with=mock` run with a di-including preset
    // failed). With mock first, di's own main-index regeneration already
    // wires `registerSimulationBindings` through its simulation-index
    // detection (spec 893 FR-002), so nothing is lost and the file is
    // written exactly once.
    'mock',
  ];

  @override
  JsonSchema get configSchema => {
    'type': 'object',
    'properties': {
      'use-mock': {
        'type': 'boolean',
        'default': false,
        'description': 'Use mock providers in DI',
      },
      'framework': {
        'type': 'string',
        'enum': ['get_it'],
        'default': 'get_it',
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
      // #284: Apply the same entity-methods default the usecase/repository
      // plugins use, so DI sees `isEntityBased=true` for canonical
      // `zfa make Product --preset=crud` invocations and routes to
      // _generateEntityUseCaseDIFiles (per-method DI files matching the
      // per-method usecases the usecase plugin emits).  Without this default,
      // DI falls into the _generateCustomUseCaseDI branch and emits
      // `product_usecase_di.dart` referencing a `ProductUseCase`
      // class that is never generated, breaking the build.
      //
      // Spec #972 FR-5 alignment (surfaced by issue #1194's boot test):
      // the usecase plugin's default vocabulary is `['get', 'update']` —
      // toggle is generated only when explicitly requested via --methods.
      // The stale `toggle` here emitted a `toggle_<entity>_usecase_di.dart`
      // importing a usecase class that is never generated by default, so
      // the canonical fresh slice did not even compile. The DI default now
      // matches the usecase plugin exactly.
      methods:
          context.data['methods']?.cast<String>().toList() ??
          (context.get<bool>('no-entity') == true ? [] : ['get', 'update']),
      domain: context.data['domain'],
      repo: context.data['repo'],
      service: context.data['service'],
      usecases: context.data['usecases']?.cast<String>().toList() ?? [],
      generateDi: true,
      useMockInDi: context.get<bool>('use-mock') ?? false,
      diFramework: context.get<String>('framework') ?? 'get_it',
      generateUseCase:
          context.data['usecase'] == true ||
          context.data['generateUseCase'] == true,
      generateRepository:
          context.data['repository'] == true ||
          context.data['generateRepository'] == true,
      generateDataSource:
          context.data['datasource'] == true ||
          context.data['generateDataSource'] == true,
      generateData:
          context.data['data'] == true || context.data['generateData'] == true,
      generateService:
          context.isActive('service') ||
          context.data['generateService'] == true,
      useService:
          context.data['use-service'] == true ||
          context.data['useService'] == true,
      enableCache: _resolveEnableCache(context),
      enableSqlite: _resolveEnableSqlite(context),
      noEntity: context.data['no-entity'] == true,
    );

    return generate(config, context: context);
  }

  bool _resolveEnableCache(PluginContext context) {
    final normalizedOptions = context.getShared<Map<String, dynamic>>(
      'normalizedOptions',
    );
    if (normalizedOptions != null && normalizedOptions.containsKey('cache')) {
      return normalizedOptions['cache'] == true;
    }
    if (context.data.containsKey('enableCache')) {
      return context.data['enableCache'] == true;
    }
    return context.data['cache'] == true;
  }

  bool _resolveEnableSqlite(PluginContext context) {
    final normalizedOptions = context.getShared<Map<String, dynamic>>(
      'normalizedOptions',
    );
    if (normalizedOptions != null && normalizedOptions.containsKey('sqlite')) {
      return normalizedOptions['sqlite'] == true;
    }
    if (context.data.containsKey('enableSqlite')) {
      return context.data['enableSqlite'] == true;
    }
    return context.data['sqlite'] == true;
  }

  @override
  Future<List<GeneratedFile>> generate(
    GeneratorConfig config, {
    PluginContext? context,
  }) async {
    if (!config.generateDi && !config.revert) {
      return [];
    }

    // Issue #1197: the datasource DI registration files and the
    // simulation binding import package:zuraffa/simulation.dart
    // (spec 893). When the target's resolved core predates the
    // simulation barrel, refuse up front — the two-end floor — instead
    // of emitting DI files that cannot compile on the consumer.
    if (!config.hasService &&
        !config.isOrchestrator &&
        (config.generateDataSource ||
            config.generateData ||
            config.useMockInDi)) {
      SkewContract.requireSurfaces(
        projectRoot: _skewProjectRoot(context),
        command: 'zfa di (simulation-coupled DI)',
        requiredUris: ['simulation.dart'],
      );
    }

    if (config.outputDir != outputDir ||
        config.dryRun != options.dryRun ||
        config.force != options.force ||
        config.verbose != options.verbose ||
        config.revert != options.revert) {
      final delegator = DiPlugin(
        outputDir: config.outputDir,
        options: GeneratorOptions(
          dryRun: config.dryRun,
          force: config.force,
          verbose: config.verbose,
          revert: config.revert,
        ),
        registrationBuilder: registrationBuilder,
        registrationDetector: registrationDetector,
        appendExecutor: appendExecutor,
        serviceLocatorBuilder: serviceLocatorBuilder,
        packageRegistrarBuilder: packageRegistrarBuilder,
        fileSystem: context?.fileSystem,
      );
      return delegator.generate(config, context: context);
    }

    final fs = context?.fileSystem ?? fileSystem;
    final files = <GeneratedFile>[];

    // Issue #1454: detect the target project's flavor so Flutter apps get
    // `package:zuraffa_flutter/zuraffa_flutter.dart` imports while pure
    // Dart and unknown-flavor projects keep `package:zuraffa/zuraffa.dart`.
    // #2221: the walk-up must start at an ABSOLUTE path — `config.outputDir`
    // is the relative 'lib/src' constant, so without anchoring the flavor
    // resolved against the process CWD (in-process dispatches made the
    // detection read whatever directory the embedder happened to sit in).
    final flavor = await detectProjectFlavor(
      path.join(
        context?.core.projectRoot ?? Directory.current.path,
        config.outputDir,
      ),
      fs,
    );
    _coreImport = _resolveCoreImport(flavor);
    _simulationImport = _resolveSimulationImport(flavor);

    // Spec 025 (FR-010/FR-011): the package-shape marker in the project's
    // build.yaml switches the emission tail from the app locator pair
    // (di/index.dart setupDependencies + service_locator.dart) to the
    // package registrar — same command, package-appropriate output.
    final packageMode = PackageMode.isEnabledForOutput(
      config.outputDir,
      fileSystem: fs,
    );

    if (config.generateUseCase) {
      files.addAll(await _generateUseCaseDIFiles(config, fs));
    }

    // Issue #2165 (ZFA-017): an entity-based feature emits a
    // `di/<entity>_module.dart` that registers the generated
    // `<Entity>descriptor` into the ZfaTypeRegistry, so mock-first
    // ZfaStore.backend<T>() / ZfaQuery<T> surfaces resolve the entity
    // without naming it. Pure code_builder; idempotent by the registry's
    // identical-descriptor no-op contract. Emitted only for a `@ZorphyEntity`
    // — a plain entity has no `descriptor`, and the module would not compile.
    if (config.isEntityBased) {
      final moduleFile = await _generateEntityModule(config, fs);
      if (moduleFile != null) files.add(moduleFile);
    }

    var emitSimulationBinding = false;
    if (!config.hasService && !config.isOrchestrator) {
      if (config.generateDataSource || config.generateData) {
        if (config.enableCache) {
          files.add(await _generateRemoteDataSourceDI(config, fs));
          files.add(await _generateLocalDataSourceDI(config, fs));
        } else if (config.enableSync) {
          files.add(await _generateLocalDataSourceDI(config, fs));
          files.add(await _generateRemoteDataSourceDI(config, fs));
        } else if (config.enableSqlite) {
          files.add(await _generateSqliteDataSourceDI(config, fs));
        } else if (config.useMockInDi) {
          files.add(await _generateMockDataSourceDI(config, fs));
          emitSimulationBinding = true;
        } else if (config.generateLocal) {
          files.add(await _generateLocalDataSourceDI(config, fs));
        } else {
          files.add(await _generateRemoteDataSourceDI(config, fs));
        }
      }

      if (config.generateRepository || config.generateData) {
        files.add(await _generateRepositoryDI(config, fs));
      }

      if (config.generateMock &&
          !config.generateMockDataOnly &&
          (config.generateData || config.generateDataSource)) {
        files.add(await _generateMockDataSourceDI(config, fs));
        emitSimulationBinding = true;
      }
    }

    // Spec 893 (T002): the simulation binding is generated, not
    // hand-wired. Whenever a mock datasource DI registration was emitted,
    // the matching simulation binding + di/simulation/ index are emitted
    // too (FR-002, SC-003). Runs before the index regeneration so the
    // app-level index picks up `registerSimulationBindings`.
    //
    // Issue #1194 (spec 1002 ordering, mirrored from MockPlugin): when
    // the mock plugin is co-active in THIS run it already emitted the
    // simulation binding + di/simulation/index (di runs after mock —
    // runAfter includes 'mock'). Emitting them here as well would create
    // a second transaction operation for the same files and fail the
    // commit ("Transaction failed"), so di defers to the mock plugin —
    // exactly the symmetry the mock plugin applies to di/index.dart.
    // Standalone di runs (zfa di / zfa make without the mock plugin)
    // keep emitting the binding themselves.
    final mockCoActive = context?.isActive('mock') ?? false;
    if (emitSimulationBinding && !config.revert && !mockCoActive) {
      final emitter = SimulationBindingEmitter(
        outputDir: outputDir,
        options: options,
        fileSystem: fs,
      );
      final simulationEntity = config.repo != null
          ? config.repo!.replaceAll('Repository', '')
          : config.name;
      final binding = await emitter.emitBinding(entityName: simulationEntity);
      files.add(binding);
      final simulationIndex = await emitter.regenerateIndex(
        pendingFiles: [binding],
      );
      if (simulationIndex != null) {
        files.add(simulationIndex);
      }
    }

    if (config.hasService && (config.generateService || config.generateData)) {
      final serviceFile = await _generateServiceDI(config, fs);
      if (serviceFile != null) {
        files.add(serviceFile);
      }

      if (config.generateData) {
        if (config.useMockInDi) {
          final mockProviderFile = await _generateMockProviderDI(config, fs);
          if (mockProviderFile != null) {
            files.add(mockProviderFile);
          }
        } else {
          final providerFile = await _generateProviderDI(config, fs);
          if (providerFile != null) {
            files.add(providerFile);
          }
        }
      }
    }

    final indexFiles = await _regenerateIndexFiles(
      files,
      revert: config.revert,
      fileSystem: fs,
      packageMode: packageMode,
    );
    files.addAll(indexFiles);

    if (packageMode) {
      // FR-004: package-level registrar instead of the app locator pair.
      final registrarFile = await _generatePackageRegistrar(
        files,
        revert: config.revert,
        fileSystem: fs,
      );
      if (registrarFile != null) {
        files.add(registrarFile);
      }
    } else {
      final serviceLocatorFile = await _generateServiceLocator(
        revert: config.revert,
        fileSystem: fs,
      );
      if (serviceLocatorFile != null) {
        files.add(serviceLocatorFile);
      }
    }

    return files;
  }

  Future<GeneratedFile> _generateRemoteDataSourceDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final baseName = config.repo != null
        ? config.repo!.replaceAll('Repository', '')
        : config.name;
    final baseSnake = StringUtils.camelToSnake(baseName);
    final dataSourceName = '${baseName}RemoteDataSource';
    final fileName = '${baseSnake}_remote_datasource_di.dart';
    final diPath = path.join(outputDir, 'di', 'datasources', fileName);
    // Issue #1176-family (mocked tier, #1194): the REPOSITORY resolves
    // the ABSTRACT datasource, and the simulation binding registers the
    // mock under that abstract. Real mode must therefore expose the
    // remote impl under the abstract too — registering only the
    // concrete made `--dart-define=SIMULATION=true` boots crash with
    // `DealRemoteDataSource is not registered` while the abstract sat
    // on the mock.
    final abstractDataSourceName = '${baseName}DataSource';
    final registrationCall = refer('getIt')
        .property('registerLazySingleton')
        .call(
          [
            Method(
              (m) => m
                ..lambda = true
                ..body = refer(dataSourceName).call([]).code,
            ).closure,
          ],
          {},
          [refer(dataSourceName)],
        );
    final abstractRegistrationCall = refer('getIt')
        .property('registerLazySingleton')
        .call(
          [
            Method(
              (m) => m
                ..lambda = true
                ..body = refer(
                  'getIt',
                ).call([], {}, [refer(dataSourceName)]).code,
            ).closure,
          ],
          {},
          [refer(abstractDataSourceName)],
        );

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$dataSourceName',
      registeredTypes: [dataSourceName, abstractDataSourceName],
      imports: [
        _coreImport,
        // Spec 893: real adapters never register under the simulation
        // flavor — mocks are served exclusively in simulation mode.
        _simulationImport,
        '../../data/datasources/$baseSnake/${baseSnake}_remote_datasource.dart',
        '../../data/datasources/$baseSnake/${baseSnake}_datasource.dart',
      ],
      body: Block(
        (b) => b
          ..statements.addAll([
            Code('if (kSimulationMode) return;'),
            registrationCall.statement,
            abstractRegistrationCall.statement,
          ]),
      ),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_datasource',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<GeneratedFile> _generateLocalDataSourceDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final baseName = config.repo != null
        ? config.repo!.replaceAll('Repository', '')
        : config.name;
    final baseSnake = StringUtils.camelToSnake(baseName);
    final dataSourceName = '${baseName}LocalDataSource';
    final fileName = '${baseSnake}_local_datasource_di.dart';
    final diPath = path.join(outputDir, 'di', 'datasources', fileName);

    final imports = <String>[
      _coreImport,
      '../../data/datasources/$baseSnake/${baseSnake}_local_datasource.dart',
    ];

    Expression constructorCall;
    if (config.cacheStorage == 'hive' || config.generateLocal) {
      imports.add('package:hive_ce_flutter/hive_ce_flutter.dart');
      imports.add('../../domain/entities/$baseSnake/$baseSnake.dart');
      final hasListMethod =
          config.methods.contains('getList') ||
          config.methods.contains('watchList');
      final boxName = hasListMethod ? '${baseSnake}s' : baseSnake;
      final boxCall = refer(
        'Hive',
      ).property('box').call([literalString(boxName)], {}, [refer(baseName)]);
      constructorCall = refer(dataSourceName).call([boxCall]);
    } else {
      constructorCall = refer(dataSourceName).call([]);
    }
    final registrationCall =
        (config.cacheStorage == 'hive' || config.generateLocal)
        ? refer('getIt')
              .property('registerSingletonAsync')
              .call(
                [
                  Method(
                    (m) => m
                      ..modifier = MethodModifier.async
                      ..body = Block((b) {
                        final hasListMethod =
                            config.methods.contains('getList') ||
                            config.methods.contains('watchList');
                        final boxName = hasListMethod
                            ? '${baseSnake}s'
                            : baseSnake;
                        final boxVar = 'box';
                        b.statements.add(
                          declareFinal(boxVar)
                              .assign(
                                refer('Hive')
                                    .property('openBox')
                                    .call(
                                      [literalString(boxName)],
                                      {},
                                      [refer(baseName)],
                                    )
                                    .awaited,
                              )
                              .statement,
                        );
                        b.statements.add(
                          refer(
                            dataSourceName,
                          ).call([refer(boxVar)]).returned.statement,
                        );
                      }),
                  ).closure,
                ],
                {},
                [refer(dataSourceName)],
              )
        : refer('getIt')
              .property('registerLazySingleton')
              .call(
                [
                  Method(
                    (m) => m
                      ..lambda = true
                      ..body = constructorCall.code,
                  ).closure,
                ],
                {},
                [refer(dataSourceName)],
              );

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$dataSourceName',
      registeredTypes: [dataSourceName],
      imports: imports
        ..add(
          // Spec 893: real adapters never register under the simulation
          // flavor — mocks are served exclusively in simulation mode.
          _simulationImport,
        ),
      body: Block(
        (b) => b
          ..statements.addAll([
            Code('if (kSimulationMode) return;'),
            registrationCall.statement,
          ]),
      ),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_datasource',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  /// Registers the SQLite-backed data source (#464): opens (or creates)
  /// the `<entity>.db` file and wires it behind the generated interface.
  Future<GeneratedFile> _generateSqliteDataSourceDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final baseName = config.repo != null
        ? config.repo!.replaceAll('Repository', '')
        : config.name;
    final baseSnake = StringUtils.camelToSnake(baseName);
    final dataSourceName = '${baseName}SqliteDataSource';
    final fileName = '${baseSnake}_sqlite_datasource_di.dart';
    final diPath = path.join(outputDir, 'di', 'datasources', fileName);

    final registrationCall = refer('getIt')
        .property('registerLazySingleton')
        .call(
          [
            Method(
              (m) => m
                ..body = Block(
                  (b) => b
                    ..statements.add(
                      declareFinal('db')
                          .assign(
                            refer('sqlite3').property('open').call([
                              literalString('$baseSnake.db'),
                            ]),
                          )
                          .statement,
                    )
                    ..statements.add(
                      refer(
                        dataSourceName,
                      ).call([refer('db')]).returned.statement,
                    ),
                ),
            ).closure,
          ],
          {},
          [refer(dataSourceName)],
        );

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$dataSourceName',
      registeredTypes: [dataSourceName],
      imports: [
        _coreImport,
        'package:sqlite3/sqlite3.dart',
        // Spec 893: real adapters never register under the simulation
        // flavor — mocks are served exclusively in simulation mode.
        _simulationImport,
        '../../data/datasources/$baseSnake/${baseSnake}_sqlite_datasource.dart',
      ],
      body: Block(
        (b) => b
          ..statements.addAll([
            Code('if (kSimulationMode) return;'),
            registrationCall.statement,
          ]),
      ),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_datasource',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<GeneratedFile> _generateMockDataSourceDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final baseName = config.repo != null
        ? config.repo!.replaceAll('Repository', '')
        : config.name;
    final baseSnake = StringUtils.camelToSnake(baseName);
    final dataSourceName = '${baseName}MockDataSource';
    final fileName = '${baseSnake}_mock_datasource_di.dart';
    final diPath = path.join(outputDir, 'di', 'datasources', fileName);
    final registrationCall = refer('getIt')
        .property('registerLazySingleton')
        .call(
          [
            Method(
              (m) => m
                ..lambda = true
                ..body = refer(dataSourceName).call([]).code,
            ).closure,
          ],
          {},
          [refer(dataSourceName)],
        );

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$dataSourceName',
      registeredTypes: [dataSourceName],
      imports: [
        _coreImport,
        '../../data/datasources/$baseSnake/${baseSnake}_mock_datasource.dart',
      ],
      body: Block((b) => b..statements.add(registrationCall.statement)),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_datasource',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<GeneratedFile> _generateRepositoryDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final baseName = config.repo != null
        ? config.repo!.replaceAll('Repository', '')
        : config.name;
    final baseSnake = StringUtils.camelToSnake(baseName);
    final repoName = '${baseName}Repository';
    final dataRepoName = 'Data${baseName}Repository';
    final fileName = '${baseSnake}_repository_di.dart';
    final diPath = path.join(outputDir, 'di', 'repositories', fileName);

    final imports = <String>[
      _coreImport,
      '../../domain/repositories/${baseSnake}_repository.dart',
      '../../data/repositories/data_${baseSnake}_repository.dart',
    ];

    Expression constructorCall;
    if (config.enableCache) {
      final remoteDataSourceName = config.useMockInDi
          ? '${baseName}MockDataSource'
          : '${baseName}RemoteDataSource';
      final localDataSourceName = '${baseName}LocalDataSource';

      final policyType = config.cachePolicy;
      final ttlMinutes = config.ttlMinutes ?? 1440;
      final policyFunctionName = policyType == 'daily'
          ? 'createDailyCachePolicy'
          : policyType == 'restart'
          ? 'createAppRestartCachePolicy'
          : 'createTtl${ttlMinutes}MinutesCachePolicy';

      final remoteImport = config.useMockInDi
          ? '../../data/datasources/$baseSnake/${baseSnake}_mock_datasource.dart'
          : '../../data/datasources/$baseSnake/${baseSnake}_remote_datasource.dart';

      imports.add(remoteImport);
      imports.add(
        '../../data/datasources/$baseSnake/${baseSnake}_local_datasource.dart',
      );
      imports.add(
        '../../cache/${policyType == 'ttl'
            ? 'ttl_${ttlMinutes}_minutes_cache_policy.dart'
            : policyType == 'daily'
            ? 'daily_cache_policy.dart'
            : 'app_restart_cache_policy.dart'}',
      );
      constructorCall = refer(dataRepoName).call([
        refer('getIt').call([], {}, [refer(remoteDataSourceName)]),
        refer('getIt').call([], {}, [refer(localDataSourceName)]),
        refer(policyFunctionName).call([]),
      ]);
    } else if (config.enableSync) {
      final localDataSourceName = '${baseName}LocalDataSource';
      final remoteDataSourceName = '${baseName}RemoteDataSource';

      imports.add(
        '../../data/datasources/$baseSnake/${baseSnake}_local_datasource.dart',
      );
      imports.add(
        '../../data/datasources/$baseSnake/${baseSnake}_remote_datasource.dart',
      );
      imports.add(
        '../../data/datasources/$baseSnake/${baseSnake}_sync_metadata_store.dart',
      );
      imports.add(
        '../../data/datasources/$baseSnake/${baseSnake}_sync_strategy.dart',
      );
      constructorCall = refer(dataRepoName).call([
        refer('getIt').call([], {}, [refer(localDataSourceName)]),
        refer('getIt').call([], {}, [refer(remoteDataSourceName)]),
        refer('getIt').call([], {}, [refer('SyncMetadataStore')]),
        refer('getIt').call([], {}, [refer('SyncStrategy<$baseName>')]),
      ]);
    } else {
      String dataSourceName;
      String dataSourceImport;
      if (config.useMockInDi) {
        dataSourceName = '${baseName}MockDataSource';
        dataSourceImport =
            '../../data/datasources/$baseSnake/${baseSnake}_mock_datasource.dart';
      } else if (config.enableSqlite) {
        dataSourceName = '${baseName}SqliteDataSource';
        dataSourceImport =
            '../../data/datasources/$baseSnake/${baseSnake}_sqlite_datasource.dart';
      } else if (config.generateLocal) {
        dataSourceName = '${baseName}LocalDataSource';
        dataSourceImport =
            '../../data/datasources/$baseSnake/${baseSnake}_local_datasource.dart';
      } else {
        // Issue #1194 mocked tier: the flavor decides WHICH impl serves
        // the abstract (remote in real mode, certified mock in
        // simulation) — the repository must not pin the concrete.
        dataSourceName = '${baseName}DataSource';
        dataSourceImport =
            '../../data/datasources/$baseSnake/${baseSnake}_datasource.dart';
      }
      imports.add(dataSourceImport);
      constructorCall = refer(dataRepoName).call([
        refer('getIt').call([], {}, [refer(dataSourceName)]),
      ]);
    }
    final registrationCall = refer('getIt')
        .property('registerLazySingleton')
        .call(
          [
            Method(
              (m) => m
                ..lambda = true
                ..body = constructorCall.code,
            ).closure,
          ],
          {},
          [refer(repoName)],
        );

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$repoName',
      registeredTypes: [repoName],
      imports: imports,
      body: Block((b) => b..statements.add(registrationCall.statement)),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_repository',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<GeneratedFile?> _generateServiceDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final serviceName = config.effectiveService;
    final serviceSnake = config.serviceSnake;
    final providerName = config.effectiveProvider;
    final providerImplName = config.effectiveProviderName ?? providerName;
    if (serviceName == null || serviceSnake == null || providerName == null) {
      return null;
    }
    final fileName = '${serviceSnake}_di.dart';
    final diPath = path.join(outputDir, 'di', 'services', fileName);

    if (config.revert) {
      return FileUtils.deleteFile(
        diPath,
        'di_service',
        dryRun: options.dryRun,
        verbose: options.verbose,
        fileSystem: fs,
      );
    }

    if (await fs.exists(diPath) && !options.force) {
      return null;
    }

    final serviceImport =
        await fs.exists(
          path.join(
            outputDir,
            'domain',
            'services',
            config.effectiveDomain,
            '$serviceSnake.dart',
          ),
        )
        ? '../../domain/services/${config.effectiveDomain}/$serviceSnake.dart'
        : '../../domain/services/$serviceSnake.dart';

    final imports = [_coreImport, serviceImport];

    if (config.useMockInDi) {
      final mockProviderImport = config.isEntityBased || config.hasService
          ? '../../data/providers/${config.effectiveDomain}/${config.providerSnake}_mock_provider.dart'
          : '../../data/providers/${config.providerSnake}_mock_provider.dart';
      imports.add(mockProviderImport);
    } else {
      final providerImport = config.isEntityBased || config.hasService
          ? '../../data/providers/${config.effectiveDomain}/${config.providerSnake}_provider.dart'
          : '../../data/providers/${config.providerSnake}_provider.dart';
      imports.add(providerImport);
    }

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$serviceName',
      registeredTypes: [serviceName],
      imports: imports,
      body: Block(
        (b) => b
          ..statements.add(
            refer('getIt')
                .property('registerLazySingleton')
                .call(
                  [
                    Method(
                      (m) => m
                        ..lambda = true
                        ..body =
                            (config.useMockInDi
                                    ? refer(
                                        providerName.replaceAll(
                                          'Provider',
                                          'MockProvider',
                                        ),
                                      ).call([])
                                    : refer('getIt').call([], {}, [
                                        refer(providerImplName!),
                                      ]))
                                .code,
                    ).closure,
                  ],
                  {},
                  [refer(serviceName)],
                )
                .statement,
          ),
      ),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_service',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<GeneratedFile?> _generateMockProviderDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final providerName = config.effectiveProvider;
    final providerSnake = config.providerSnake;
    if (providerName == null || providerSnake == null) {
      return null;
    }
    final mockProviderName = providerName.replaceAll(
      'Provider',
      'MockProvider',
    );
    final mockProviderSnake = StringUtils.camelToSnake(mockProviderName);
    final fileName = '${mockProviderSnake}_di.dart';
    final diPath = path.join(outputDir, 'di', 'providers', fileName);

    if (config.revert) {
      return FileUtils.deleteFile(
        diPath,
        'di_mock_provider',
        dryRun: options.dryRun,
        verbose: options.verbose,
        fileSystem: fs,
      );
    }

    final mockProviderImport = config.isEntityBased || config.hasService
        ? '../../data/providers/${config.effectiveDomain}/$mockProviderSnake.dart'
        : '../../data/providers/$mockProviderSnake.dart';

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$mockProviderName',
      registeredTypes: [mockProviderName],
      imports: [_coreImport, mockProviderImport],
      body: Block(
        (b) => b
          ..statements.add(
            refer('getIt').property('registerLazySingleton').call([
              Method(
                (m) => m
                  ..lambda = true
                  ..body = refer(mockProviderName).call([]).code,
              ).closure,
            ]).statement,
          ),
      ),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_mock_provider',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<GeneratedFile?> _generateProviderDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final providerName = config.effectiveProvider;
    final providerImplName = config.effectiveProviderName ?? providerName;
    final providerSnake = config.providerSnake;
    if (providerName == null || providerSnake == null) {
      return null;
    }
    final fileName = '${providerSnake}_provider_di.dart';
    final diPath = path.join(outputDir, 'di', 'providers', fileName);

    if (config.revert) {
      return FileUtils.deleteFile(
        diPath,
        'di_provider',
        dryRun: options.dryRun,
        verbose: options.verbose,
        fileSystem: fs,
      );
    }

    final providerImport = config.isEntityBased || config.hasService
        ? '../../data/providers/${config.effectiveDomain}/${providerSnake}_provider.dart'
        : '../../data/providers/${providerSnake}_provider.dart';

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$providerName',
      registeredTypes: [providerName],
      imports: [_coreImport, providerImport],
      body: Block(
        (b) => b
          ..statements.add(
            refer('getIt').property('registerLazySingleton').call([
              Method(
                (m) => m
                  ..lambda = true
                  ..body = refer(providerImplName!).call([]).code,
              ).closure,
            ]).statement,
          ),
      ),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_provider',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<List<GeneratedFile>> _generateUseCaseDIFiles(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final files = <GeneratedFile>[];

    if (config.isOrchestrator) {
      files.add(await _generateOrchestratorUseCaseDI(config, fs));
    } else if (config.isEntityBased) {
      files.addAll(await _generateEntityUseCaseDIFiles(config, fs));
    } else if (config.isCustomUseCase) {
      files.add(await _generateCustomUseCaseDI(config, fs));
    }

    return files;
  }

  Future<GeneratedFile> _generateOrchestratorUseCaseDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    // Issue #1723 review: register the normalized class name — must match
    // what generateOrchestrator declares for the imported file.
    final className = StringUtils.normalizeUseCaseClassName(config.name);
    final classSnake = StringUtils.camelToSnake(
      className.substring(0, className.length - 'UseCase'.length),
    );
    final domainSnake = config.effectiveDomain;
    final fileName = '${classSnake}_usecase_di.dart';
    final diPath = path.join(outputDir, 'di', 'usecases', fileName);

    final imports = {
      _coreImport,
      '../../domain/usecases/$domainSnake/${classSnake}_usecase.dart',
    };

    final usecaseParams = <Expression>[];
    for (final usecaseName in config.usecases) {
      // Issue #1720: normalize the token to the real PascalCase class name
      // (no raw-token casing, no suffix doubling) to match the import
      // derived below.
      final usecaseClassName = StringUtils.normalizeUseCaseClassName(
        usecaseName,
      );

      if (usecaseClassName == className) {
        continue;
      }

      final usecaseSnake = StringUtils.camelToSnake(
        usecaseClassName.replaceAll('UseCase', ''),
      );

      final usecaseDomain = await _findUseCaseDomain(
        usecaseSnake,
        domainSnake,
        fs,
      );
      imports.add(
        '../../domain/usecases/$usecaseDomain/${usecaseSnake}_usecase.dart',
      );
      usecaseParams.add(refer('getIt').call([], {}, [refer(usecaseClassName)]));
    }

    final constructorCall = refer(className).call(usecaseParams);
    final registrationCall = refer('getIt')
        .property('registerLazySingleton')
        .call(
          [
            Method(
              (m) => m
                ..lambda = true
                ..body = constructorCall.code,
            ).closure,
          ],
          {},
          [refer(className)],
        );

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$className',
      registeredTypes: [className],
      imports: imports.toList(),
      body: Block((b) => b..statements.add(registrationCall.statement)),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_usecase',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  Future<String> _findUseCaseDomain(
    String usecaseSnake,
    String defaultDomain,
    FileSystem fs,
  ) async {
    final usecasesDir = path.join(outputDir, 'domain', 'usecases');
    if (await fs.exists(usecasesDir)) {
      final items = await fs.list(usecasesDir);
      for (final item in items) {
        if (await fs.isDirectory(item)) {
          final useCaseFile = path.join(item, '${usecaseSnake}_usecase.dart');
          if (await fs.exists(useCaseFile)) {
            return path.basename(item);
          }
        }
      }
    }
    return defaultDomain;
  }

  /// Emits `di/<entity>_module.dart` for a Zorphy v3 entity.
  ///
  /// The module's only statement is `registry.register<Entity>(Entity.descriptor)`,
  /// and `<Entity>descriptor` exists only on a `@ZorphyEntity` (the zorphy
  /// builder splices the `static const` into the entity's shared part). A
  /// plain/legacy entity has no such member, so emitting the module for one
  /// produces code that cannot compile — the downstream compile gate caught
  /// exactly that. Returns `null` (no file) when the entity source does not
  /// declare `@ZorphyEntity`; re-running `zfa make --di` after `zfa build`
  /// picks the module up.
  Future<GeneratedFile?> _generateEntityModule(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final entityName = config.name;
    final entitySnake = config.nameSnake;
    final entityPath = path.join(
      outputDir,
      'domain',
      'entities',
      entitySnake,
      '$entitySnake.dart',
    );
    final diPath = path.join(outputDir, 'di', '${entitySnake}_module.dart');
    if (!config.revert &&
        (!await fs.exists(entityPath) ||
            !await _declaresZorphyEntity(entityPath, fs))) {
      // The entity is plain now (or gone): a previously generated
      // `di/<entity>_module.dart` still references the removed
      // `<Entity>descriptor` and would not compile. Remove the
      // generator-owned module through FileUtils so its transaction and
      // dry-run behavior are preserved; a fresh plain entity (no module on
      // disk) is a no-op delete.
      final removed = await FileUtils.deleteFile(
        diPath,
        'di_module',
        dryRun: options.dryRun,
        verbose: options.verbose,
        fileSystem: fs,
      );
      if (options.verbose && removed.action == 'deleted') {
        print(
          '  ⏭ Removed di/${entitySnake}_module.dart — $entitySnake.dart no '
          'longer declares @ZorphyEntity, so it has no $entityName.descriptor '
          'to register',
        );
      }
      return null;
    }
    final builder = const DiModuleBuilder();
    final content = builder.buildModuleFile(
      coreImport: _coreImport,
      entityName: entityName,
      entitySnake: entitySnake,
    );
    return FileUtils.writeFile(
      diPath,
      content,
      'di_module',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  /// Whether the entity source at [entityPath] declares the `@ZorphyEntity`
  /// archetype on its target declaration — the precondition for
  /// `<Entity>descriptor` to exist.
  ///
  /// Inspects the parsed declaration's annotations rather than the raw source
  /// text: a `@ZorphyEntity` mentioned only in a comment or string literal
  /// (e.g. `// Previously used @ZorphyEntity.`) must NOT enable generation,
  /// because the plain class has no `descriptor` and the emitted module would
  /// not compile. A source that does not parse falls back to the conservative
  /// raw-text check so a parser edge case never silently drops a real entity.
  Future<bool> _declaresZorphyEntity(String entityPath, FileSystem fs) async {
    final source = await fs.read(entityPath);
    final parseResult = const FileParser().parseSource(
      source,
      path: entityPath,
    );
    final unit = parseResult.unit;
    if (unit == null) {
      return RegExp(r'@ZorphyEntity\b').hasMatch(source);
    }
    for (final declaration in unit.declarations) {
      if (declaration is! ast.ClassDeclaration) continue;
      for (final annotation in declaration.metadata) {
        if (_annotationName(annotation) == 'ZorphyEntity') return true;
      }
    }
    return false;
  }

  /// The simple name an annotation refers to — `ZorphyEntity` for both
  /// `@ZorphyEntity` and `@ZorphyEntity(...)`, and the trailing segment of a
  /// prefixed form (`@zorphy.ZorphyEntity` → `ZorphyEntity`).
  String _annotationName(ast.Annotation annotation) {
    final name = annotation.name.name;
    return name.split('.').last;
  }

  Future<List<GeneratedFile>> _generateEntityUseCaseDIFiles(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    final files = <GeneratedFile>[];
    final entityName = config.name;
    final entitySnake = config.nameSnake;
    final domainSnake = config.effectiveDomain;

    final repoName = '${entityName}Repository';
    final repoSnake = entitySnake;

    final serviceName = config.effectiveService;
    final serviceSnake = config.serviceSnake;
    final useService = config.useService;

    final methods = config.methods;
    if (methods.isEmpty) return files;

    final validMethods = [
      'get',
      'list',
      'getList',
      'create',
      'update',
      'delete',
      'toggle',
      'watch',
      'watchList',
    ];

    for (final method in methods) {
      if (!validMethods.contains(method)) continue;

      final usecaseInfo = _getUseCaseInfo(method, entityName);
      final className = usecaseInfo.className;
      final classSnake = StringUtils.camelToSnake(
        className.replaceAll('UseCase', ''),
      );
      final fileName = '${classSnake}_usecase_di.dart';
      final diPath = path.join(outputDir, 'di', 'usecases', fileName);

      final imports = <String>[
        _coreImport,
        '../../domain/usecases/$domainSnake/${classSnake}_usecase.dart',
      ];

      if (useService && serviceName != null && serviceSnake != null) {
        final serviceImport =
            await fs.exists(
              path.join(
                outputDir,
                'domain',
                'services',
                domainSnake,
                '$serviceSnake.dart',
              ),
            )
            ? '../../domain/services/$domainSnake/$serviceSnake.dart'
            : '../../domain/services/$serviceSnake.dart';
        imports.add(serviceImport);
      } else {
        imports.add('../../domain/repositories/${repoSnake}_repository.dart');
      }

      final constructorCall = refer(className).call([
        refer('getIt').call([], {}, [
          refer(useService && serviceName != null ? serviceName : repoName),
        ]),
      ]);

      final registrationCall = refer('getIt')
          .property('registerLazySingleton')
          .call(
            [
              Method(
                (m) => m
                  ..lambda = true
                  ..body = constructorCall.code,
              ).closure,
            ],
            {},
            [refer(className)],
          );

      final content = registrationBuilder.buildRegistrationFile(
        functionName: 'register$className',
        registeredTypes: [className],
        imports: imports,
        body: Block((b) => b..statements.add(registrationCall.statement)),
      );

      files.add(
        await FileUtils.writeFile(
          diPath,
          content,
          'di_usecase',
          force: true,
          dryRun: options.dryRun,
          verbose: options.verbose,
          revert: config.revert,
          fileSystem: fs,
        ),
      );
    }

    return files;
  }

  Future<GeneratedFile> _generateCustomUseCaseDI(
    GeneratorConfig config,
    FileSystem fs,
  ) async {
    // Issue #1723 review: register the normalized class name — must match
    // what the custom usecase generator declares for the imported file.
    final className = StringUtils.normalizeUseCaseClassName(config.name);
    final classSnake = StringUtils.camelToSnake(
      className.substring(0, className.length - 'UseCase'.length),
    );
    final domainSnake = config.effectiveDomain;
    final fileName = '${classSnake}_usecase_di.dart';
    final diPath = path.join(outputDir, 'di', 'usecases', fileName);

    final imports = {
      _coreImport,
      '../../domain/usecases/$domainSnake/${classSnake}_usecase.dart',
    };

    final constructorParams = <Expression>[];

    final effectiveRepos = config.effectiveRepos;
    if (effectiveRepos.isNotEmpty) {
      for (final repo in effectiveRepos) {
        final repoSnake = StringUtils.camelToSnake(
          repo.replaceAll('Repository', ''),
        );
        imports.add('../../domain/repositories/${repoSnake}_repository.dart');
        constructorParams.add(refer('getIt').call([], {}, [refer(repo)]));
      }
    }

    final serviceName = config.effectiveService;
    if (serviceName != null) {
      final serviceSnake = config.serviceSnake;
      if (serviceSnake != null) {
        final serviceImport =
            await fs.exists(
              path.join(
                outputDir,
                'domain',
                'services',
                domainSnake,
                '$serviceSnake.dart',
              ),
            )
            ? '../../domain/services/$domainSnake/$serviceSnake.dart'
            : '../../domain/services/$serviceSnake.dart';

        imports.add(serviceImport);
        constructorParams.add(
          refer('getIt').call([], {}, [refer(serviceName)]),
        );
      }
    }

    final useCaseFilePath = path.join(
      outputDir,
      'domain',
      'usecases',
      domainSnake,
      '${classSnake}_usecase.dart',
    );

    // Issue #2128: when the use-case file already exists on disk it is the
    // authority on the constructor shape — `zfa make --usecase` SKIPS an
    // existing use case, so a legacy (e.g. named-constructor) declaration is
    // retained while this DI file is regenerated. Emitting the positional
    // service-delegation call against a named constructor does not compile.
    // Parse the retained file's constructor and match its call shape. This also
    // subsumes issue #2118 (`di register --target=<X>UseCase` with no repo/
    // service in the config): the retained constructor's required dependencies
    // are inferred from the use-case source and resolved via getIt, rather than
    // emitting a no-argument call that fails the analyzer gate.
    final actualConstructor = await _parseUseCaseConstructor(
      className,
      useCaseFilePath,
      fs,
    );

    final Expression constructorCall;
    if (actualConstructor != null) {
      final resolved = _resolveConstructorArgs(actualConstructor, imports, fs);
      constructorCall = refer(
        className,
      ).call(resolved.positional, resolved.named);
    } else {
      constructorCall = refer(className).call(constructorParams);
    }
    final registrationCall = refer('getIt')
        .property('registerLazySingleton')
        .call(
          [
            Method(
              (m) => m
                ..lambda = true
                ..body = constructorCall.code,
            ).closure,
          ],
          {},
          [refer(className)],
        );

    final content = registrationBuilder.buildRegistrationFile(
      functionName: 'register$className',
      registeredTypes: [className],
      imports: imports.toList(),
      body: Block((b) => b..statements.add(registrationCall.statement)),
    );

    return FileUtils.writeFile(
      diPath,
      content,
      'di_usecase',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
  }

  /// Parses the constructor declaration of [className] in the use-case file
  /// at [usecaseFilePath]. Returns `null` when the file is absent (a freshly
  /// generated use case — the positional service call is correct), when the
  /// class has no explicit constructor (an implicit no-arg constructor), or
  /// when the source cannot be parsed.
  ///
  /// Issue #2128: a retained legacy use case keeps whatever constructor it
  /// was written with; the DI registration must call THAT constructor, not
  /// the positional shape the current generator would emit.
  Future<_CtorSpec?> _parseUseCaseConstructor(
    String className,
    String usecaseFilePath,
    FileSystem fs,
  ) async {
    if (!await fs.exists(usecaseFilePath)) return null;

    final helper = const AstHelper();
    final parseResult = await helper.parseFile(usecaseFilePath, fileSystem: fs);
    final unit = parseResult.unit;
    if (unit == null) return null;

    final classNode = helper.findClass(unit, className);
    if (classNode == null) return null;

    final constructors = classNode.body.members
        .whereType<ast.ConstructorDeclaration>()
        .where((c) => c.name == null)
        .toList();
    if (constructors.isEmpty) return null;
    final ctor = constructors.first;

    // Field declarations keyed by name: a field-formal parameter
    // (`Type this._field`) carries no type of its own — the type lives on
    // the field it binds to (issue #2128: the legacy LoginUseCase constructor
    // is `LoginUseCase(this._authService)`).
    final fieldTypes = <String, String>{};
    for (final member
        in classNode.body.members.whereType<ast.FieldDeclaration>()) {
      final fieldType = member.fields.type?.toSource();
      if (fieldType == null) continue;
      for (final variable in member.fields.variables) {
        fieldTypes[variable.name.lexeme] = fieldType;
      }
    }

    final positional = <_CtorParam>[];
    final named = <_CtorParam>[];
    for (final param in ctor.parameters.parameters) {
      final name = param.name?.lexeme;
      if (name == null || name.isEmpty) continue;
      final type = _formalParameterType(param, fieldTypes);
      if (type.isEmpty || type == 'dynamic') continue;
      final entry = _CtorParam(
        name: name,
        type: type,
        required: param.isRequiredNamed || param.isRequiredPositional,
      );
      if (param.isNamed) {
        named.add(entry);
      } else {
        positional.add(entry);
      }
    }

    // A constructor with unresolvable parameters (no type to resolve from
    // the container) is left to the legacy positional emission — a parsed
    // subset would shift the positional argument order.
    if (positional.length + named.length != ctor.parameters.parameters.length) {
      return null;
    }

    return _CtorSpec(positional: positional, named: named);
  }

  /// Builds the constructor call arguments for [_generateCustomUseCaseDI] from
  /// the retained [ctor], resolving each parameter type from the DI container
  /// and registering the import its declaration lives in. A named parameter
  /// is emitted as a named argument, a positional one as a positional argument
  /// — matching the use-case's actual constructor (issue #2128).
  ///
  /// Issues #2133 review: optional named parameters whose `required` flag is
  /// false are skipped so the constructor's own default applies, rather than
  /// force-resolving a nullable type from the container (a runtime throw).
  /// The `getIt<T>()` lookup type strips outer nullability — GetIt 9.x
  /// declares `call<T extends Object>`, so `getIt<AuthService?>()` does not
  /// compile; the constructor parameter's nullable type is preserved but the
  /// lookup uses the non-nullable base type.
  ({List<Expression> positional, Map<String, Expression> named})
  _resolveConstructorArgs(_CtorSpec ctor, Set<String> imports, FileSystem fs) {
    final positional = <Expression>[];
    final named = <String, Expression>{};

    for (final param in ctor.positional) {
      _addParamImport(param.type, imports, fs);
      positional.add(
        refer('getIt').call([], {}, [refer(_lookupType(param.type))]),
      );
    }
    for (final param in ctor.named) {
      // An optional named parameter (!required) carries a default in the
      // retained constructor; emitting `name: getIt<T>()` would override that
      // default with a container lookup that is not registered. Skip it so
      // the default applies.
      if (!param.required) continue;
      _addParamImport(param.type, imports, fs);
      named[param.name] = refer(
        'getIt',
      ).call([], {}, [refer(_lookupType(param.type))]);
    }

    return (positional: positional, named: named);
  }

  /// The `getIt<...>()` type argument for a parameter type. GetIt 9.x
  /// declares `call<T extends Object>`, so an outer nullable type
  /// (`AuthService?`) is not a valid type argument and does not compile;
  /// the lookup strips outer nullability while the constructor parameter's
  /// own nullable type is left unchanged in the use-case file (issue #2133).
  String _lookupType(String typeName) => typeName.replaceAll('?', '').trim();

  /// Adds the import for a use-case constructor parameter [typeName] to
  /// [imports] when it resolves to an on-disk repository, service, or use-case
  /// interface. A framework/core type (e.g. `CancelToken`) or an unresolvable
  /// type is left to the use-case file's own imports.
  ///
  /// Issue #2133 review: each dependency kind has its own file-naming
  /// convention, and the import path must match the on-disk file exactly:
  ///
  /// - **Repository**: `<entity_snake>_repository.dart`, where the entity stem
  ///   is the type name minus the `Repository` suffix (`ProductRepository`
  ///   → `product` → `product_repository.dart`). Snake-casing the full name
  ///   and re-appending `_repository` produced `product_repository_repository.dart`.
  /// - **Service / Provider**: `<full_snake>.dart` — the snake of the FULL
  ///   type name, with NO extra suffix appended (`AuthService` →
  ///   `auth_service.dart`, `OnboardingProvider` → `onboarding_provider.dart`).
  ///   `GeneratorConfig.serviceSnake` is the snake of `effectiveService`,
  ///   which keeps the `Service`/`Provider` suffix, so the file stem already
  ///   contains the suffix. Appending `_service` produced `auth_service_service.dart`.
  /// - **Use case**: `<stem_snake>_usecase.dart`, where the stem is the type
  ///   name minus the `UseCase` suffix (`GetUrlListingUseCase` →
  ///   `get_url_listing` → `get_url_listing_usecase.dart`). The full-name
  ///   snake `get_url_listing_use_case` does not match because `UseCase`
  ///   snake-cases to `use_case`, not `usecase`.
  ///
  /// The existence checks use [fs] — the active filesystem view (which may be
  /// a context view carrying pending operations) rather than the plugin's own
  /// [fileSystem] field, so a repository file created earlier in the same
  /// transaction is seen.
  void _addParamImport(String typeName, Set<String> imports, FileSystem fs) {
    final baseName = typeName.replaceAll('?', '').trim();
    if (baseName.isEmpty || baseName.endsWith('Params')) return;

    // Repository: strip the Repository suffix, snake the entity stem, and
    // re-append _repository.dart (the convention _generateCustomUseCaseDI
    // uses via repoSnake = entitySnake).
    final repoStem = _stripSuffix(baseName, 'Repository');
    if (repoStem != null) {
      final repoSnake = StringUtils.camelToSnake(repoStem);
      final repoFile = path.join(
        outputDir,
        'domain',
        'repositories',
        '${repoSnake}_repository.dart',
      );
      if (fs.existsSync(repoFile)) {
        imports.add('../../domain/repositories/${repoSnake}_repository.dart');
        return;
      }
    }

    // Service / Provider: the file stem is the snake of the FULL type name
    // (no suffix appended — serviceSnake already carries the Service/Provider
    // suffix). Check domain/services/<snake>.dart first, then the nested
    // domain/services/<domain>/<snake>.dart form.
    final serviceSnake = StringUtils.camelToSnake(baseName);
    final serviceFile = path.join(
      outputDir,
      'domain',
      'services',
      '$serviceSnake.dart',
    );
    if (fs.existsSync(serviceFile)) {
      imports.add('../../domain/services/$serviceSnake.dart');
      return;
    }

    // Nested service path: domain/services/<domain>/<snake>.dart
    final servicesDir = path.join(outputDir, 'domain', 'services');
    if (fs.existsSync(servicesDir)) {
      for (final entry in fs.listSync(servicesDir)) {
        if (fs.isDirectorySync(entry)) {
          final nested = path.join(entry, '$serviceSnake.dart');
          if (fs.existsSync(nested)) {
            imports.add(
              '../../domain/services/${path.basename(entry)}/$serviceSnake.dart',
            );
            return;
          }
        }
      }
    }

    // Use case: strip the UseCase suffix, snake the stem, and re-append
    // _usecase.dart (the convention _generateCustomUseCaseDI uses via
    // classSnake = camelToSnake(className.replaceAll('UseCase', ''))).
    final usecaseStem = _stripSuffix(baseName, 'UseCase');
    if (usecaseStem != null) {
      final usecaseSnake = StringUtils.camelToSnake(usecaseStem);
      final usecasesDir = path.join(outputDir, 'domain', 'usecases');
      if (fs.existsSync(usecasesDir)) {
        for (final entry in fs.listSync(usecasesDir)) {
          if (fs.isDirectorySync(entry)) {
            final nested = path.join(entry, '${usecaseSnake}_usecase.dart');
            if (fs.existsSync(nested)) {
              imports.add(
                '../../domain/usecases/${path.basename(entry)}/${usecaseSnake}_usecase.dart',
              );
              return;
            }
          }
        }
      }
    }
  }

  /// Returns [name] with [suffix] removed when it ends with [suffix] (and the
  /// stem would be non-empty), or `null` when it does not — so the caller can
  /// tell "no suffix to strip" from "stripped to an empty string".
  static String? _stripSuffix(String name, String suffix) {
    if (name.endsWith(suffix) && name.length > suffix.length) {
      return name.substring(0, name.length - suffix.length);
    }
    return null;
  }

  ({String className, String methodPrefix}) _getUseCaseInfo(
    String method,
    String entityName,
  ) {
    return switch (method) {
      'get' => (className: 'Get${entityName}UseCase', methodPrefix: 'get'),
      'list' => (
        className: 'Get${entityName}ListUseCase',
        methodPrefix: 'getList',
      ),
      'getList' => (
        className: 'Get${entityName}ListUseCase',
        methodPrefix: 'getList',
      ),
      'create' => (
        className: 'Create${entityName}UseCase',
        methodPrefix: 'create',
      ),
      'update' => (
        className: 'Update${entityName}UseCase',
        methodPrefix: 'update',
      ),
      'delete' => (
        className: 'Delete${entityName}UseCase',
        methodPrefix: 'delete',
      ),
      'toggle' => (
        className: 'Toggle${entityName}UseCase',
        methodPrefix: 'toggle',
      ),
      'watch' => (
        className: 'Watch${entityName}UseCase',
        methodPrefix: 'watch',
      ),
      'watchList' => (
        className: 'Watch${entityName}ListUseCase',
        methodPrefix: 'watchList',
      ),
      _ => throw ArgumentError('Unknown method: $method'),
    };
  }

  Future<List<GeneratedFile>> _regenerateIndexFiles(
    List<GeneratedFile> files, {
    bool revert = false,
    required FileSystem fileSystem,
    bool packageMode = false,
  }) async {
    final indexFiles = <GeneratedFile>[];

    void addIfNotNull(GeneratedFile? f) {
      if (f != null) indexFiles.add(f);
    }

    addIfNotNull(
      await _regenerateIndexFile(
        'usecases',
        'UseCases',
        files,
        revert: revert,
        fileSystem: fileSystem,
      ),
    );
    addIfNotNull(
      await _regenerateIndexFile(
        'datasources',
        'DataSources',
        files,
        revert: revert,
        fileSystem: fileSystem,
      ),
    );
    addIfNotNull(
      await _regenerateIndexFile(
        'repositories',
        'Repositories',
        files,
        revert: revert,
        fileSystem: fileSystem,
      ),
    );
    addIfNotNull(
      await _regenerateIndexFile(
        'services',
        'Services',
        files,
        revert: revert,
        fileSystem: fileSystem,
      ),
    );
    addIfNotNull(
      await _regenerateIndexFile(
        'providers',
        'Providers',
        files,
        revert: revert,
        fileSystem: fileSystem,
      ),
    );

    final allFiles = [...files, ...indexFiles];
    if (!packageMode) {
      // Spec 025: in package mode the app-level main index
      // (`setupDependencies`) is replaced by the package registrar —
      // only app projects get the app entry point.
      addIfNotNull(
        await _regenerateMainIndex(
          allFiles,
          revert: revert,
          fileSystem: fileSystem,
        ),
      );
    }

    return indexFiles;
  }

  Future<GeneratedFile?> _regenerateIndexFile(
    String folder,
    String label,
    List<GeneratedFile> files, {
    bool revert = false,
    required FileSystem fileSystem,
  }) async {
    final dirPath = path.join(outputDir, 'di', folder);
    final indexPath = path.join(dirPath, 'index.dart');

    var registrations = await registrationDetector.detectRegistrations(
      dirPath,
      pendingFiles: files,
      fileSystem: fileSystem,
    );

    final deletedPaths = files
        .where((f) => f.action == 'deleted')
        .map((f) => f.path)
        .toSet();

    if (registrations.isEmpty) {
      if (deletedPaths.isNotEmpty) {
        return FileUtils.deleteFile(
          indexPath,
          'di_index',
          dryRun: options.dryRun,
          verbose: options.verbose,
          fileSystem: fileSystem,
        );
      }
      return null;
    }

    final importPaths = [_coreImport, ...registrations.map((r) => r.fileName)];
    final registrationCalls = registrations
        .map((r) => '${r.functionName}(getIt);')
        .toList();
    final functionName = 'registerAll$label';

    String content;
    if (await fileSystem.exists(indexPath) && !options.force && !revert) {
      content = _updateIndexFile(
        existingContent: await fileSystem.read(indexPath),
        importPaths: importPaths,
        exportPaths: const [],
        functionName: functionName,
        registrationCalls: registrationCalls,
        revert: false,
        coreImport: _coreImport,
      );
    } else {
      final directives = importPaths.map(Directive.import).toList();
      final registrationStatements = registrations
          .map((r) => refer(r.functionName).call([refer('getIt')]).statement)
          .toList();
      content = registrationBuilder.buildIndexFile(
        functionName: functionName,
        registrations: registrationStatements,
        directives: directives,
      );
    }

    return FileUtils.writeFile(
      indexPath,
      content,
      'di_index',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      fileSystem: fileSystem,
    );
  }

  Future<GeneratedFile?> _regenerateMainIndex(
    List<GeneratedFile> files, {
    bool revert = false,
    required FileSystem fileSystem,
  }) async {
    final mainIndexPath = path.join(outputDir, 'di', 'index.dart');

    final usecasesDir = path.join(outputDir, 'di', 'usecases');
    final datasourcesDir = path.join(outputDir, 'di', 'datasources');
    final repositoriesDir = path.join(outputDir, 'di', 'repositories');
    final servicesDir = path.join(outputDir, 'di', 'services');
    final providersDir = path.join(outputDir, 'di', 'providers');
    final simulationDir = path.join(outputDir, 'di', simulationDiFolder);

    final deletedPaths = files
        .where((f) => f.action == 'deleted')
        .map((f) => f.path)
        .toSet();

    Future<bool> hasIndex(String dir) async {
      final indexPath = path.join(dir, 'index.dart');
      if (deletedPaths.contains(indexPath)) return false;

      final isJustGenerated = files.any(
        (f) =>
            f.path == indexPath &&
            (f.action == 'created' || f.action == 'updated'),
      );
      if (isJustGenerated) return true;

      return fileSystem.exists(indexPath);
    }

    final exportPaths = <String>[];
    final importPaths = <String>[_coreImport];
    final registrationCalls = <String>[];

    if (await hasIndex(usecasesDir)) {
      exportPaths.add('usecases/index.dart');
      importPaths.add('usecases/index.dart');
      registrationCalls.add('registerAllUseCases(getIt);');
    }

    if (await hasIndex(datasourcesDir)) {
      exportPaths.add('datasources/index.dart');
      importPaths.add('datasources/index.dart');
      registrationCalls.add('registerAllDataSources(getIt);');
    }

    if (await hasIndex(repositoriesDir)) {
      exportPaths.add('repositories/index.dart');
      importPaths.add('repositories/index.dart');
      registrationCalls.add('registerAllRepositories(getIt);');
    }

    if (await hasIndex(servicesDir)) {
      exportPaths.add('services/index.dart');
      importPaths.add('services/index.dart');
      registrationCalls.add('registerAllServices(getIt);');
    }

    if (await hasIndex(providersDir)) {
      exportPaths.add('providers/index.dart');
      importPaths.add('providers/index.dart');
      registrationCalls.add('registerAllProviders(getIt);');
    }

    // Issue #2119: simulation bindings OVERRIDE the real registrations
    // (each binding rebinds an interface to its generated mock), so the
    // simulation call MUST come AFTER every real binding category.
    // Emitting it in the middle (as it used to be, before repositories)
    // reversed the established override order: `registerSimulationBindings`
    // ran before `registerAllRepositories`, so the real registrations then
    // overwrote the mocks — a runtime GetIt "Dependent X is not
    // registered" failure that static analysis cannot catch. Keep this
    // call LAST in the composition root (spec 893: the flavor switch is a
    // single --dart-define evaluated inside each binding, never
    // hand-wired).
    if (await hasIndex(simulationDir)) {
      exportPaths.add('$simulationDiFolder/index.dart');
      importPaths.add('$simulationDiFolder/index.dart');
      registrationCalls.add('registerSimulationBindings(getIt);');
    }

    // Issue #2254 (follow-up to #2165/#2247): connect the emitted per-entity
    // `di/<entity>_module.dart` into the composition root. #2247 emits
    // `register<Entity>Module(ZfaTypeRegistry registry)` but nothing called
    // it and no template constructed a `ZfaTypeRegistry`, so
    // `ZfaStore(registry: ...).backend<T>()` threw `No ZorphyEntityDescriptor
    // registered for T` unless the app hand-wired the registry. Here the
    // composition root constructs ONE registry, registers it into GetIt so
    // the app's `ZfaStore` can reach it, and invokes every emitted module
    // against it — the seam is now connected, not just emitted.
    final moduleEntities = <String>[];
    for (final file in files) {
      if (file.type != 'di_module' || file.action == 'deleted') continue;
      final fileName = path.basename(file.path);
      if (!fileName.endsWith('_module.dart')) continue;
      final entitySnake = fileName.substring(
        0,
        fileName.length - '_module.dart'.length,
      );
      if (entitySnake.isEmpty) continue;
      moduleEntities.add(StringUtils.convertToPascalCase(entitySnake));
      importPaths.add('${entitySnake}_module.dart');
    }

    if (registrationCalls.isEmpty && moduleEntities.isEmpty) {
      if (deletedPaths.isNotEmpty &&
          (await fileSystem.exists(mainIndexPath) ||
              files.any((f) => f.path == mainIndexPath))) {
        return FileUtils.deleteFile(
          mainIndexPath,
          'di_main_index',
          dryRun: options.dryRun,
          verbose: options.verbose,
          fileSystem: fileSystem,
        );
      }
      return null;
    }

    // The registry construction + per-entity module calls, as raw statement
    // sources shared by both the fresh and the incremental emission paths so
    // the two can never disagree (issue #2254). Empty when no module was
    // emitted, leaving the composition root byte-identical to its pre-#2254
    // shape for a feature with no Zorphy entity.
    final moduleStatements = <String>[
      if (moduleEntities.isNotEmpty) ...[
        'final registry = ZfaTypeRegistry();',
        'getIt.registerSingleton<ZfaTypeRegistry>(registry);',
        for (final entity in moduleEntities)
          'register${entity}Module(registry);',
      ],
    ];

    String content;
    if (await fileSystem.exists(mainIndexPath) && !options.force && !revert) {
      content = _updateIndexFile(
        existingContent: await fileSystem.read(mainIndexPath),
        importPaths: importPaths,
        exportPaths: exportPaths,
        functionName: 'setupDependencies',
        registrationCalls: registrationCalls,
        extraStatements: moduleStatements,
        revert: false,
        isMainIndex: true,
        coreImport: _coreImport,
      );
    } else {
      final directives = [
        ...exportPaths.map(Directive.export),
        ...importPaths.map(Directive.import),
      ];
      final registrationStatements = <Code>[
        for (final call in registrationCalls)
          refer(call.split('(').first).call([refer('getIt')]).statement,
        for (final statement in moduleStatements) Code(statement),
      ];
      content = registrationBuilder.buildIndexFile(
        functionName: 'setupDependencies',
        registrations: registrationStatements,
        directives: directives,
      );
    }

    return FileUtils.writeFile(
      mainIndexPath,
      content,
      'di_main_index',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      fileSystem: fileSystem,
    );
  }

  String _updateIndexFile({
    required String existingContent,
    required List<String> importPaths,
    required List<String> exportPaths,
    required String functionName,
    required List<String> registrationCalls,
    List<String> extraStatements = const [],
    bool revert = false,
    bool isMainIndex = false,
    String? coreImport,
  }) {
    var content = existingContent;

    // Migrate previous core-barrel import to the detected _coreImport so
    // a Flutter project that previously generated with the pure-Dart barrel
    // doesn't end up with both imports (causing ambiguous_export).
    if (!revert && coreImport != null) {
      content = content.replaceAllMapped(
        RegExp(
          r"import\s+'package:zuraffa(?:_flutter)?/zuraffa(?:_flutter)?\.dart';",
        ),
        (m) => "import '$coreImport';",
      );
    }

    for (final exportPath in exportPaths) {
      final request = AppendRequest.export(
        source: content,
        exportPath: exportPath,
      );
      final result = revert
          ? appendExecutor.undo(request)
          : appendExecutor.execute(request);
      content = result.source;
    }

    for (final importPath in importPaths) {
      final request = AppendRequest.import(
        source: content,
        importPath: importPath,
      );
      final result = revert
          ? appendExecutor.undo(request)
          : appendExecutor.execute(request);
      content = result.source;
    }

    if (!revert && isMainIndex) {
      // Issue #2119 migration: an index generated before the
      // simulation-last fix keeps `registerSimulationBindings(getIt);`
      // mid-chain (before the repositories/services/providers). The
      // append strategy treats an already-present statement as a
      // duplicate and never repositions it, so the incremental
      // (force:false) path could not repair an existing file — only a
      // --force full rewrite moved it last. Remove a stale simulation
      // call here so the loop below re-appends it in the list's final
      // position, making the order correct regardless of `force`.
      content = _removeStaleSimulationCall(content, functionName);
    }

    for (final registration in registrationCalls) {
      final request = AppendRequest.functionStatement(
        source: content,
        functionName: functionName,
        memberSource: registration,
      );
      final result = revert
          ? appendExecutor.undo(request)
          : appendExecutor.execute(request);
      content = result.source;
    }

    // Issue #2254: the registry construction + per-entity module calls, appended
    // after the category registrations so the incremental (force:false) path
    // connects the module seam exactly as the full regeneration does.
    for (final statement in extraStatements) {
      final request = AppendRequest.functionStatement(
        source: content,
        functionName: functionName,
        memberSource: statement,
      );
      final result = revert
          ? appendExecutor.undo(request)
          : appendExecutor.execute(request);
      content = result.source;
    }

    // #1102: an index written before the reset hook existed keeps its
    // merged shape — inject resetDependencies alongside setup when the
    // function is missing (a no-op for already-1102 indices).
    // Issue #1176: the hook is the COMPOSITION ROOT's — injecting it
    // into group indexes too made di/index.dart's re-exports collide
    // (ambiguous_export: one resetDependencies per group index).
    if (!revert && isMainIndex) {
      content = _ensureResetDependencies(content);
    }

    return content;
  }

  /// Issue #2119 migration: removes a `registerSimulationBindings(getIt);`
  /// statement from [functionName] so the incremental merge path can
  /// re-append it last. A no-op when the call is absent.
  String _removeStaleSimulationCall(String content, String functionName) {
    const simulationCall = 'registerSimulationBindings(getIt);';
    if (!content.contains(simulationCall)) {
      return content;
    }
    final result = appendExecutor.undo(
      AppendRequest.functionStatement(
        source: content,
        functionName: functionName,
        memberSource: simulationCall,
      ),
    );
    return result.source;
  }

  /// #1102: appends the resetDependencies test-lane hook to an index
  /// that lacks it (existing-file merge path; full regeneration emits
  /// it through [RegistrationBuilder.buildIndexFile]). Inserted inside
  /// the GENERATED markers so the AST merge engine keeps owning it.
  String _ensureResetDependencies(String content) {
    if (RegExp(r'void\s+resetDependencies\s*\(').hasMatch(content)) {
      return content;
    }
    const resetFn = '''
/// Test-lane hook (issue #1102): unregisters everything
/// [setupDependencies] registered, so repeated setup in one process
/// (and between test cases) is idempotent.
void resetDependencies(GetIt getIt) {
  getIt.reset();
}
''';
    const marker = '// END GENERATED';
    final index = content.indexOf(marker);
    if (index == -1) return '$content\n$resetFn';
    return content.replaceRange(index, index, '$resetFn\n');
  }

  /// Resolves the package name for package-mode emission by walking up
  /// from [outputDir] to the project's `pubspec.yaml` (spec 025).
  String? _resolvePackageName(FileSystem fileSystem) {
    var current = outputDir;
    while (true) {
      final pubspec = path.join(current, 'pubspec.yaml');
      if (fileSystem.existsSync(pubspec)) {
        final content = fileSystem.readSync(pubspec);
        final match = RegExp(
          r'^name:\s*(\S+)',
          multiLine: true,
        ).firstMatch(content);
        return match?.group(1);
      }
      final parent = path.dirname(current);
      if (parent == current) return null;
      current = parent;
    }
  }

  /// The skew gate's project root (issue #1197): the generation
  /// target when the plugin context carries one, else the working
  /// directory — matching where the package config is resolved from.
  String _skewProjectRoot(PluginContext? context) {
    final root = context?.core.projectRoot ?? '';
    return root.isNotEmpty ? root : ProjectRoot.safeCurrentPath();
  }

  /// Whether the DI category index at [dirPath] exists on disk or was just
  /// generated in [files] (mirrors `_regenerateMainIndex`'s `hasIndex`).
  Future<bool> _hasCategoryIndex(
    String dirPath,
    List<GeneratedFile> files,
    FileSystem fileSystem,
  ) async {
    final indexPath = path.join(dirPath, 'index.dart');
    final deletedPaths = files
        .where((f) => f.action == 'deleted')
        .map((f) => f.path)
        .toSet();
    if (deletedPaths.contains(indexPath)) return false;
    final isJustGenerated = files.any(
      (f) =>
          f.path == indexPath &&
          (f.action == 'created' || f.action == 'updated'),
    );
    if (isJustGenerated) return true;
    return fileSystem.exists(indexPath);
  }

  /// Emits/refreshes the package registrar in package mode (spec 025,
  /// FR-004/FR-012): one standalone registration unit per package,
  /// aggregating every category index present on disk in a single pass.
  Future<GeneratedFile?> _generatePackageRegistrar(
    List<GeneratedFile> files, {
    bool revert = false,
    required FileSystem fileSystem,
  }) async {
    if (revert) {
      if (options.verbose) {
        print('  ⏭ Skipping package registrar on revert');
      }
      return null;
    }

    final packageName = _resolvePackageName(fileSystem);
    if (packageName == null) {
      if (options.verbose) {
        print('  ⏭ Package mode without pubspec.yaml — registrar skipped');
      }
      return null;
    }

    final entries = <({String folder, String label})>[
      (folder: 'usecases', label: 'UseCases'),
      (folder: 'datasources', label: 'DataSources'),
      (folder: 'repositories', label: 'Repositories'),
      (folder: 'services', label: 'Services'),
      (folder: 'providers', label: 'Providers'),
    ];

    final categories = <({String folder, String label})>[];
    for (final entry in entries) {
      final dirPath = path.join(outputDir, 'di', entry.folder);
      if (await _hasCategoryIndex(dirPath, files, fileSystem)) {
        categories.add(entry);
      }
    }

    if (categories.isEmpty) {
      // No contributions yet — the scaffold's stub registrar stays as-is.
      return null;
    }

    final registrarPath = path.join(
      outputDir,
      'di',
      '${packageName}_package_registrar.dart',
    );

    final content = packageRegistrarBuilder.build(
      packageName: packageName,
      categories: categories,
      coreImport: _coreImport,
    );

    return FileUtils.writeFile(
      registrarPath,
      content,
      'di_package_registrar',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      fileSystem: fileSystem,
    );
  }

  Future<GeneratedFile?> _generateServiceLocator({
    bool revert = false,
    required FileSystem fileSystem,
  }) async {
    final serviceLocatorPath = path.join(
      outputDir,
      'di',
      'service_locator.dart',
    );

    if (revert) {
      if (options.verbose) {
        print('  ⏭ Skipping deletion of shared file: $serviceLocatorPath');
      }
      return null;
    }

    if (await fileSystem.exists(serviceLocatorPath) && !options.force) {
      // Migrate: if the existing service_locator uses a different core
      // barrel than the detected project flavor, regenerate it so all
      // generated artifacts reference the correct package.
      final existingContent = await fileSystem.read(serviceLocatorPath);
      if (!existingContent.contains(_coreImport)) {
        final content = serviceLocatorBuilder.build(coreImport: _coreImport);
        return FileUtils.writeFile(
          serviceLocatorPath,
          content,
          'di_service_locator',
          force: true,
          dryRun: options.dryRun,
          verbose: options.verbose,
          revert: false,
          fileSystem: fileSystem,
        );
      }
      // Spec 0974 (issue #974, order 4): a shared artifact kept from a
      // previous run must be REPORTED as skipped, not silently dropped
      // from the run's file list — capabilities surface it as a
      // structured {target, reason} warning so callers can decide to
      // re-run with --force.
      return GeneratedFile(
        path: serviceLocatorPath,
        type: 'di_service_locator',
        action: 'skipped',
      );
    }

    final content = serviceLocatorBuilder.build(coreImport: _coreImport);

    return FileUtils.writeFile(
      serviceLocatorPath,
      content,
      'di_service_locator',
      force: true,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: false,
      fileSystem: fileSystem,
    );
  }

  /// Resolves the zuraffa barrel import for the current project flavor.
  ///
  /// Flutter apps import `package:zuraffa_flutter/zuraffa_flutter.dart`
  /// (which re-exports the core); pure Dart and unknown-flavor projects
  /// keep `package:zuraffa/zuraffa.dart`. Mirrors the pattern established
  /// by the view, presenter, controller, route, skin, and state plugins
  /// (issue #512).
  static String _resolveCoreImport(ProjectFlavor flavor) {
    return switch (flavor) {
      ProjectFlavor.flutter => 'package:zuraffa_flutter/zuraffa_flutter.dart',
      ProjectFlavor.pureDart ||
      ProjectFlavor.unknown => 'package:zuraffa/zuraffa.dart',
    };
  }

  static String _resolveSimulationImport(ProjectFlavor flavor) {
    // zuraffa_flutter does not re-export the simulation symbols
    // (kSimulationMode / SimulationFlavor), so always pull them from the
    // zuraffa package which owns them (#1722).
    return 'package:zuraffa/simulation.dart';
  }

  /// The declared type source of a constructor [param], resolved against the
  /// class's [fieldTypes] (name → declared type) when the parameter is a
  /// field-formal (`Type this._field`) — a field-formal carries its type on
  /// the field it binds to, not on the parameter itself. A plain/regular
  /// parameter carries its own `.type` (analyzer 14 `RegularFormalParameter`).
  /// Returns an empty string when the type cannot be determined.
  String _formalParameterType(
    ast.FormalParameter param,
    Map<String, String> fieldTypes,
  ) {
    if (param is ast.FieldFormalParameter) {
      final declared = param.type?.toSource();
      if (declared != null && declared.isNotEmpty) return declared;
      final name = param.name.lexeme;
      if (name.isNotEmpty) {
        final fieldType = fieldTypes[name];
        if (fieldType != null && fieldType.isNotEmpty) return fieldType;
      }
      return '';
    }
    try {
      final t = (param as dynamic).type;
      if (t != null) {
        final source = t.toSource() as String?;
        if (source != null && source.isNotEmpty) return source;
      }
    } catch (_) {
      // Parameter kind without a declared `type` (e.g. function-typed).
    }
    return '';
  }
}

/// One constructor parameter of a retained use-case file (issue #2128):
/// its name, declared type and whether it is a required named argument.
class _CtorParam {
  final String name;
  final String type;
  final bool required;

  const _CtorParam({
    required this.name,
    required this.type,
    required this.required,
  });
}

/// A parsed use-case constructor: positional and named parameters in
/// declaration order (issue #2128).
class _CtorSpec {
  final List<_CtorParam> positional;
  final List<_CtorParam> named;

  const _CtorSpec({required this.positional, required this.named});
}
