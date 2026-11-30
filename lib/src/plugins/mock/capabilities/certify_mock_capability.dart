/// CertifyMockCapability (spec 1001, issue #1001): `zfa mock certify
/// <Entity>` — re-proves the mock's contract LIVE (auto-generated
/// contract test in a temp sandbox: the HOST's `analyze` + `test`
/// toolchain — `dart` by default, `flutter` on a Flutter host, #1600)
/// and adds the mock to the #832 certification registry entry.
///
/// The registry add is the live re-proof, never a copy of an old
/// receipt: `certifyMockInRegistry` commits the freshly-proven receipt
/// into the feature's `tdd/fixtures/` directory, re-writes the #832
/// manifest (the receipt is hashed into the world digest, `mocks:`
/// provenance records the entity), and appends the hash-chained
/// `kind: mock-cert` cycle-log evidence.
///
/// Refusals (errors-are-an-API, every one names the fix):
/// - missing positional entity name        → exit 1 (usage)
/// - no mock artifacts for the entity      → exit 2
/// - contract red in the sandbox           → exit 3
/// - no feature/fixtures dir resolvable    → exit 4
///
/// Exit 0 is overloaded by design (the spec-1110 precedent, #1600): it
/// means a proven + registered certification, OR a Flutter-shaped proof
/// whose environment cannot run (no usable Flutter SDK on PATH) — the
/// latter certifies and registers nothing and writes no receipt, so the
/// exit code alone cannot tell "certified" from "environment gap"; the
/// "cannot be certified" warning on stderr is the signal.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../utils/entity_analyzer.dart';
import '../../../core/project/project_root.dart';
import '../certification/mock_certification_sandbox.dart';
import '../certification/mock_certifier.dart';
import '../mock_plugin.dart';
import '../../../core/plugin_system/capability.dart';
import '../builders/simulation/fixture_certification.dart';

class CertifyMockCapability implements ZuraffaCapability {
  final MockPlugin plugin;

  CertifyMockCapability(this.plugin);

  @override
  String get name => 'certify_mock';

  @override
  String get description =>
      'Re-certify a mock live and register it in the #832 registry '
      '(spec 1001)';

