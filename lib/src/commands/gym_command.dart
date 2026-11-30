import 'dart:io';

import 'package:args/args.dart';

import '../core/plugin_system/capability_invocation_wrapper.dart';
import '../models/generator_config.dart';
import '../models/generated_file.dart';
import '../models/generator_result.dart';
import 'base_plugin_command.dart';
import '../plugins/gym/gym_plugin.dart';
import '../plugins/gym/capabilities/create_gym_capability.dart';

/// CLI command that generates GYM artifacts for existing entities/features.
///
/// Mirrors [TestCommand]: analyzes an existing usecase file (if present) to
/// infer dependencies, then delegates to [GymPlugin.generate] to emit the
/// `gym/` artifact (warmup reps + graded exercise + gym.yaml).
class GymCommand extends PluginCommand {
  @override
  final GymPlugin plugin;

  /// Creates a command bound to the provided [plugin].
  GymCommand(this.plugin) : super(plugin) {
    argParser.addOption(
      'domain',
      abbr: 'd',
      help: 'Domain folder for the gym target',
      defaultsTo: 'general',
    );
  }

  @override
  /// Command identifier used by the CLI registry.
  String get name => 'gym';

  @override
  /// Short description shown in help output.
  String get description => 'Generate Gym artifacts';

  /// Executes the command for the provided argument list.
  ///
  /// Returns a [GeneratorResult] instead of exiting when
  /// [exitOnCompletion] is false.
  Future<GeneratorResult> execute(
    List<String> args, {
    bool exitOnCompletion = true,
  }) async {
    if (args.isEmpty) {
      print('❌ Usage: zfa gym <Name> [options]');
      if (exitOnCompletion) exit(1);
      return GeneratorResult(
        name: 'error',
        success: false,
        files: [],
        errors: ['Missing arguments'],
        nextSteps: [],
      );
    }

    if (args[0] == '--help' || args[0] == '-h') {
      if (exitOnCompletion) exit(0);
      return GeneratorResult(
        name: 'help',
        success: true,
        files: [],
        errors: [],
        nextSteps: [],
      );
    }

    final entityName = args[0];
    if (entityName.startsWith('--')) {
      print('❌ Missing name');
      if (exitOnCompletion) exit(1);
      return GeneratorResult(
        name: 'error',
        success: false,
        files: [],
        errors: ['Missing name'],
        nextSteps: [],
      );
    }

    final ArgResults results;
    try {
      results = argParser.parse(args.skip(1).toList());
    } on FormatException catch (e) {
      print('❌ ${e.message}');
      if (exitOnCompletion) exit(1);
      return GeneratorResult(
        name: 'error',
        success: false,
        files: [],
        errors: [e.message],
        nextSteps: [],
      );
    }

    final domain = results['domain'] as String? ?? 'general';
    final output = results['output'] as String? ?? 'lib/src';
    final dryRun = results['dry-run'] == true;
    final force = results['force'] == true;
    final verbose = results['verbose'] == true;

    final analyzed = await plugin.buildConfigFromUseCase(
      entityName,
      output,
      domain,
      dryRun: dryRun,
      force: force,
      verbose: verbose,
    );
    final config =
        analyzed ??
        GeneratorConfig(
          name: entityName,
          domain: domain,
          generateGym: true,
          dryRun: dryRun,
          force: force,
          verbose: verbose,
          outputDir: output,
        );

    try {
      final files = await plugin.generate(config);
      return GeneratorResult(
        name: entityName,
        success: true,
        files: files,
        errors: [],
        nextSteps: [],
      );
    } catch (e, st) {
      st.toString();

      if (exitOnCompletion) exit(1);
      return GeneratorResult(
        name: entityName,
        success: false,
        files: [],
        errors: [e.toString()],
        nextSteps: [],
      );
    }
  }

  /// SPEC 917 / #876 sweep: run()'s programmatic positional path reads
  /// every parent-level flag listed below — they are LIVE, declared here so
  /// `zfa manifest --verify` certifies them instead of flagging them dead
  /// (spec #979).
  @override
  Set<String> get consumedParentFlags => const {'domain'};

  @override
  /// Runs the command using parsed CLI args.
  Future<void> run() async {
    if (argResults?.rest.isEmpty ?? true) {
      reportSubcommandUsage();
      return;
    }

    final entityName = argResults!.rest.first;
    final domain = (argResults?['domain'] as String?) ?? 'general';

    final capability =
        plugin.capabilities.firstWhere((c) => c is CreateGymCapability)
            as CreateGymCapability;

    // Issue #1138: route the standalone invocation through the
    // CapabilityInvocationWrapper so a successful run persists its
    // proof.v1 receipt (best-effort inside the wrapper).
    final wrapper = CapabilityInvocationWrapper(
      capability: capability,
      pluginId: plugin.id,
    );
    final result = await wrapper.execute({
      'name': entityName,
      'domain': domain,
      'dryRun': isDryRun,
      'force': isForce,
      'verbose': isVerbose,
      'outputDir': outputDir,
    });

    if (result.success) {
      final files =
          result.data?['generatedFiles'] as List<GeneratedFile>? ?? [];
      logSummary(files);
    } else {
      // Bug #1139 (exit-code sweep, #856 pattern): a failed generation is a
      // failure — the process must never exit 0 after printing an error.
      print('❌ Failed to generate gym: ${result.message ?? "unknown error"}');
      exitCode = 1;
    }
  }
}
