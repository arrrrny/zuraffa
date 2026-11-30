import 'dart:async';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../core/plugin_system/capability.dart';
import '../core/verdict_envelope.dart';
import '../models/generated_file.dart';
import '../plugins/mock/capabilities/certify_mock_capability.dart';
import '../plugins/mock/capabilities/create_mock_capability.dart';
import '../plugins/mock/capabilities/dependency_mock_capability.dart';
import '../plugins/mock/capabilities/explain_mock_capability.dart';
import '../plugins/mock/capabilities/json_mock_capability.dart';
import '../plugins/mock/mock_plugin.dart';
import '../plugins/mock/services/mock_certification.dart';
import 'base_plugin_command.dart';
import 'mock_verify_command.dart';
import '../cli/exit_protocol.dart';

class MockCommand extends PluginCommand {
  @override
  final MockPlugin plugin;

  /// `JsonMockCommand` is registered manually below; the auto-registered
  /// `CapabilityCommand` for `JsonMockCapability` (same `json` name) must be
  /// skipped, or the duplicate registration would leave `JsonMockCommand`
  /// unparented and crash `mock json --help` (issue #761). `create` is
  /// manual since issue #970: its `--json` is the OUTPUT envelope flag, not
  /// CapabilityCommand's input-JSON option. Same for `DependencyMockCommand`
  /// (issue #960) and `CertifyMockCommand` (spec 1001) — both own CLI exit
  /// codes. `verify` (spec 1121) and `explain` (spec 1121) are manual for
  /// the same reason: MockVerifyCommand owns its exit-code contract, and
  /// MockExplainCommand wraps MockExplainCapability's run() contract.
  @override
  Set<String> get manualSubcommandNames => {
    'create',
    'json',
    'dependency',
    'certify',
    'verify',
    'explain',
  };

  MockCommand(this.plugin) : super(plugin) {
    addSubcommand(CreateMockCommand(plugin));
    addSubcommand(DataMockCommand(plugin));
    addSubcommand(JsonMockCommand(plugin));
    addSubcommand(DependencyMockCommand(plugin));
    addSubcommand(CertifyMockCommand(plugin));
    addSubcommand(MockVerifyCommand(plugin));
    addSubcommand(MockExplainCommand(plugin));
    // SPEC 917 / #876 sweep: the parent-level generator flags
    // (--data-only/--json/--service/--domain/--params/--returns) were
    // parsed and advertised but NEVER read — run() is dispatch-only (the
    // live surfaces are the manual subcommands above and the capability
    // schema). Silent parent options are the #876 "flags that lie" family;
    // `zfa manifest --verify` certifies the parent surface (spec #979).
  }

  @override
  String get name => 'mock';

  @override
  String get description => 'Generate Mocks';

  @override
  Future<void> run() async {
    final command = argResults?.command;
    if (command != null) {
      return super.run();
    }

    // Bug #856: the positional grammar this command's usage strings
    // advertised (`zfa mock <EntityName>`) is unreachable through the CLI —
    // package:args rejects a bare entity name as a subcommand attempt
    // before run() ever executes. The subcommand grammar is the only live
    // contract (`zfa manifest`): `zfa mock create|data|json|inject`.
    reportSubcommandUsage();
  }
}

/// `zfa mock create <EntityName>` (issue #970): a manual command (not the
/// auto-registered `CapabilityCommand`) because the A+ contract needs
/// `--json` to be the OUTPUT envelope flag —
/// `{files[], actions, fixturesDir, certification, schema:1}` — instead of
/// CapabilityCommand's input-JSON option. Generation itself is unchanged
/// (CreateMockCapability); only the contract around it moved.
class CreateMockCommand extends Command<void> {
  final MockPlugin plugin;

