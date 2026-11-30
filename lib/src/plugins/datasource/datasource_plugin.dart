import 'package:args/command_runner.dart';
import 'package:path/path.dart' as path;

import '../../commands/datasource_command.dart';
import '../../core/generator_options.dart';
import '../../core/plugin_system/capability.dart';
import '../../core/plugin_system/cli_aware_plugin.dart';
import '../../core/plugin_system/plugin_interface.dart';
import '../../core/plugin_system/plugin_context.dart';
import 'package:zuraffa_core/zuraffa_core.dart';
import '../../models/generated_file.dart';
import '../../models/generator_config.dart';
import '../../utils/string_utils.dart';
import '../method_append/builders/inject_builder.dart';
import '../method_append/builders/method_append_builder.dart';
import '../method_append/capabilities/inject_capability.dart';
import '../method_append/capabilities/method_capability.dart';
import '../method_append/capabilities/private_method_capability.dart';
import 'builders/interface_generator.dart';
import 'builders/local_generator.dart';
import 'builders/remote_generator.dart';
import 'capabilities/create_datasource_capability.dart';

/// Manages data source generation for the data layer.
class DataSourcePlugin extends FileGeneratorPlugin implements CliAwarePlugin {
  final String outputDir;
  final GeneratorOptions options;

  late final DataSourceInterfaceBuilder interfaceGenerator;
  late final RemoteDataSourceBuilder remoteGenerator;
  late final LocalDataSourceBuilder localGenerator;
  final MethodAppendBuilder methodAppendBuilder;
  final InjectBuilder injectBuilder;

  DataSourcePlugin({
    required this.outputDir,
    this.options = const GeneratorOptions(),
    MethodAppendBuilder? methodAppendBuilder,
    InjectBuilder? injectBuilder,
  }) : methodAppendBuilder =
           methodAppendBuilder ??
           MethodAppendBuilder(outputDir: outputDir, options: options),
       injectBuilder =
           injectBuilder ??
           InjectBuilder(outputDir: outputDir, options: options) {
    interfaceGenerator = DataSourceInterfaceBuilder(
      outputDir: outputDir,
      options: options,
    );
    remoteGenerator = RemoteDataSourceBuilder(
      outputDir: outputDir,
      options: options,
    );
    localGenerator = LocalDataSourceBuilder(
      outputDir: outputDir,
      options: options,
    );
  }

  @override
  List<ZuraffaCapability> get capabilities => [
    CreateDataSourceCapability(this),
    MethodCapability(
      this,
      methodAppendBuilder: methodAppendBuilder,
      targetType: 'datasource',
    ),
    PrivateMethodCapability(
      this,
      methodAppendBuilder: methodAppendBuilder,
      targetType: 'datasource',
    ),
    InjectCapability(
      this,
      injectBuilder: injectBuilder,
      targetType: 'datasource',
    ),
  ];

  @override
  Command createCommand() => DataSourceCommand(this);

  @override
  String get id => 'datasource';

  @override
  String get name => 'DataSource Plugin';

  @override
  String get version => '1.0.0';

  @override
  JsonSchema get configSchema => {
    'type': 'object',
    'properties': {
      'local': {
        'type': 'boolean',
        'default': false,
        'description': 'Generate local data source',
      },
      'remote': {
        'type': 'boolean',
        'default': true,
        'description': 'Generate remote data source',
      },
      'cache': {
        'type': 'boolean',
        'default': false,
        'description': 'Enable caching dependencies',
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
      methods:
          context.data['methods']?.cast<String>().toList() ??
          (context.data['no-entity'] == true
              ? []
              : ['get', 'update', 'toggle']),
      domain: context.data['domain'],
      repo: context.data['repo'],
      paramsType: context.data['params'],
      returnsType: context.data['returns'],
      generateDataSource: true,
      generateLocal: context.get<bool>('local') ?? false,
      generateRemote: context.get<bool>('remote') ?? true,
      enableCache: _resolveEnableCache(context),
      enableSync: context.get<bool>('sync') ?? false,
      useService:
          context.data['use-service'] == true ||
          context.data['useService'] == true,
      noEntity: context.data['no-entity'] == true,
      // #294: read id-field / query-field from the CLI/MakeCommand-resolved
      // context so generators don't hardcode `EntityFields.id` for
      // entities whose id field is e.g. `depotId`.
      idField: context.data['id-field'] ?? 'id',
      idFieldType: context.data['id-field-type'] ?? 'String',
      queryField: context.data['query-field'] ?? 'id',
      queryFieldType: context.data['query-field-type'],
      appendToExisting:
          context.data['append'] == true ||
          context.data['method_append'] == true ||
          (context.data['no-entity'] == true && context.data['repo'] != null),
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

  @override
  Future<List<GeneratedFile>> generate(
    GeneratorConfig config, {
    PluginContext? context,
  }) async {
    if (config.outputDir != outputDir ||
        config.dryRun != options.dryRun ||
        config.force != options.force ||
        config.verbose != options.verbose ||
        config.revert != options.revert) {
      final delegator = DataSourcePlugin(
        outputDir: config.outputDir,
        options: GeneratorOptions(
          dryRun: config.dryRun,
          force: config.force,
          verbose: config.verbose,
          revert: config.revert,
        ),
      );
      return delegator.generate(config, context: context);
    }

    if (!(config.generateData ||
        config.generateDataSource ||
        config.appendToExisting)) {
      if (!config.revert) return [];
    }
    if (config.hasService) {
      return [];
    }

    final fs = context?.fileSystem ?? FileSystem.create();

    final interfaceGen = context != null
        ? DataSourceInterfaceBuilder(
            outputDir: outputDir,
            options: options,
            fileSystem: context.fileSystem,
          )
        : interfaceGenerator;

    final remoteGen = context != null
        ? RemoteDataSourceBuilder(
            outputDir: outputDir,
            options: options,
            fileSystem: context.fileSystem,
          )
        : remoteGenerator;

    final localGen = context != null
        ? LocalDataSourceBuilder(
            outputDir: outputDir,
            options: options,
            fileSystem: context.fileSystem,
          )
        : localGenerator;

    final files = <GeneratedFile>[];

    final repoBase = config.repo ?? config.name;
    final repoName = repoBase.endsWith('Repository')
        ? repoBase.replaceAll('Repository', '')
        : repoBase;
    final repoSnake = StringUtils.camelToSnake(repoName);

    final remotePath = path.join(
      outputDir,
      'data',
      'datasources',
      repoSnake,
      '${repoSnake}_remote_datasource.dart',
    );
    final localPath = path.join(
      outputDir,
      'data',
      'datasources',
      repoSnake,
      '${repoSnake}_local_datasource.dart',
    );

    final remoteExists = await fs.exists(remotePath);
    final localExists = await fs.exists(localPath);

    if (config.appendToExisting) {
      files.add(await interfaceGen.generate(config));

      if (remoteExists || config.generateRemote) {
        files.add(await remoteGen.generate(config));
      }

      if (localExists || config.generateLocal || config.enableCache) {
        files.add(await localGen.generate(config));
      }

      return files;
    }

    if (config.generateLocal || config.enableCache || config.enableSync) {
      files.add(await localGen.generate(config));
    }

    if (config.generateRemote ||
        (config.enableCache && !config.generateLocal) ||
        config.enableSync) {
      files.add(await remoteGen.generate(config));
    }

    files.add(await interfaceGen.generate(config));

    return files;
  }
}
