import 'package:args/command_runner.dart';
import 'package:code_builder/code_builder.dart';
import 'package:path/path.dart' as path;

import '../../commands/presenter_command.dart';
import '../../core/builder/patterns/common_patterns.dart';
import '../../core/generator_options.dart';
import '../../core/plugin_system/capability.dart';
import '../../core/plugin_system/cli_aware_plugin.dart';
import '../../core/plugin_system/plugin_interface.dart';
import '../../core/plugin_system/plugin_context.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import '../../models/generated_file.dart';
import '../../models/generator_config.dart';
import '../../models/parsed_usecase_info.dart';
import '../../utils/file_utils.dart';
import '../../utils/string_utils.dart';
import '../../utils/project_flavor.dart';
import 'builders/presenter_class_builder.dart';
import 'capabilities/create_presenter_capability.dart';
import '../../utils/crud_method_vocabulary.dart';

class PresenterPlugin extends FileGeneratorPlugin implements CliAwarePlugin {
  final String outputDir;
  final GeneratorOptions options;
  final PresenterClassBuilder classBuilder;
  final FileSystem fileSystem;

  PresenterPlugin({
    required this.outputDir,
    this.options = const GeneratorOptions(),
    this.classBuilder = const PresenterClassBuilder(),
    FileSystem? fileSystem,
  }) : fileSystem = fileSystem ?? FileSystem.create();

  @override
  List<ZuraffaCapability> get capabilities => [CreatePresenterCapability(this)];

  @override
  String get id => 'presenter';

  @override
  String get name => 'Presenter Plugin';

  @override
  String get version => '1.0.0';

  @override
  Command createCommand() => PresenterCommand(this);