  CreateMockCommand(this.plugin) {
    argParser.addOption(
      'name',
      help: 'Entity name (alternative to the positional argument)',
    );
    argParser.addMultiOption(
      'methods',
      help:
          'Methods for the mock datasource '
          '(get,update,toggle,create,delete,list,watch,watchList,getList). '
          'Defaults to get,update,toggle in entity mode; none in service '
          'mode (conforms to the service interface).',
    );
    argParser.addFlag(
      'data-only',
      negatable: false,
      help: 'Generate only mock data (fixtures)',
    );
    argParser.addOption(
      'fixtures-dir',
      help:
          'Commit per-entity fixture data under this directory and '
          're-certify it through the #832 fixture registry (spec 893)',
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
      'overwrite-interface',
      negatable: false,
      help:
          'With --force, allow overwriting a hand-authored '
          '<Entity>DataSource interface (otherwise refused, naming the '
          'members that would be lost — issue #1952)',
    );
    argParser.addFlag(
      'overwrite-bodies',
      negatable: false,
      help:
          'With --force, allow discarding hand-authored '
          '<Entity>MockDataSource bodies (otherwise refused, naming the '
          'members whose bodies would be replaced with generated stubs — '
          'issue #2012)',
    );
    argParser.addFlag(
      'verbose',
      abbr: 'v',
      negatable: false,
      help: 'Enable detailed logging',
    );
    argParser.addOption('service', help: 'Service name for mock provider');
    argParser.addOption('domain', help: 'Domain folder for the mock provider');
    argParser.addOption('params', help: 'Parameter type for mock methods');
    argParser.addOption('returns', help: 'Return type for mock methods');
    // SPEC 917 / #904: the capability inputSchema declares `seed` — the
    // CLI must accept what the manifest advertises (deterministic,
    // replayable generation, spec 1001).
    argParser.addOption(
      'seed',
      help:
          'Deterministic generation seed (spec 1001): the same seed '
          'reproduces byte-identical mocks (replayable generation)',
    );
    argParser.addFlag(
      'json',
      negatable: false,
      help:
          'Machine output: print the generation envelope '
          '{files[], actions, fixturesDir, certification, schema:1} as the '
          'only stdout document (diagnostics go to stderr)',
    );
    argParser.addFlag(
      'certify',
      negatable: false,
      help:
          'After generation, verify the emitted mocks conform to their '
          'interface (scoped dart analyze); drift exits 1 with a '
          '`--> fix:` line naming the missing/incorrect members',
    );
    argParser.addFlag(
      'fail',
      negatable: false,
      help:
          'Mock failure preset (spec 1110): additionally emit a '
          '<Entity>FailingMockProvider — a throwing double whose every '
          'method throws the sealed failure type — for failure-path '
          'behaviors (the framework twin of the pilot hand-rolled '
          '_FailingAuthService)',
    );
  }

  @override
  String get name => 'create';

  @override
  String get description => 'Create a Mock';

  @override
  Future<void> run() async {
    final results = argResults;
    if (results == null) {
      print('❌ Usage: zfa mock create <EntityName> [options]');
      exitCode = ExitProtocol.usage;
      return;
    }
    final entityName = results.rest.isNotEmpty
        ? results.rest.first
        : results['name'] as String?;
    if (entityName == null || entityName.isEmpty) {
      print('❌ Usage: zfa mock create <EntityName> [options]');
      // Published-exitCode pattern (issue #767/#970): never a bare exit().
      exitCode = ExitProtocol.usage;
      return;
    }

    final dataOnly = results['data-only'] == true;
    final dryRun = results['dry-run'] == true;
    final verbose = results['verbose'] == true;
    final service = results['service'] as String?;
    final domain = results['domain'] as String?;
    final rawMethods = (results['methods'] as List?)?.cast<String>();
    // Mirror CreateMockCapability's semantic default (issue #770/#1027):
    // entity mode defaults to the canonical CRUD set; service mode
    // conforms to the declared interface instead.
    final methods = (rawMethods == null || rawMethods.isEmpty)
        ? (service != null
              ? const <String>[]
              : const ['get', 'update', 'toggle'])
        : rawMethods;

    final capability =
        plugin.capabilities.firstWhere((c) => c is CreateMockCapability)
            as CreateMockCapability;

    final args = <String, dynamic>{
      'name': entityName,
      if (rawMethods != null && rawMethods.isNotEmpty) 'methods': methods,
      'dataOnly': dataOnly,
      'fixturesDir': ?results['fixtures-dir'],
      'dryRun': dryRun,
      'force': results['force'] == true,
      // Issue #1952: forwarded to the capability — the explicit opt-in that
      // lets a force run overwrite a hand-authored datasource interface.
      'overwriteInterface': results['overwrite-interface'] == true,
      // Issue #2012: forwarded to the capability — the explicit opt-in that
      // lets a force run discard hand-authored mock datasource bodies.
      'overwriteBodies': results['overwrite-bodies'] == true,
      'verbose': verbose,
      'service': ?service,
      'domain': ?domain,
      'params': ?results['params'],
      'returns': ?results['returns'],
      // SPEC 917 / #904: --seed is accepted at the CLI and forwarded
      // (CreateMockCapability: integer seed, replayable generation).
      if (results['seed'] != null)
        'seed': int.tryParse(results['seed'] as String),
      // Spec 1110: the --fail preset flows into the generation chain.
      'fail': results['fail'] == true,
      // Spec 1001 / 1110: --certify routes into CreateMockCapability's
      // sandbox certification (the contract test + mock-cert.<Entity>.json
      // receipt) — the receipt the engine cert-gate requires. The manual
      // command must forward the flag explicitly: the auto-registered
      // CapabilityCommand (issue #970 bypass) never runs here.
      'certify': results['certify'] == true,
    };

    await _runMockGeneration(
      commandLine: 'zfa mock create $entityName',
      entity: entityName,
      capabilityName: 'create',
      execute: () => capability.execute(args),
      jsonMode: results['json'] == true,
      verbose: verbose,
      dryRun: dryRun,
      dataOnly: dataOnly,
      service: service,
      domain: domain,
      methods: methods,
      certify: results['certify'] == true,
    );
  }
}

