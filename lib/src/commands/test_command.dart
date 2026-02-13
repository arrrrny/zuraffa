import '../models/generator_config.dart';
import 'base_plugin_command.dart';
import '../plugins/test/test_plugin.dart';

class TestCommand extends PluginCommand {
  @override
  final TestPlugin plugin;

  TestCommand(this.plugin) : super(plugin) {
    argParser.addOption(
      'methods',
      abbr: 'm',
      help: 'Comma-separated list of methods (get,create,update,delete,list)',
      defaultsTo: 'get,list,create,update,delete',
    );
  }

  @override
  String get name => 'test';

  @override
  String get description => 'Generate Tests';

  @override
  Future<void> run() async {
    final entityName = argResults!.rest.first;
    final methods = (argResults!['methods'] as String).split(',');

    final config = GeneratorConfig(
      name: entityName,
      methods: methods,
      generateTest: true,
      dryRun: isDryRun,
      force: isForce,
      verbose: isVerbose,
      outputDir: outputDir,
    );

    final files = await plugin.generate(config);
    logSummary(files);
  }
}