  @override
  JsonSchema get configSchema => {
    'type': 'object',
    'properties': {
      'vpc': {
        'type': 'boolean',
        'default': false,
        'description': 'Generate full View/Presenter/Controller set',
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
      generatePresenter: true,
      generateVpcs: context.get<bool>('vpc') ?? context.data['vpcs'] == true,
      methods:
          context.data['methods']?.cast<String>().toList() ??
          (context.data['no-entity'] == true
              ? []
              : ['get', 'update', 'toggle']),
      domain: context.data['domain'],
      idField: context.data['id-field'] ?? 'id',
      idFieldType: context.data['id-field-type'] ?? 'String',
      queryField: context.data['query-field'] ?? 'id',
      queryFieldType: context.data['query-field-type'],
      usecases: context.data['usecases']?.cast<String>().toList() ?? [],
      paramsType: context.data['params'],
      returnsType: context.data['returns'],
      useCaseType: context.data['type'] ?? 'usecase',
      noEntity: context.data['no-entity'] == true,
      generateState: context.data['state'] == true,
      generateDi: context.data['di'] == true,
    );

    return generate(config, context: context);
  }

  @override
  Future<List<GeneratedFile>> generate(
    GeneratorConfig config, {
    PluginContext? context,
  }) async {
    if (!config.generatePresenter && !config.generateVpcs && !config.revert) {
      return [];
    }

    if (config.outputDir != outputDir ||
        config.dryRun != options.dryRun ||
        config.force != options.force ||
        config.verbose != options.verbose ||
        config.revert != options.revert) {
      final delegator = PresenterPlugin(
        outputDir: config.outputDir,
        options: GeneratorOptions(
          dryRun: config.dryRun,
          force: config.force,
          verbose: config.verbose,
          revert: config.revert,
        ),
        classBuilder: classBuilder,
        fileSystem: context?.fileSystem,
      );
      return delegator.generate(config, context: context);
    }

    final fs = context?.fileSystem ?? fileSystem;

    // #420: presenters reference `Presenter`/`CancelToken` from zuraffa_flutter
    // and are meant for Flutter apps. In a pure-Dart target package (pubspec.yaml
    // without a `flutter:` dependency) emitting this code violates Constitution
    // VII (Engine Purity) and breaks `dart analyze`. Skip with a clear warning.
    final flavor = await detectProjectFlavor(outputDir, fs);
    if (flavor == ProjectFlavor.pureDart) {
      print(
        '⚠️ Skipping presenter generation: target project is a pure-Dart '
        'package (no `flutter:` in pubspec.yaml). Presenters depend on '
        'zuraffa_flutter (Constitution VII: Engine Purity). Run '
        '`zfa presenter create` inside a Flutter project.',
      );
      return [];
    }

    final entityName = config.name;
    final entitySnake = config.nameSnake;
    final entityCamel = config.nameCamel;
    final presenterName = config.effectivePresenterName;
    final fileName = '${entitySnake}_presenter.dart';

    final domainSnake = config.effectiveDomain;
    final presenterDirPath = path.join(
      outputDir,
      'presentation',
      'pages',
      domainSnake,
    );
    final filePath = path.join(presenterDirPath, fileName);

    final useDi = config.generateDi;
    final repoFields = useDi ? [] : _buildRepoFields(config);
    final usecaseInfo = await _buildUseCaseInfo(config, entityName, fs);
    final usecaseFields = _buildUseCaseFields(usecaseInfo);
    final constructor = _buildConstructor(config, usecaseInfo, useDi);
    final methods = await _buildMethods(
      config,
      usecaseInfo,
      entityName,
      entityCamel,
      fs,
    );
    final imports = await _buildImports(
      config,
      usecaseInfo,
      domainSnake,
      useDi,
      fs,
    );

    final content = classBuilder.build(
      PresenterClassSpec(
        className: presenterName,
        fields: [...repoFields, ...usecaseFields],
        constructor: constructor,
        methods: methods,
        imports: imports,
      ),
    );

    final file = await FileUtils.writeFile(
      filePath,
      content,
      'presenter',
      force: options.force,
      dryRun: options.dryRun,
      verbose: options.verbose,
      revert: config.revert,
      fileSystem: fs,
    );
    return [file];
  }

  List<Field> _buildRepoFields(GeneratorConfig config) {
    return config.effectiveRepos
        .map(
          (repo) => Field(
            (f) => f
              ..modifier = FieldModifier.final$
              ..type = refer(repo)
              ..name = StringUtils.pascalToCamel(repo),
          ),
        )
        .toList();
  }

  Future<List<ParsedUseCaseInfo>> _buildUseCaseInfo(
    GeneratorConfig config,
    String entityName,
    FileSystem fs,
  ) async {
    final infos = <ParsedUseCaseInfo>[];

    // Entity-based usecases
    if (!config.noEntity) {
      for (final method in config.methods) {
        infos.add(_getUseCaseInfo(method, entityName));
      }
    }

    // Custom usecases
    if (config.isOrchestrator) {
      for (final u in config.usecases) {
        infos.add(
          await CommonPatterns.parseUseCaseInfo(
            u,
            config,
            outputDir,
            fileSystem: fs,
          ),
        );
      }
    } else if (config.isCustomUseCase &&
        config.methods.isEmpty &&
        !config.noEntity) {
      infos.add(
        ParsedUseCaseInfo(
          // Issue #1723 review: reference the normalized class — must match
          // what the custom usecase generator declares for its file.
          className: StringUtils.normalizeUseCaseClassName(config.name),
          fieldName: config.nameCamel,
        ),
      );
    }

    return infos;
  }

  List<Field> _buildUseCaseFields(List<ParsedUseCaseInfo> useCases) {
    return useCases
        .map(
          (info) => Field(
            (f) => f
              ..modifier = FieldModifier.final$
              ..late = true
              ..type = refer(info.className)
              ..name = '_${info.fieldName}',
          ),
        )
        .toList();
  }

  ParsedUseCaseInfo _getUseCaseInfo(String method, String entityName) {
    switch (method) {
      case 'get':
        return ParsedUseCaseInfo(
          className: 'Get${entityName}UseCase',
          fieldName: 'get$entityName',
        );
      case 'list':
      case 'getList':
        return ParsedUseCaseInfo(
          className: 'Get${entityName}ListUseCase',
          fieldName: 'get${entityName}List',
        );
      case 'create':
        return ParsedUseCaseInfo(
          className: 'Create${entityName}UseCase',
          fieldName: 'create$entityName',
        );
      case 'update':
        return ParsedUseCaseInfo(
          className: 'Update${entityName}UseCase',
          fieldName: 'update$entityName',
        );
      case 'toggle':
        return ParsedUseCaseInfo(
          className: 'Toggle${entityName}UseCase',
          fieldName: 'toggle$entityName',
        );
      case 'delete':
        return ParsedUseCaseInfo(
          className: 'Delete${entityName}UseCase',
          fieldName: 'delete$entityName',
        );
      case 'watch':
        return ParsedUseCaseInfo(
          className: 'Watch${entityName}UseCase',
          fieldName: 'watch$entityName',
        );
      case 'watchList':
        return ParsedUseCaseInfo(
          className: 'Watch${entityName}ListUseCase',
          fieldName: 'watch${entityName}List',
        );
      default:
        return ParsedUseCaseInfo(
          className: '${StringUtils.capitalize(method)}${entityName}UseCase',
          fieldName: '$method$entityName',
        );
    }
  }

  Constructor _buildConstructor(
    GeneratorConfig config,
    List<ParsedUseCaseInfo> useCases,
    bool useDi,
  ) {
    final registrations = <Code>[];

    if (useDi) {
      for (final info in useCases) {
        registrations.add(
          refer('_${info.fieldName}')
              .assign(
                refer('registerUseCase').call([
                  refer('getIt').call([], {}, [refer(info.className)]),
                ]),
              )
              .statement,
        );
      }

      return Constructor(
        (c) => c..body = Block((b) => b..statements.addAll(registrations)),
      );
    }

    final repoParams = config.effectiveRepos
        .map(
          (repo) => Parameter(
            (p) => p
              ..name = StringUtils.pascalToCamel(repo)
              ..toThis = true
              ..named = true
              ..required = true,
          ),
        )
        .toList();

    final mainRepo = config.effectiveRepos.isNotEmpty
        ? StringUtils.pascalToCamel(config.effectiveRepos.first)
        : (config.hasService
              ? StringUtils.pascalToCamel(config.effectiveService!)
              : 'repository');

    for (final info in useCases) {
      registrations.add(
        refer('_${info.fieldName}')
            .assign(
              refer('registerUseCase').call([
                refer(info.className).call([
                  if (config.effectiveRepos.isNotEmpty || config.hasService)
                    refer(mainRepo),
                ]),
              ]),
            )
            .statement,
      );
    }

    return Constructor(
      (c) => c
        ..optionalParameters.addAll(repoParams)
        ..body = Block((b) => b..statements.addAll(registrations)),
    );
  }

  Future<List<Method>> _buildMethods(
    GeneratorConfig config,
    List<ParsedUseCaseInfo> useCases,
    String entityName,
    String entityCamel,
    FileSystem fs,
  ) async {
    final methods = <Method>[];
    final map = {for (final info in useCases) info.fieldName: info};

    // 1. Entity-based methods
    for (final method in config.methods) {
      final fieldName = switch (method) {
        'get' => 'get$entityName',
        'list' || 'getList' => 'get${entityName}List',
        'create' => 'create$entityName',
        'update' => 'update$entityName',
        'delete' => 'delete$entityName',
        'watch' => 'watch$entityName',
        'watchList' => 'watch${entityName}List',
        _ => '$method$entityName',
      };

      final info = map[fieldName];
      if (info == null) continue;

      switch (method) {
        case 'get':
          methods.add(_buildGetMethod(config, info, entityName));
          break;
        case 'list':
        case 'getList':
          methods.add(_buildGetListMethod(info, entityName));
          break;
        case 'create':
          methods.add(_buildCreateMethod(info, entityName, entityCamel));
          break;
        case 'update':
          methods.add(_buildUpdateMethod(config, info, entityName));
          break;
        case 'toggle':
          methods.add(_buildToggleMethod(config, info, entityName));
          break;
        case 'delete':
          methods.add(_buildDeleteMethod(config, info));
          break;
        case 'watch':
          methods.add(_buildWatchMethod(config, info, entityName));
          // Add Record-based bundle for watch (Analyzer 12 support)
          methods.add(_buildWatchRecordMethod(config, info, entityName));
          break;
        case 'watchList':
          methods.add(_buildWatchListMethod(info, entityName));
          break;
      }
    }

    // 2. Custom methods
    if (config.isOrchestrator) {
      for (final u in config.usecases) {
        final info = await CommonPatterns.parseUseCaseInfo(
          u,
          config,
          outputDir,
          fileSystem: fs,
        );
        methods.add(_buildCustomMethod(config, info));
      }
    } else if (config.isCustomUseCase &&
        config.methods.isEmpty &&
        // Issue #1185: `useCases` is legitimately empty for --no-entity runs
        // with no method set — _buildUseCaseInfo skips entity-based usecases
        // (noEntity) and its synthetic custom-usecase branch requires
        // `!config.noEntity`. The unguarded `useCases.first` crashed such
        // runs with "Bad state: No element". Skip the custom method when
        // there is no usecase info to build from; the emitted bare
        // presenter matches the accepted `--methods=get --no-entity` shape.
        useCases.isNotEmpty) {
      methods.add(_buildCustomMethod(config, useCases.first));
    }

    return methods;
  }

  Method _buildCustomMethod(GeneratorConfig config, ParsedUseCaseInfo info) {
    final returns = info.returnsType ?? config.returnsType ?? 'void';
    final params = info.paramsType ?? config.paramsType ?? 'NoParams';
    final isStream = (info.useCaseType ?? config.useCaseType) == 'stream';

    // Parse nullability
    final isNullable = returns.endsWith('?');
    final baseReturns = isNullable
        ? returns.substring(0, returns.length - 1)
        : returns;

    final resultType = TypeReference(
      (b) => b
        ..symbol = 'Result'
        ..types.addAll([
          TypeReference(
            (b) => b
              ..symbol = baseReturns
              ..isNullable = isNullable,
          ),
          refer('AppFailure'),
        ]),
    );

    final returnType = TypeReference(
      (b) => b
        ..symbol = isStream ? 'Stream' : 'Future'
        ..types.add(resultType),
    );

    return Method(
      (m) => m
        ..name = info.fieldName
        ..returns = returnType
        ..requiredParameters.addAll(
          params == 'NoParams'
              ? const []
              : [
                  Parameter(
                    (p) => p
                      ..name = 'params'
                      ..type = refer(params),
                  ),
                ],
        )
        ..optionalParameters.add(_cancelTokenParam())
        ..body = Block(
          (b) => b
            ..statements.add(
              refer('_${info.fieldName}')
                  .property('call')
                  .call(
                    [
                      if (params != 'NoParams')
                        refer('params')
                      else
                        refer('NoParams').constInstance([]),
                    ],
                    {'cancelToken': refer('cancelToken')},
                  )
                  .returned
                  .statement,
            ),
        ),
    );
  }

  Method _buildGetMethod(
    GeneratorConfig config,
    ParsedUseCaseInfo info,
    String entityName,
  ) {
    final paramsExpression = config.queryFieldType == 'NoParams'
        ? refer('NoParams').constInstance([])
        : refer('QueryParams<$entityName>').property('fromTrusted').call([], {
            // v3: the field descriptor IS the predicate builder
            // (`<E>Fields.<f>.equals(v)` -> ZorphyFilter), the type
            // QueryParams.filter carries.
            'filter': refer('${entityName}Fields')
                .property(config.queryField)
                .property('equals')
                .call([refer(config.queryField)]),
          });

    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call([paramsExpression], {'cancelToken': refer('cancelToken')});

    return Method(
      (m) => m
        ..name = 'get$entityName'
        ..returns = refer('Future<Result<$entityName, AppFailure>>')
        ..requiredParameters.addAll(
          config.queryFieldType == 'NoParams'
              ? const []
              : [
                  Parameter(
                    (p) => p
                      ..name = config.queryField
                      ..type = refer(config.queryFieldType),
                  ),
                ],
        )
        ..optionalParameters.add(_cancelTokenParam())
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildGetListMethod(ParsedUseCaseInfo info, String entityName) {
    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call(
          [
            refer('params').ifNullThen(
              refer('ListQueryParams<$entityName>.fromTrusted').call([]),
            ),
          ],
          {'cancelToken': refer('cancelToken')},
        );

    return Method(
      (m) => m
        ..name = 'get${entityName}List'
        ..returns = refer('Future<Result<List<$entityName>, AppFailure>>')
        ..optionalParameters.addAll([
          // `fromTrusted` is not const (the `params` Map is defensively
          // copied) and a default parameter value must be — so the default
          // is `null` and an omitted query is built at call time.
          Parameter(
            (p) => p
              ..name = 'params'
              ..type = refer('ListQueryParams<$entityName>?')
              ..defaultTo = const Code('null'),
          ),
          _cancelTokenParam(),
        ])
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildCreateMethod(
    ParsedUseCaseInfo info,
    String entityName,
    String entityCamel,
  ) {
    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call([refer(entityCamel)], {'cancelToken': refer('cancelToken')});

    return Method(
      (m) => m
        ..name = 'create$entityName'
        ..returns = refer('Future<Result<$entityName, AppFailure>>')
        ..requiredParameters.add(
          Parameter(
            (p) => p
              ..name = entityCamel
              ..type = refer(entityName),
          ),
        )
        ..optionalParameters.add(_cancelTokenParam())
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildUpdateMethod(
    GeneratorConfig config,
    ParsedUseCaseInfo info,
    String entityName,
  ) {
    final dataType = config.useZorphy
        ? '${entityName}Patch'
        : 'Partial<$entityName>';
    final updateParams = refer('UpdateParams<${config.idFieldType}, $dataType>')
        .property('fromTrusted')
        .call([], {'id': refer(config.idField), 'data': refer('data')});
    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call([updateParams], {'cancelToken': refer('cancelToken')});

    return Method(
      (m) => m
        ..name = 'update$entityName'
        ..returns = refer('Future<Result<$entityName, AppFailure>>')
        ..requiredParameters.addAll([
          Parameter(
            (p) => p
              ..name = config.idField
              ..type = refer(config.idFieldType),
          ),
          Parameter(
            (p) => p
              ..name = 'data'
              ..type = refer(dataType),
          ),
        ])
        ..optionalParameters.add(_cancelTokenParam())
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildToggleMethod(
    GeneratorConfig config,
    ParsedUseCaseInfo info,
    String entityName,
  ) {
    final fieldEnum = toggleFieldType(entityName);
    // #302: forward `toggleValue` (not `value`) into the ToggleParams.value
    // field. The toggle-value parameter is renamed to `toggleValue` below so
    // it can never collide with `config.idField` (which resolves to `value`
    // for entities like Barcode whose first declared field is `value`).
    // The ToggleParams constructor's `value:` named field is unaffected — it
    // is a class field name, not a parameter name.
    final toggleParams =
        refer(
          'ToggleParams<${config.idFieldType}, $fieldEnum>',
        ).property('fromTrusted').call([], {
          'id': refer(config.idField),
          'field': refer('field'),
          'value': refer('toggleValue'),
        });

    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call([toggleParams], {'cancelToken': refer('cancelToken')});

    return Method(
      (m) => m
        ..name = 'toggle$entityName'
        ..returns = refer('Future<Result<$entityName, AppFailure>>')
        ..requiredParameters.addAll([
          Parameter(
            (p) => p
              ..name = config.idField
              ..type = refer(config.idFieldType),
          ),
          Parameter(
            (p) => p
              ..name = 'field'
              ..type = refer(fieldEnum),
          ),
          Parameter(
            (p) => p
              ..name = 'toggleValue'
              ..type = refer('bool'),
          ),
        ])
        ..optionalParameters.add(_cancelTokenParam())
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildDeleteMethod(GeneratorConfig config, ParsedUseCaseInfo info) {
    final deleteParams = refer(
      'DeleteParams<${config.idFieldType}>',
    ).property('fromTrusted').call([], {'id': refer(config.idField)});
    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call([deleteParams], {'cancelToken': refer('cancelToken')});

    return Method(
      (m) => m
        ..name = 'delete${config.name}'
        ..returns = refer('Future<Result<void, AppFailure>>')
        ..requiredParameters.add(
          Parameter(
            (p) => p
              ..name = config.idField
              ..type = refer(config.idFieldType),
          ),
        )
        ..optionalParameters.add(_cancelTokenParam())
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildWatchMethod(
    GeneratorConfig config,
    ParsedUseCaseInfo info,
    String entityName,
  ) {
    final paramsExpression = config.queryFieldType == 'NoParams'
        ? refer('NoParams').constInstance([])
        : refer('QueryParams<$entityName>').property('fromTrusted').call([], {
            // v3: the field descriptor IS the predicate builder
            // (`<E>Fields.<f>.equals(v)` -> ZorphyFilter), the type
            // QueryParams.filter carries.
            'filter': refer('${entityName}Fields')
                .property(config.queryField)
                .property('equals')
                .call([refer(config.queryField)]),
          });

    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call([paramsExpression], {'cancelToken': refer('cancelToken')});

    return Method(
      (m) => m
        ..name = 'watch$entityName'
        ..returns = refer('Stream<Result<$entityName, AppFailure>>')
        ..requiredParameters.addAll(
          config.queryFieldType == 'NoParams'
              ? const []
              : [
                  Parameter(
                    (p) => p
                      ..name = config.queryField
                      ..type = refer(config.queryFieldType),
                  ),
                ],
        )
        ..optionalParameters.add(_cancelTokenParam())
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildWatchListMethod(ParsedUseCaseInfo info, String entityName) {
    final callExpression = refer('_${info.fieldName}')
        .property('call')
        .call(
          [
            refer('params').ifNullThen(
              refer('ListQueryParams<$entityName>.fromTrusted').call([]),
            ),
          ],
          {'cancelToken': refer('cancelToken')},
        );

    return Method(
      (m) => m
        ..name = 'watch${entityName}List'
        ..returns = refer('Stream<Result<List<$entityName>, AppFailure>>')
        ..optionalParameters.addAll([
          // `fromTrusted` is not const (the `params` Map is defensively
          // copied) and a default parameter value must be — so the default
          // is `null` and an omitted query is built at call time.
          Parameter(
            (p) => p
              ..name = 'params'
              ..type = refer('ListQueryParams<$entityName>?')
              ..defaultTo = const Code('null'),
          ),
          _cancelTokenParam(),
        ])
        ..body = Block(
          (b) => b..statements.add(callExpression.returned.statement),
        ),
    );
  }

  Method _buildWatchRecordMethod(
    GeneratorConfig config,
    ParsedUseCaseInfo info,
    String entityName,
  ) {
    final paramsExpression = config.queryFieldType == 'NoParams'
        ? refer('NoParams').constInstance([])
        : refer('QueryParams<$entityName>').property('fromTrusted').call([], {
            // v3: the field descriptor IS the predicate builder
            // (`<E>Fields.<f>.equals(v)` -> ZorphyFilter), the type
            // QueryParams.filter carries.
            'filter': refer('${entityName}Fields')
                .property(config.queryField)
                .property('equals')
                .call([refer(config.queryField)]),
          });

    final getCall = refer('_${info.fieldName}')
        .property('call')
        .call([paramsExpression])
        .property('first'); // Use .first to get Future from Stream

    final watchCall = refer(
      '_${info.fieldName}',
    ).property('call').call([paramsExpression]);

    // Note: In a real implementation, the presenter might handle the logic
    // to combine these or use a specific UseCase.
    // For this boilerplate, we return the Record (Analyzer 12/Dart 3.0)
    final recordType =
        '(Future<Result<$entityName, AppFailure>> initial, Stream<Result<$entityName, AppFailure>> updates)';

    return Method(
      (m) => m
        ..name = 'watch${entityName}Record'
        ..returns = refer(recordType)
        ..requiredParameters.addAll(
          config.queryFieldType == 'NoParams'
              ? const []
              : [
                  Parameter(
                    (p) => p
                      ..name = config.queryField
                      ..type = refer(config.queryFieldType),
                  ),
                ],
        )
        ..body = Block((b) {
          final emitter = DartEmitter(useNullSafetySyntax: true);
          final getSource = getCall.accept(emitter);
          final watchSource = watchCall.accept(emitter);
          b.statements.add(Code('return ($getSource, $watchSource);'));
        }),
    );
  }

  Parameter _cancelTokenParam() {
    return Parameter(
      (p) => p
        ..name = 'cancelToken'
        ..type = refer('CancelToken?'),
    );
  }

  Future<List<String>> _buildImports(
    GeneratorConfig config,
    List<ParsedUseCaseInfo> useCases,
    String domainSnake,
    bool useDi,
    FileSystem fs,
  ) async {
    // #284/#281: Presentation layer imports `zuraffa_flutter` (which
    // re-exports `zuraffa` + Flutter-specific Presenter type) instead of
    // `zuraffa` alone — generated Flutter apps depend on `zuraffa_flutter`.
    final imports = <String>['package:zuraffa_flutter/zuraffa_flutter.dart'];

    if (config.isCustomUseCase || config.isOrchestrator) {
      final types = <String>[];
      if (!config.noEntity) {
        types.add(config.name);
      }
      // Only add types that are explicitly used in the presenter class (fields/params)
      if (config.returnsType != null) {
        types.addAll(CommonPatterns.extractBaseTypes(config.returnsType!));
      }
      if (config.paramsType != null) {
        types.addAll(CommonPatterns.extractBaseTypes(config.paramsType!));
      }
      for (final info in useCases) {
        // We DO need types used in field types and method signatures
        if (info.paramsType != null) {
          types.addAll(CommonPatterns.extractBaseTypes(info.paramsType!));
        }
        if (info.returnsType != null) {
          types.addAll(CommonPatterns.extractBaseTypes(info.returnsType!));
        }
      }
      // #321: include the id/query field types in the import resolution so
      // enum-typed ids (e.g. messageTypeId: SomeEnum) get the enum barrel
      // import emitted. Primitive types (String/int/double/...) are
      // filtered out by KnownTypes.isExcluded inside CommonPatterns.
      types.add(config.idFieldType);
      types.add(config.queryFieldType);

      final entityImports = CommonPatterns.entityImports(
        types,
        config,
        depth: 3,
        fileSystem: fs,
      );
      imports.addAll(entityImports);
    } else {
      imports.add('../../../domain/entities/$domainSnake/$domainSnake.dart');
      // #321: even in the standard entity-preset branch, the id/query
      // field types appear in generated signatures (UpdateParams<IdType,
      // Patch>, ToggleParams<IdType, Field>, DeleteParams<IdType>, ...).
      // When the id field is an enum (e.g. messageTypeId: SomeEnum), the
      // enum barrel import must be emitted here too — the entity file's
      // own `import '../enums/index.dart'` is private and not re-exported,
      // so the presenter file references the enum symbol directly without
      // it being in scope. Primitive types are filtered out by
      // KnownTypes.isExcluded, so a plain `String` id adds nothing.
      final sigTypeImports = CommonPatterns.entityImports(
        [config.idFieldType, config.queryFieldType],
        config,
        depth: 3,
        fileSystem: fs,
      );
      imports.addAll(sigTypeImports);
    }

    if (useDi) {
      imports.add('../../../di/service_locator.dart');
    } else {
      for (final repo in config.effectiveRepos) {
        final repoSnake = StringUtils.camelToSnake(
          repo.replaceAll('Repository', ''),
        );
        imports.add(
          '../../../domain/repositories/${repoSnake}_repository.dart',
        );
      }
    }

    for (final info in useCases) {
      final usecaseSnake = StringUtils.camelToSnake(
        info.className.replaceAll('UseCase', ''),
      );
      final usecaseDomain = await CommonPatterns.findUseCaseDomain(
        usecaseSnake,
        domainSnake,
        outputDir,
        fileSystem: fs,
      );
      imports.add(
        '../../../domain/usecases/$usecaseDomain/${usecaseSnake}_usecase.dart',
      );

      if (info.paramsType != null || info.returnsType != null) {
        final types = <String>[];
        if (info.paramsType != null) types.add(info.paramsType!);
        if (info.returnsType != null) types.add(info.returnsType!);
        final entityImports = CommonPatterns.entityImports(
          types,
          config,
          depth: 3,
          fileSystem: fs,
        );
        imports.addAll(entityImports);
      }
    }

    return imports.toSet().toList();
  }
}