class DataMockCommand extends Command<void> {
  final MockPlugin plugin;

  DataMockCommand(this.plugin) {
    argParser.addOption(
      'output',
      abbr: 'o',
      help: 'Output directory for generated files',
      defaultsTo: 'lib/src',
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
      'json',
      negatable: false,
      help:
          'Machine output: print the generation envelope '
          '{files[], actions, fixturesDir, certification, schema:1} as the '
          'only stdout document (diagnostics go to stderr)',
    );
  }

  @override
  String get name => 'data';

  @override
  String get description => 'Generate only mock data (fixtures) for an entity';

  @override
  Future<void> run() async {
    final results = argResults;
    if (results == null || results.rest.isEmpty) {
      print('❌ Usage: zfa mock data <EntityName> [options]');
      exitCode = ExitProtocol.usage;
      return;
    }

    final entityName = results.rest.first;
    final capability =
        plugin.capabilities.firstWhere((c) => c is CreateMockCapability)
            as CreateMockCapability;

    await _runMockGeneration(
      commandLine: 'zfa mock data $entityName',
      entity: entityName,
      capabilityName: 'create',
      execute: () => capability.execute({
        'name': entityName,
        'dataOnly': true,
        'dryRun': results['dry-run'] == true,
        'force': results['force'] == true,
        'verbose': results['verbose'] == true,
        'outputDir': results['output'] ?? 'lib/src',
      }),
      jsonMode: results['json'] == true,
      verbose: results['verbose'] == true,
      dryRun: results['dry-run'] == true,
      dataOnly: true,
    );
  }
}

class JsonMockCommand extends Command<void> {
  final MockPlugin plugin;

  JsonMockCommand(this.plugin) {
    argParser.addOption(
      'name',
      help: 'Entity name (alternative to the positional argument)',
    );
    argParser.addOption(
      'domain',
      abbr: 'd',
      help: 'Domain folder for grouping JSON files',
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
      help: 'Overwrite existing JSON files',
    );
    argParser.addFlag(
      'verbose',
      abbr: 'v',
      negatable: false,
      help: 'Enable detailed logging',
    );
    argParser.addFlag(
      'json',
      negatable: false,
      help:
          'Machine output: print the generation envelope '
          '{files[], actions, fixturesDir, certification, schema:1} as the '
          'only stdout document (diagnostics go to stderr)',
    );
  }

  @override
  String get name => 'json';

  @override
  String get description =>
      'Generate JSON mock data with fromJson-based Dart helpers';