  @override
  JsonSchema get inputSchema => {
    'type': 'object',
    'properties': {
      'name': {
        'type': 'string',
        'description': 'Entity whose mock is certified',
      },
      'feature': {
        'type': 'string',
        'description':
            'Feature directory under specs/ (resolved from '
            '.specify/feature.json when omitted)',
      },
      'project': {
        'type': 'string',
        'description': 'Project root (cwd when omitted)',
      },
      'fixtures-dir': {
        'type': 'string',
        'description':
            'Explicit fixtures directory for the #832 registry entry '
            '(default: specs/<feature>/tdd/fixtures)',
      },
      'force': {
        'type': 'boolean',
        'description': 'Overwrite existing artifacts',
        'default': false,
      },
      'service': {
        'type': 'string',
        'description': 'Service name for mock provider (service mode)',
      },
      'domain': {
        'type': 'string',
        'description': 'Domain folder for the mock provider (service mode)',
      },
    },
    'required': ['name'],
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

  /// Exit-code contract.
  static const exitUsage = 1;
  static const exitNoMock = 2;
  static const exitRed = 3;
  static const exitNoRegistry = 4;

  @override
  Future<EffectReport> plan(Map<String, dynamic> args) async {
    throw UnsupportedError(
      'zfa mock certify plans through run() — the CLI owns exit codes '
      'and the machine summary line (spec 1001).',
    );
  }

  @override
  Future<ExecutionResult> execute(Map<String, dynamic> args) async {
    throw UnsupportedError('use run() — the CLI owns exit codes');
  }

  /// The CLI entrypoint (`zfa mock certify <Entity>`): owns exit codes +
  /// the machine summary line. Returns the process exit code.
  Future<int> run(List<String> args) async {
    final name = args.isNotEmpty ? args.first : null;
    if (name == null || name.isEmpty) {
      stderr.writeln(
        'zfa mock certify: pass the entity whose mock is certified.\n'
        '--> fix: zfa mock certify <Entity> (after '
        '`zfa mock create <Entity> --certify`).',
      );
      return exitUsage;
    }
    final parsed = _parseArgs(args.skip(1).toList());
    final projectRoot = parsed.project != null && parsed.project!.isNotEmpty
        ? p.absolute(parsed.project!)
        : ProjectRoot.find(anchorDir: 'specs');

    // Issue #1887: an enum/fixture-only entity has no CRUD surface to
    // certify — the generator skipped it by design (#1037/#1747). Not a
    // refusal: report success with the reason, no receipt to write. The
    // check sits ABOVE the toolchain gate below (#1887 review): a
    // fixture-only entity has nothing to prove in ANY environment, so a
    // host without the Flutter SDK must not report it as an unresolved
    // proof. The predicate is shared with the mock lane's guards: an
    // enum, or (outside service mode, whose providers implement the
    // service interface) any type whose source declares no CRUD surface.
    final outputDir = p.join(projectRoot, 'lib', 'src');
    final fixtureOnly =
        EntityAnalyzer.isEnum(name, outputDir) ||
        (parsed.service == null &&
            EntityAnalyzer.lacksCrudSurface(name, outputDir) &&
            !EntityAnalyzer.hasDeclaredDataSourceInterface(name, outputDir));
    if (fixtureOnly) {
      stdout.writeln(
        'ℹ️  $name: mock data generated; no datasource surface to '
        'certify (issues #1037/#1747).',
      );
      return 0;
    }

    // 1. Live re-proof: extract the contract, render the test, run the
    //    sandbox, build the receipt. Issue #1600: the certifier is shaped
    //    by the HOST (a Flutter project's contract test imports the
    //    Flutter test framework and is proven with the Flutter toolchain).
    final certifier = MockCertifier.forProject(projectRoot);

    // Issue #1872 follow-up (environment-independence): an enum certifies
    // on its fixture surface alone and needs no Flutter toolchain.
    final isEnumEntity = EntityAnalyzer.isEnum(
      name,
      p.join(projectRoot, 'lib', 'src'),
    );

    // Issue #1600: a Flutter-shaped proof without the Flutter toolchain is
    // an unresolvable environment — not a red contract (the spec-1110
    // precedent). The un-certified state stays loud: no receipt is
    // written, so the engine cert-gate refuses the entity downstream.
    if (!isEnumEntity &&
        certifier.sandbox.flutterTest &&
        !MockCertificationSandbox.flutterOnPath()) {
      stderr.writeln(
        'zfa mock certify: the Flutter-shaped contract test cannot be '
        'certified — no flutter executable on PATH. No new '
        'mock-cert.$name.json receipt is written; this run does not '
        're-certify the mock.',
      );
      stderr.writeln(
        '--> fix: install the Flutter SDK (or run on a machine that has '
        'it), then re-run `zfa mock certify $name`.',
      );
      return 0;
    }
    final outcome = await certifier.certify(
      entityName: name,
      projectRoot: projectRoot,
      outputDir: outputDir,
      verbose: parsed.verbose,
      service: parsed.service,
      domain: parsed.domain,
    );

    // Issue #1898 (review): a re-generation of an EXISTING mock needs
    // `--force` — `zfa mock create` is create-if-absent without it, so a
    // hint that omitted the flag repeated the command that had just
    // refused. Both refusal hints below share this corrected command.
    final regenCmd = parsed.service == null
        ? 'zfa mock create $name --force --certify'
        : 'zfa mock create $name --service ${parsed.service} --force --certify';

    // Refusal BEFORE the sandbox ran: no mock artifacts / no interface
    // to pin — a different failure class than a red contract. Issue #1872:
    // an enum certifies on its fixture-only surface and carries no contract
    // test, so a present receipt is not a refusal.
    if (outcome.contractTestSource == null && outcome.receipt == null) {
      for (final line in outcome.logs) {
        stderr.writeln('zfa mock certify: $line');
      }
      stderr.writeln('--> fix: `$regenCmd` first, then certify.');
      return exitNoMock;
    }

    // 2. Commit the contract test into the project on BOTH outcomes. A
    //    red run removes any stale green receipt (see writeContractArtifacts)
    //    so the run-engine gate cannot keep reading an uncertified mock as
    //    certified; the contract test itself is always (re)written so the
    //    drift stays legible.
    final written = await certifier.writeContractArtifacts(
      entityName: name,
      projectRoot: projectRoot,
      outcome: outcome,
    );

    if (!outcome.certified) {
      for (final line in outcome.logs) {
        stderr.writeln('zfa mock certify: $line');
      }
      if (outcome.logs.isEmpty) {
        stderr.writeln(
          'zfa mock certify: the contract test for $name is red — '
          'unsatisfied: ${outcome.methodNames.join(', ')}',
        );
      }
      stderr.writeln(
        '--> fix: regenerate the mock + contract '
        '(`$regenCmd`), or restore the drifted interface, then re-run.',
      );
      return exitRed;
    }

    // 3. Register in the #832 fixture registry.
    final fixturesDir = await _resolveFixturesDir(
      projectRoot: projectRoot,
      feature: parsed.feature,
      fixturesDirFlag: parsed.fixturesDir,
    );
    if (fixturesDir == null) {
      stderr.writeln(
        'zfa mock certify: no fixtures directory resolved for the #832 '
        'registry entry — the certification is proven (receipt written '
        'to ${written.length} file(s)) but not registered.',
      );
      stderr.writeln(
        '--> fix: pass --fixtures-dir <dir>, or --feature <f> '
        '(specs/<f>/tdd/fixtures), or pin .specify/feature.json with '
        '`zfa tdd plan <feature>`.',
      );
      return exitNoRegistry;
    }
    if (!Directory(fixturesDir).existsSync()) {
      stderr.writeln(
        'zfa mock certify: fixtures directory does not exist: '
        '${p.relative(fixturesDir, from: projectRoot)}',
      );
      stderr.writeln(
        '--> fix: scaffold it first '
        '(`zfa mock create <Entity> --fixtures-dir <dir>` or '
        '`zfa simulate --scaffold`), then re-run.',
      );
      return exitNoRegistry;
    }

    try {
      await certifyMockInRegistry(
        fixturesDir: fixturesDir,
        entityName: name,
        receipt: outcome.receipt!.toJson(),
        commandLine: 'zfa mock certify $name',
        verbose: parsed.verbose,
      );
    } catch (e, st) {
      st.toString();

      stderr.writeln('zfa mock certify: registry re-certification failed — $e');
      return exitRed;
    }

    final receipt = outcome.receipt!;
    stdout.writeln(
      'mock-certify: entity=$name '
      'methods=${receipt.methods.length} '
      'satisfied=${receipt.methods.where((m) => m.value).length} '
      'feature=${parsed.feature ?? _pinnedFeature(projectRoot) ?? '-'} '
      'registered=true '
      'receipt=${p.relative(written.last.path, from: projectRoot)}',
    );
    return 0;
  }

  /// Resolve the #832 fixtures directory: explicit flag → feature →
  /// pinned `.specify/feature.json`. Null when unresolvable.
  Future<String?> _resolveFixturesDir({
    required String projectRoot,
    String? feature,
    String? fixturesDirFlag,
  }) async {
    if (fixturesDirFlag != null && fixturesDirFlag.isNotEmpty) {
      return p.absolute(fixturesDirFlag);
    }
    final featureName = feature ?? _pinnedFeature(projectRoot);
    if (featureName == null || featureName.isEmpty) return null;
    final dir = p.join(projectRoot, 'specs', featureName, 'tdd', 'fixtures');
    return dir;
  }

  static String? _pinnedFeature(String projectRoot) {
    final f = File(p.join(projectRoot, '.specify', 'feature.json'));
    if (!f.existsSync()) return null;
    try {
      final json = f.readAsStringSync();
      final m = RegExp(r'"feature_directory"\s*:\s*"([^"]+)"').firstMatch(json);
      return m?.group(1);
    } on FileSystemException {
      return null;
    }
  }
}

class _ParsedArgs {
  final String? feature;
  final String? project;
  final String? fixturesDir;
  final bool force;
  final bool verbose;
  final String? service;
  final String? domain;
  const _ParsedArgs({
    this.feature,
    this.project,
    this.fixturesDir,
    this.force = false,
    this.verbose = false,
    this.service,
    this.domain,
  });
}

_ParsedArgs _parseArgs(List<String> rest) {
  String? feature;
  String? project;
  String? fixturesDir;
  String? service;
  String? domain;
  var force = false;
  var verbose = false;
  for (var i = 0; i < rest.length; i++) {
    final a = rest[i];
    if (a == '--force') {
      force = true;
    } else if (a == '--verbose' || a == '-v') {
      verbose = true;
    } else if (a == '--feature' && i + 1 < rest.length) {
      feature = rest[++i];
    } else if (a == '--project' && i + 1 < rest.length) {
      project = rest[++i];
    } else if (a == '--fixtures-dir' && i + 1 < rest.length) {
      fixturesDir = rest[++i];
    } else if (a == '--service' && i + 1 < rest.length) {
      service = rest[++i];
    } else if (a == '--domain' && i + 1 < rest.length) {
      domain = rest[++i];
    }
  }
  return _ParsedArgs(
    feature: feature,
    project: project,
    fixturesDir: fixturesDir,
    force: force,
    verbose: verbose,
    service: service,
    domain: domain,
  );
}
