import 'dart:io';

import 'package:path/path.dart' as path;

import '../../../core/plugin_system/capability.dart';
import '../di_plugin.dart';
import '../../../models/generator_config.dart';
import '../../../models/generated_file.dart';
import '../../../utils/string_utils.dart';
import 'create_di_capability.dart';
import 'di_receipt_inputs.dart';

class RegisterCapability implements ZuraffaCapability {
  final DiPlugin plugin;

  /// Project root the standalone receipt (`.zfa/receipts/`, spec 0974)
  /// resolves from. Defaults to the current working directory — the CLI
  /// contract. Injectable so tests can point at a temp fixture.
  final String? projectRoot;

  RegisterCapability(this.plugin, {this.projectRoot});

  @override
  String get name => 'register';

  @override
  String get description => 'Register an existing class in DI';

  @override
  JsonSchema get inputSchema => {
    'type': 'object',
    'properties': {
      'target': {
        'type': 'string',
        'description':
            'Name of the class to register (e.g. CategoryProvider, ListingUseCase)',
      },

      'domain': {
        'type': 'string',
        'description': 'Domain name (required if it cannot be inferred)',
      },
      'dryRun': {
        'type': 'boolean',
        'description': 'Run without writing files',
        'default': false,
      },
      'force': {
        'type': 'boolean',
        'description': 'Force overwrite existing files',
        'default': false,
      },
      'verbose': {
        'type': 'boolean',
        'description': 'Enable verbose logging',
        'default': false,
      },
    },
    'required': ['target'],
  };

  @override
  JsonSchema get outputSchema => {
    'type': 'object',
    'properties': {
      'files': {
        'type': 'array',
        'items': {'type': 'string'},
      },
    },
  };

  @override
  Future<EffectReport> plan(Map<String, dynamic> args) async {
    final files = await _runRegistration(args, dryRun: true);

    return EffectReport(
      planId: 'plan_${DateTime.now().millisecondsSinceEpoch}',
      pluginId: plugin.id,
      capabilityName: name,
      args: args,
      changes: files
          .map((f) => Effect(file: f.path, action: f.action, diff: null))
          .toList(),
    );
  }

  @override
  Future<ExecutionResult> execute(Map<String, dynamic> args) async {
    final dryRun = args['dryRun'] == true;
    final revert = args['revert'] == true;
    final target = args['target']?.toString() ?? '';

    List<GeneratedFile> files;
    try {
      files = await _runRegistration(args, dryRun: dryRun);
    } catch (e, st) {
      st.toString();

      // Spec 0974 (issue #974, order 4): real verdicts — a generation
      // failure must surface as success: false with the failure message,
      // never as an unhandled crash or a hardcoded success.
      return ExecutionResult(
        success: false,
        message: 'di register failed for $target: $e',
        data: {'generatedFiles': const <GeneratedFile>[]},
      );
    }

    // Spec 0974 (issue #974, order 3): the standalone path ships proof.
    // Issue #1130: the capability does NOT write its own receipt — the
    // CapabilityInvocationWrapper is the sole receipt writer. The index
    // digest aggregate is exposed on args for the wrapper to alias into
    // the proof.v1 input map.
    if (!dryRun && !revert && DiReceiptInputs.hasWritableOutput(files)) {
      args['_indexFiles'] = DiReceiptInputs.indexHashes(
        files,
        projectRoot ?? Directory.current.path,
      );
    }

    return ExecutionResult(
      success: true,
      files: files.map((f) => f.path).toList(),
      data: {'generatedFiles': files},
      warnings: CreateDiCapability.structuredWarnings(target, files),
    );
  }

  Future<List<GeneratedFile>> _runRegistration(
    Map<String, dynamic> args, {
    required bool dryRun,
  }) async {
    final target = args['target'] as String;
    final outputDir = plugin.outputDir;
    final domain = args['domain'];
    final force = args['force'] ?? false;
    final verbose = args['verbose'] ?? false;

    // Determine type and base name
    String baseName = target;
    bool isUseCase = target.endsWith('UseCase');
    bool isService = target.endsWith('Service');
    bool isProvider = target.endsWith('Provider');
    bool isMockProvider = target.endsWith('MockProvider');
    bool isRepository = target.endsWith('Repository');
    bool isDataSource = target.endsWith('DataSource');
    bool isMockDataSource = target.endsWith('MockDataSource');

    if (isUseCase) baseName = target.replaceAll('UseCase', '');
    if (isService) baseName = target.replaceAll('Service', '');
    if (isProvider) baseName = target.replaceAll('Provider', '');
    if (isMockProvider) baseName = target.replaceAll('MockProvider', '');
    if (isRepository) baseName = target.replaceAll('Repository', '');
    if (isDataSource) baseName = target.replaceAll('DataSource', '');
    if (isMockDataSource) baseName = target.replaceAll('MockDataSource', '');

    // Inferred domain if not provided
    String? effectiveDomain = domain;
    effectiveDomain ??= _inferDomain(baseName, outputDir);

    final config = GeneratorConfig(
      name: baseName,
      outputDir: outputDir,
      domain: effectiveDomain,
      generateDi: true,
      generateUseCase: isUseCase,
      generateService: isService,
      generateData:
          isProvider ||
          isMockProvider ||
          isRepository ||
          isDataSource ||
          isMockDataSource,
      generateDataSource: isDataSource || isMockDataSource,
      generateRepository: isRepository,
      useMockInDi: isMockProvider || isMockDataSource,
      service: isService || isProvider || isMockProvider ? baseName : null,
      repo: isRepository || isDataSource || isMockDataSource ? baseName : null,
      dryRun: dryRun,
      force: force,
      verbose: verbose,
    );

    return await plugin.generate(config);
  }

  String? _inferDomain(String baseName, String outputDir) {
    final baseSnake = StringUtils.camelToSnake(baseName);

    // Check in domain/usecases
    final usecasesDir = Directory(path.join(outputDir, 'domain', 'usecases'));
    if (usecasesDir.existsSync()) {
      for (final dir in usecasesDir.listSync().whereType<Directory>()) {
        if (File(
          path.join(dir.path, '${baseSnake}_usecase.dart'),
        ).existsSync()) {
          return path.basename(dir.path);
        }
      }
    }

    // Check in domain/services. A service interface may be written under
    // its full name (e.g. `onboarding_provider.dart` for a `Provider`-
    // suffixed interface), so probe the bare name too.
    final servicesDir = Directory(path.join(outputDir, 'domain', 'services'));
    if (servicesDir.existsSync()) {
      for (final dir in servicesDir.listSync().whereType<Directory>()) {
        for (final candidate in [
          '${baseSnake}_service.dart',
          '$baseSnake.dart',
          '${baseSnake}_provider.dart',
        ]) {
          if (File(path.join(dir.path, candidate)).existsSync()) {
            return path.basename(dir.path);
          }
        }
      }
    }

    // Fallback to the base name in snake_case as domain
    return baseSnake;
  }
}