  @override
  Future<void> run() async {
    final results = argResults;
    if (results == null || (results.rest.isEmpty && results['name'] == null)) {
      print('❌ Usage: zfa mock json <EntityName> [options]');
      // Issue #970 (T001, same bug class as #767): a bare exit(ExitProtocol.usage) here
      // killed the ENTIRE host process — fatal for in-process hosts (MCP
      // server, embedded runner, dart test). Publish the usage-error code
      // and return; the host observes it through dart:io exitCode.
      exitCode = ExitProtocol.usage;
      return;
    }

    final entityName = results.rest.isNotEmpty
        ? results.rest.first
        : results['name'] as String;
    final capability =
        plugin.capabilities.firstWhere((c) => c is JsonMockCapability)
            as JsonMockCapability;

    await _runMockGeneration(
      commandLine: 'zfa mock json $entityName',
      entity: entityName,
      capabilityName: 'json',
      execute: () => capability.execute({
        'name': entityName,
        'domain': results['domain'],
        'outputDir': 'lib/src',
        'dryRun': results['dry-run'] == true,
        'force': results['force'] == true,
        'verbose': results['verbose'] == true,
      }),
      jsonMode: results['json'] == true,
      verbose: results['verbose'] == true,
      dryRun: results['dry-run'] == true,
      jsonMock: true,
      domain: results['domain'] as String?,
    );
  }
}

/// `zfa mock certify <Name>` (spec 1001, issue #1001): re-proves the
/// mock's contract live and registers it in the #832 registry entry.
/// The capability owns exit codes + the machine summary line.
class CertifyMockCommand extends Command<void> {
  final MockPlugin plugin;

  CertifyMockCommand(this.plugin) {
    // SPEC 917 / #904: the capability inputSchema declares `name` as a
    // required property — a manifest-driven client sends `--name <value>`
    // and the CLI must accept it (the positional keeps precedence).
    argParser.addOption(
      'name',
      help: 'Entity name (alternative to the positional argument)',
    );
    argParser.addOption(
      'feature',
      help:
          'Feature directory under specs/ (defaults to the pinned '
          '.specify/feature.json)',
    );
    argParser.addOption(
      'project',
      help:
          'Project root containing specs/ (defaults to the current '
          'working directory)',
    );
    argParser.addOption(
      'fixtures-dir',
      help:
          'Explicit fixtures directory for the #832 registry entry '
          '(default: specs/<feature>/tdd/fixtures)',
    );
    argParser.addFlag(
      'force',
      abbr: 'f',
      negatable: false,
      help: 'Overwrite existing artifacts',
    );
    argParser.addFlag(
      'verbose',
      abbr: 'v',
      negatable: false,
      help: 'Enable detailed logging',
    );
    argParser.addOption(
      'service',
      help: 'Service name for mock provider (service mode)',
    );
    argParser.addOption(
      'domain',
      help: 'Domain folder for the mock provider (service mode)',
    );
  }

  @override
  String get name => 'certify';

  @override
  String get description =>
      'Re-certify a mock live (contract test in a sandbox) and add it '
      'to the #832 registry entry (spec 1001)';

  @override
  Future<void> run() async {
    final results = argResults;
    // SPEC 917 / #904: --name is the manifest-driven spelling of the
    // positional EntityName (positional keeps precedence, issue #771).
    final flaggedName = results?['name'] as String?;
    if (results == null ||
        (results.rest.isEmpty &&
            (flaggedName == null || flaggedName.isEmpty))) {
      print(
        '❌ Usage: zfa mock certify <EntityName> [--feature <f>] '
        '[--project <dir>] [--fixtures-dir <dir>]',
      );
      exitCode = CertifyMockCapability.exitUsage;
      return;
    }
    final argv = <String>[
      if (results.rest.isNotEmpty) results.rest.first else flaggedName!,
      if (results['feature'] != null) ...['--feature', results['feature']!],
      if (results['project'] != null) ...['--project', results['project']!],
      if (results['fixtures-dir'] != null) ...[
        '--fixtures-dir',
        results['fixtures-dir']!,
      ],
      if (results['force'] == true) '--force',
      if (results['verbose'] == true) '--verbose',
      if (results['service'] != null) ...['--service', results['service']!],
      if (results['domain'] != null) ...['--domain', results['domain']!],
    ];
    final capability = CertifyMockCapability(plugin);
    exitCode = await capability.run(argv);
  }
}

/// `zfa mock explain <Entity>` (spec 1121, issue #1121 order 3): the
/// fleshed-out explanation of the entity's mock — method coverage, skipped
/// members, per-method certification status, and the #1034
/// `MockData.forMethod` selector bindings. The capability owns exit codes;
/// this wrapper is the CLI grammar.
class MockExplainCommand extends Command<void> {
  final MockPlugin plugin;

  MockExplainCommand(this.plugin) {
    // SPEC 917 / #904: the capability inputSchema declares `name` as a
    // required property — a manifest-driven client sends `--name <value>`
    // and the CLI must accept it (the positional keeps precedence).
    argParser.addOption(
      'name',
      help: 'Entity name (alternative to the positional argument)',
    );
    argParser.addOption(
      'project',
      help:
          'Project root containing lib/src (defaults to the current '
          'working directory)',
    );
    argParser.addFlag(
      'verbose',
      abbr: 'v',
      negatable: false,
      help: 'Enable detailed logging',
    );
    argParser.addFlag(
      'json',
      negatable: false,
      help:
          'Emit the canonical ${VerdictEnvelope.canonicalSchema} envelope '
          'whose details.explain carries the structured report '
          '(issue #1105)',
    );
  }

  @override
  String get name => 'explain';

  @override
  String get description =>
      'Explain a mock: coverage, skipped members, per-method certification '
      'status, fixture-selector bindings (spec 1121)';

  @override
  Future<void> run() async {
    final results = argResults;
    // SPEC 917 / #904: --name is the manifest-driven spelling of the
    // positional EntityName (positional keeps precedence, issue #771).
    final flaggedName = results?['name'] as String?;
    if (results == null ||
        (results.rest.isEmpty &&
            (flaggedName == null || flaggedName.isEmpty))) {
      final fix = ExitProtocol.fixLine(
        're-run with the entity whose mock is explained — '
        '`zfa mock explain <Entity>` (after `zfa mock create <Entity>`)',
      );
      if (results?['json'] == true) {
        stderr.writeln('❌ Usage: zfa mock explain <Entity> [--json]');
        stderr.writeln(fix);
      } else {
        print('❌ Usage: zfa mock explain <Entity> [--json] [--project <dir>]');
        print(fix);
      }
      exitCode = ExitProtocol.usage;
      return;
    }
    final argv = <String>[
      if (results.rest.isNotEmpty) results.rest.first else flaggedName!,
      if (results['project'] != null) ...['--project', results['project']!],
      if (results['json'] == true) '--json',
      if (results['verbose'] == true) '--verbose',
    ];
    final capability = MockExplainCapability();
    exitCode = await capability.run(argv);
  }
}

/// `zfa mock dependency <Name>` (issue #960): the certified mock for a
/// declared External Dependencies & Contracts row. The capability owns
/// exit codes + the machine summary line.
class DependencyMockCommand extends Command<void> {
  final MockPlugin plugin;

  DependencyMockCommand(this.plugin) {
    // SPEC 917 / #904: the capability inputSchema declares `name` as a
    // required property — a manifest-driven client sends `--name <value>`
    // and the CLI must accept it (the positional keeps precedence).
    argParser.addOption(
      'name',
      help: 'Entity name (alternative to the positional argument)',
    );
    argParser.addOption(
      'feature',
      help:
          'Feature directory under specs/ (defaults to the pinned '
          '.specify/feature.json)',
    );
    argParser.addOption(
      'project',
      help:
          'Project root containing specs/ (defaults to the current '
          'working directory)',
    );
    argParser.addFlag(
      'force',
      abbr: 'f',
      negatable: false,
      help: 'Overwrite existing artifacts',
    );
  }

  @override
  String get name => 'dependency';

  @override
  String get description =>
      'Generate the certified mock for a declared dependency row '
      '(issue #960)';

  @override
  Future<void> run() async {
    final results = argResults;
    // SPEC 917 / #904: --name is the manifest-driven spelling of the
    // positional EntityName (positional keeps precedence, issue #771).
    final flaggedName = results?['name'] as String?;
    if (results == null ||
        (results.rest.isEmpty &&
            (flaggedName == null || flaggedName.isEmpty))) {
      print(
        '❌ Usage: zfa mock dependency <Name> [--feature <f>] '
        '[--project <dir>] [--force]',
      );
      exitCode = DependencyMockCapability.exitUndeclared;
      return;
    }
    final argv = <String>[
      if (results.rest.isNotEmpty) results.rest.first else flaggedName!,
      if (results['feature'] != null) ...['--feature', results['feature']!],
      if (results['project'] != null) ...['--project', results['project']!],
      if (results['force'] == true) '--force',
    ];
    final capability = DependencyMockCapability(plugin);
    exitCode = await capability.run(argv);
  }
}

// ---------------------------------------------------------------------------
// Shared generation contract (issue #970 T002/T003)
// ---------------------------------------------------------------------------

/// Runs one mock generation (create/data/json) through the shared
/// contract: capability execution, the certification record, the receipt,
/// and either the `--json` machine envelope (stdout = exactly one JSON
/// document, diagnostics on stderr) or the human summary.
///
/// Refusal semantics (issue #769 parity): an execution failure or a run
/// that emits ZERO files refuses with exit 1 — never a lying exit 0.
Future<void> _runMockGeneration({
  required String commandLine,
  required String entity,
  required Future<ExecutionResult> Function() execute,
  required bool jsonMode,
  required bool verbose,
  required bool dryRun,
  bool dataOnly = false,
  bool jsonMock = false,
  String? service,
  String? domain,
  List<String> methods = const [],
  bool certify = false,
  String capabilityName = 'create',
}) async {
  final projectRoot = Directory.current.path;

  // `--json` output mode: route EVERY diagnostic print (generator skip
  // notes, warnings, failure lines) to stderr so stdout stays exactly one
  // machine-readable document. The envelope itself is printed after the
  // zone ends.
  Future<ExecutionResult> run() =>
      jsonMode ? _withDiagnosticsOnStderr(execute) : execute();

  final ExecutionResult result;
  try {
    result = await run();
  } catch (e, stack) {
    _emit(jsonMode, '❌ Error: $e');
    if (verbose) {
      _emit(jsonMode, '\nStack trace:\n$stack');
    }
    exitCode = 1;
    return;
  }

  // Issue #1927: a certification failure (result.success == false but files
  // were still emitted) must still produce the --json envelope on the
  // failure path instead of returning with no stdout document. Track the
  // failure and keep going when artifacts exist; only a zero-file run
  // refuses without an envelope (issue #769 / A2b).
  final generationFailed = !result.success;
  if (generationFailed) {
    _emit(jsonMode, '❌ Error: ${result.message}');
  }

  final files = result.data?['generatedFiles'] as List<GeneratedFile>? ?? [];

  if (files.isEmpty) {
    // Issue #769: zero files means the request produced nothing — a
    // refusal, not a success.
    _emit(
      jsonMode,
      '⚠️ No files were generated (nothing changed). If the generator '
      'printed a skip note above, re-run inside a project that satisfies '
      'its guard; otherwise re-run with --verbose to inspect the resolved '
      'arguments.',
    );
    exitCode = 1;
    return;
  }

  // The mock certification (issue #970 T003): computed from the FINAL
  // on-disk bytes — a dry run certifies nothing.
  MockCertification? certification;
  String? receiptPath;
  // Issue #1539 (PR #1616 review finding 1): the machine envelope must
  // disclose the unverified compiler verdict too — a `--json` consumer
  // cannot otherwise tell "the compiler verdict was obtained" from "the
  // compiler never ran", the exact silent-pass shape this fix exists to
  // prevent. Null unless the crash path left the certification standing.
  String? analyzeUnverified;
  if (!dryRun) {
    try {
      certification = await MockCertificationService.certify(
        entity: entity,
        outputDir: 'lib/src',
        files: files,
        projectRoot: projectRoot,
        dataOnly: dataOnly,
        jsonMode: jsonMock,
        service: service,
        domain: domain,
        methods: methods,
        commandLabel: 'zfa mock create',
      );
    } on StateError catch (e) {
      // Issue #1894: an absent declared interface (or mock) is a refusal,
      // not a vacuous green — surface it and stop, no receipt written.
      _emit(jsonMode, e.message);
      exitCode = 1;
      return;
    }
    // Issue #2010: on the --certify path the receipt is written only
    // after the gate passes — a failed gate must not leave a persisted
    // receipt that claims conformance. Without --certify no gate runs,
    // so the structural best-effort receipt keeps its write here; the
    // enclosing !dryRun block is the only dry-run guard it needs.
    if (!certify) {
      try {
        receiptPath = await MockCertificationService.writeReceipt(
          projectRoot: projectRoot,
          entity: entity,
          commandLine: commandLine,
          certification: certification,
          files: files,
          capabilityName: capabilityName,
          methodset: methods,
        );
      } catch (e, st) {
        st.toString();

        // Best-effort (issue #807 convention): the artifacts already exist,
        // so a receipt failure degrades to a warning instead of failing the
        // run.
        _emit(jsonMode, '⚠️  Mock-certification receipt not written: $e');
      }
    }
  }

  // The --certify gate (issue #970 T004): structural conformance + scoped
  // dart analyze over the emitted mock files; drift → exit 1 with fix
  // lines naming the missing/incorrect members.
  //
  // Issue #2010: the gate verdict owns the run — a failure is the single
  // signal (no success banner, no certification tail, no persisted
  // receipt, no pass envelope), so the receipt is written only on the
  // pass branch below.
  var gateFailed = false;
  if (certify && certification != null) {
    final report = await MockCertifier().gate(
      certification: certification,
      projectRoot: projectRoot,
    );
    if (!report.passed) {
      gateFailed = true;
      _emit(
        jsonMode,
        '❌ mock certification: $entity does not conform to '
        '${certification.interfaceClass ?? 'its contract'}',
      );
      for (final fix in report.fixLines) {
        _emit(jsonMode, fix);
      }
      exitCode = 1;
    } else {
      if (!dryRun) {
        try {
          receiptPath = await MockCertificationService.writeReceipt(
            projectRoot: projectRoot,
            entity: entity,
            commandLine: commandLine,
            certification: certification,
            files: files,
            capabilityName: capabilityName,
            methodset: methods,
          );
        } catch (e, st) {
          st.toString();

          // Best-effort (issue #807 convention): the artifacts already
          // exist, so a receipt failure degrades to a warning instead of
          // failing the run.
          _emit(jsonMode, '⚠️  Mock-certification receipt not written: $e');
        }
      }
      // Issue #1539: a crashed analyze on BOTH passes (retried once)
      // leaves the structural certification standing — the exit must not
      // contradict the persisted (conforms) receipt. The unverified
      // compiler verdict is disclosed loudly, never a silent pass: on the
      // human path here, and in the `--json` envelope below.
      //
      // The wording comes from the shared formatter (PR #1616 review
      // finding 6) so `mock verify` cannot drift from it, and the receipt
      // clause reports the best-effort write's actual outcome (finding 4)
      // instead of asserting a receipt that was never persisted.
      analyzeUnverified = report.analyzeUnverified;
      if (analyzeUnverified != null) {
        for (final line in analyzeUnverifiedNotice(
          entity: entity,
          registryId: certification.registryId,
          crashOutput: analyzeUnverified,
          subject: 'mock certification: $entity — ',
          hasReceipt: true,
          receiptWritten: receiptPath != null,
        )) {
          _emit(jsonMode, line);
        }
      }
      _emit(
        jsonMode,
        '✅ mock certification: $entity conforms to '
        '${certification.interfaceClass ?? 'its contract'} '
        '(${certification.registryId})',
      );
    }
  }

  // Issue #2010: the gate verdict is part of the failure contract — a
  // failed gate is a failed run even when the structural conformance
  // stands, so the `--json` envelope can never report `verdict: pass`
  // for a gate the run just failed.
  final conformanceFailed =
      generationFailed ||
      gateFailed ||
      (certification != null && !certification.conformance);
  if (conformanceFailed) {
    exitCode = 1;
  }
  if (jsonMode) {
    VerdictEnvelope.emit(
      _buildEnvelope(
        commandLine: commandLine,
        entity: entity,
        files: files,
        fixturesDir: _fixturesDirFor(files, jsonMock: jsonMock),
        certification: certification?.withReceipt(receiptPath),
        receiptPath: receiptPath,
        analyzeUnverified: analyzeUnverified,
        conformanceFailed: conformanceFailed,
      ),
    );
    return;
  }

  // Human output (unchanged shape: the summary the CLI always printed).
  final created = files.where((f) => f.action == 'created').toList();
  final overwritten = files.where((f) => f.action == 'overwritten').toList();
  final updated = files.where((f) => f.action == 'updated').toList();
  final skipped = files.where((f) => f.action == 'skipped').toList();
  final deleted = files.where((f) => f.action == 'deleted').toList();

  // Issue #2010 (and the #2014 review finding): ANY failed run has a
  // single failure signal — the success banner must not print after a
  // failed gate, a generation failure (#1927), or a structural DRIFT,
  // all of which fold into `conformanceFailed` (and into `verdict:
  // fail` in the envelope above).
  if (!conformanceFailed &&
      (created.isNotEmpty ||
          overwritten.isNotEmpty ||
          updated.isNotEmpty ||
          deleted.isNotEmpty)) {
    print('✅ Success! Created/Modified:');
    for (final file in created) {
      print('  ✨ ${file.path}');
    }
    for (final file in overwritten) {
      print('  📝 ${file.path}');
    }
    for (final file in updated) {
      print('  📝 ${file.path}');
    }
    for (final file in deleted) {
      print('  🗑 ${file.path}');
    }
  }
  if (skipped.isNotEmpty) {
    print('\n⏭ Skipped (use --force to overwrite):');
    for (final file in skipped) {
      print('  ${file.path}');
    }
  }
  if (certification != null && !gateFailed) {
    print(
      '📜 mock-certification: ${certification.registryId} '
      '(${certification.conformance ? 'conforms' : 'DRIFT'})'
      '${receiptPath == null ? '' : ' → $receiptPath'}',
    );
  }
}

/// The `--json` envelope (issue #970 order 2; SPEC 1105 canonical shape):
/// the mock surface (files[], actions, fixturesDir, certification) lives
/// in the canonical envelope's `details` map.
///
/// [analyzeUnverified] is the issue #1539 crash output when the scoped
/// analyze never produced a compiler verdict; it is emitted next to the
/// certification so a machine consumer can tell a compiler-verified mock
/// from one certified on structure alone (PR #1616 review finding 1).
VerdictEnvelope _buildEnvelope({
  required String commandLine,
  required String entity,
  required List<GeneratedFile> files,
  required String? fixturesDir,
  required MockCertification? certification,
  required String? receiptPath,
  required String? analyzeUnverified,
  bool conformanceFailed = false,
}) {
  final actions = <String, int>{
    'created': 0,
    'overwritten': 0,
    'updated': 0,
    'skipped': 0,
    'deleted': 0,
  };
  for (final file in files) {
    final key = actions.containsKey(file.action) ? file.action : null;
    if (key != null) actions[key] = actions[key]! + 1;
  }
  return VerdictEnvelope(
    command: commandLine,
    verdict: conformanceFailed ? VerdictKind.fail : VerdictKind.pass,
    exitClass: conformanceFailed ? ExitProtocol.failure : ExitProtocol.success,
    subject: VerdictSubject(kind: 'mock', id: entity),
    artifacts: VerdictArtifacts(
      created: [
        for (final file in files)
          if (file.action == 'created') file.path,
      ],
      modified: [
        for (final file in files)
          if (file.action == 'overwritten' || file.action == 'updated')
            file.path,
      ],
      deleted: [
        for (final file in files)
          if (file.action == 'deleted') file.path,
      ],
    ),
    receipts: receiptPath == null ? null : [receiptPath],
    details: {
      'files': [
        for (final file in files)
          {'path': file.path, 'action': file.action, 'type': file.type},
      ],
      'actions': actions,
      'fixturesDir': fixturesDir,
      'certification': certification?.toEnvelopeJson(),
      // Issue #1539 (PR #1616 review finding 1): non-null only in the
      // double-crash shape, mirroring `mock verify --json`. Absent (not
      // null) in every other run so the published details key set for a
      // plain generation is unchanged.
      'analyzeUnverified': ?analyzeUnverified,
    },
  );
}

/// Where this run's mock fixtures landed: the directory of the first
/// emitted fixture (mock data for create/data, .mock.json for json).
String? _fixturesDirFor(List<GeneratedFile> files, {required bool jsonMock}) {
  final type = jsonMock ? 'mock_json' : 'mock_data';
  for (final file in files) {
    if (file.type == type && file.path.isNotEmpty) {
      return p.dirname(file.path).replaceAll('\\', '/');
    }
  }
  return jsonMock ? null : null;
}

/// Prints [line] to stdout (human mode) or stderr (`--json` mode).
void _emit(bool jsonMode, String line) {
  if (jsonMode) {
    stderr.writeln(line);
  } else {
    print(line);
  }
}

/// Runs [body] with every `print` routed to stderr, keeping stdout a
/// single machine document for `--json` consumers (issue #970 T002).
Future<T> _withDiagnosticsOnStderr<T>(Future<T> Function() body) {
  return runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => stderr.writeln(line),
    ),
  );
}
