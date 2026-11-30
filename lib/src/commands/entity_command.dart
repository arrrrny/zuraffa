import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:zorphy/zorphy.dart';

import '../config/zfa_config.dart';
import '../core/plugin_system/capability_invocation_wrapper.dart';
import '../core/project/receipt_store.dart';
import '../utils/zorphy_annotations.dart';
import '../utils/entity_field_injector.dart';
import '../utils/entity_type_validator.dart';
import '../utils/entity_utils.dart';
import '../utils/framework_export_surface.dart';
import '../utils/flutter_symbols.dart';
import '../utils/string_utils.dart';
import '../version.dart';
import '../core/dependencies/builder_dependency_preflight.dart';
import '../core/dependencies/pubspec_auto_add.dart' show PubspecProcessRunner;
import '../core/format/format_runner.dart';
import '../core/policy/approval_gate.dart';
import '../plugins/cli/cli_plugin.dart';
import '../plugins/tdd/services/entity_lookup.dart';
import '../cli/exit_protocol.dart';

class EntityCommand {
  static const String fixedEntityOutput = ZfaConfig.fixedEntityOutput;

  /// [_parseArgs] records malformed dash-prefixed tokens (e.g. `-nn`) and an
  /// explicit `--rest` option under this sentinel key so [_rejectUnknownFlags]
  /// can report them. The null prefix cannot collide with a real flag name or
  /// the `rest` key used for bare positionals.
  static const String _invalidTokenKey = '\u0000invalid';

  /// Issue #1322: the `pub add --dev` spawner for the phase-0
  /// builder-dependency preflight. Injectable so tests stay hermetic (the
  /// doctor_checks.dart `ZfaProcessRunner` convention); null delegates to
  /// the default spawner.
  final PubspecProcessRunner? _pubRunner;

  /// Issue #1506: the pub-get-enforcing, scope-limited format runner.
  /// Injectable so tests can record the exact `dart format` invocation
  /// without spawning a formatter; null uses the default runner.
  final FormatRunner? _formatRunner;

  /// Project root every receipt/scaffold/gate path resolves against.
  /// Null (the CLI default) resolves `Directory.current` lazily at
  /// dispatch time — identical to the pre-#2221 behavior. Injectable so
  /// a test can point the whole command at a temp fixture without
  /// chdir-ing the process (Directory.current is process-global and the
  /// parallel test lane must not serialize around it).
  final String? _projectRoot;

  EntityCommand({
    PubspecProcessRunner? pubRunner,
    FormatRunner? formatRunner,
    String? projectRoot,
  }) : _pubRunner = pubRunner,
       _formatRunner = formatRunner,
       _projectRoot = projectRoot;

  /// The effective project root — the injected seam when set, the
  /// process cwd otherwise.
  String get _projectRootPath => _projectRoot ?? Directory.current.path;

  /// The entity output directory anchored at [_projectRootPath] —
  /// `fixedEntityOutput` is relative, and resolving it against the
  /// injected root keeps the path hermetic without a process chdir
  /// (#2221).
  String get _entityOutputDir => p.join(_projectRootPath, fixedEntityOutput);

  /// SPEC 917: whether this invocation owns the process (CLI mode) or is
  /// embedded (in-process dispatch / MCP), where a raw `exit()` would kill
  /// the host isolate mid-run. Set by [execute]; consulted by [_bail].
  bool _exitsOnCompletion = true;

  /// SPEC 917: terminate the command with [code] in BOTH modes — raw
  /// `exit(code)` when we own the process, an unwinding [_EntityBail]
  /// sentinel when embedded (the host runner reads `exitCode`).
  Never _bail(int code) {
    exitCode = code;
    if (_exitsOnCompletion) exit(code);
    throw _EntityBail(code);
  }

  Future<void> execute(
    List<String> args, {
    bool exitOnCompletion = true,
  }) async {
    _exitsOnCompletion = exitOnCompletion;
    if (args.isEmpty) {
      _printHelp();
      // Issue #1059: bare `zfa entity` prints usage and did nothing — that is
      // a usage error, not a success. Exit 64 (EX_USAGE) with the ❌ banner,
      // matching the #1039 lying-success sweep convention
      // (reportSubcommandUsage() -> ❌ + exit 64). The banner goes to stderr
      // so _printHelp() itself stays ❌-free — explicit `zfa entity --help`
      // must stay exit 0 with clean help text (the #764 contract).
      stderr.writeln('❌ Usage: zfa entity <subcommand> [arguments]');
      stderr.writeln('   Run `zfa entity --help` to list subcommands.');
      exitCode = ExitProtocol.usage;
      if (exitOnCompletion) exit(ExitProtocol.usage);
      return;
    }

    final subCommand = args[0];

    // Issue #2115: `--help` in the subcommand tail (`zfa entity create
    // --help`) used to reach `_handleCreate`, which validated the required
    // name first — so a help request answered "Entity name is required" and
    // exited 2. Help is a request for usage, never a partial invocation of
    // the subcommand: it belongs on the same path as `zfa entity --help`
    // (#764), i.e. before the pubspec guard, so it prints from any
    // directory and from every subcommand.
    final isHelp =
        subCommand == '--help' ||
        subCommand == '-h' ||
        subCommand == 'help' ||
        args.skip(1).any((arg) => arg == '--help' || arg == '-h');
    if (isHelp) {
      _printHelp();
      if (exitOnCompletion) exit(0);
      return;
    }

    final shouldBuild = args.contains('--build');
    final shouldFormat = args.contains('--dart-format');
    final subArgs = args
        .skip(1)
        .where((arg) => arg != '--build' && arg != '--dart-format')
        .toList();

    // Issue #2124: a subcommand-level help request must short-circuit
    // command-specific required-argument validation (and the pubspec guard)
    // the same way `zfa entity --help` does. The entity subcommands parse
    // their args manually and otherwise validate the required entity name
    // first, so `zfa entity create --help` exited 2 with "Entity name is
    // required" instead of printing usage. Help must be reachable from any
    // directory, so this runs before the dependency guard below.
    //
    // Only the flag forms (`--help` / `-h`) are matched — never a bare
    // `help` token — so an entity literally named `help` (`-n help`) or a
    // field value `help` is not mistaken for a help request.
    const subcommandHelpFlags = {'--help', '-h'};
    if (subArgs.any(subcommandHelpFlags.contains)) {
      _printHelp();
      if (exitOnCompletion) exit(0);
      return;
    }

    final config = ZfaConfig.load();
    final runBuild = shouldBuild || (config?.buildByDefault ?? false);
    final runFormat = shouldFormat || (config?.formatByDefault ?? false);

    // Check dependencies before any entity operation
    final depCheck = _checkDependencies();
    if (depCheck != null) {
      print(depCheck);
      // SPEC 917: the missing-dependency failure closes with the
      // machine-actionable fix line (the check text already suggests
      // `dart pub add` / `zfa doctor` — the canonical remediation).
      print(
        ExitProtocol.fixLine(
          'add the missing dependencies (see above: `dart pub add '
          'zorphy_annotation build_runner`) or run `zfa doctor`',
        ),
      );
      exitCode = ExitProtocol.failure;
      if (exitOnCompletion) exit(ExitProtocol.failure);
      return;
    }

    try {
      switch (subCommand) {
        case 'create':
        case 'new':
          await _handleCreate(subCommand, subArgs, config);
          break;
        case 'remove':
        case 'delete':
          await _handleRemove(subCommand, subArgs);
          break;
        case 'enum':
          await _handleEnum(subArgs);
          break;
        case 'add-field':
          await _handleAddField(subArgs, config);
          break;
        case 'rename-field':
        case 'rename':
          await _handleRenameField(subArgs);
          break;
        case 'evolve':
          await _handleEvolve(subArgs);
          break;
        case 'list':
          await _handleList(subArgs);
          break;
        case 'from-json':
          await _handleFromJson(subArgs, config);
          break;
        case 'build':
          await _handleBuild(subArgs);
          break;
        case 'watch':
          await _handleWatch();
          break;
        case 'validate':
          await _handleValidate(subArgs);
          break;
        case 'cli':
          await _handleCli(subArgs);
          break;
        default:
          print('Unknown subcommand: $subCommand');
          _printHelp();
          // Issue #1059 sweep: with exitOnCompletion=false (in-process/MCP
          // embedding) this path used to fall through with exitCode still 0 —
          // the same lying-success pattern. Propagate the failure code.
          // SPEC 917: an unknown subcommand is a usage error (canonical 2,
          // was 1) and the output closes with the machine-actionable fix.
          print(
            ExitProtocol.fixLine(
              're-run with `zfa entity --help` to list the valid '
              'subcommands, then re-invoke',
            ),
          );
          exitCode = ExitProtocol.usage;
          if (exitOnCompletion) exit(ExitProtocol.usage);
      }

      if (runBuild) {
        print('\n🔨 Running build_runner...');
        await _runBuild();
      }

      if (runFormat) {
        print('\n🎨 Formatting generated code...');
        await _runFormat();
      }
    } on _EntityBail {
      // SPEC 917 embedded-mode unwind: _bail already reported the failure
      // and set exitCode — the embedding runner dispatches the exit.
      return;
    } catch (e, st) {
      st.toString();

      print('❌ Error: $e');
      // SPEC 917: every non-zero exit closes with the machine-actionable
      // fix line — the honest failure points at the doctor.
      print(
        ExitProtocol.fixLine(
          're-run with --verbose for the stack trace, then run `zfa doctor`',
        ),
      );
      exitCode = ExitProtocol.failure;
      if (exitOnCompletion) exit(ExitProtocol.failure);
    }
  }

  /// Check for required dependencies in pubspec.yaml
  /// Returns null if OK, or error message if dependencies missing
  String? _checkDependencies() {
    final pubspecFile = File('pubspec.yaml');

    if (!pubspecFile.existsSync()) {
      return '''
❌ No pubspec.yaml found in current directory.

   Make sure you are in a Flutter/Dart project root.
   Run this command in the directory containing pubspec.yaml.
''';
    }

    try {
      final content = pubspecFile.readAsStringSync();
      final missing = <String>[];

      if (!content.contains('zorphy_annotation:')) {
        missing.add('zorphy_annotation');
      }

      if (!content.contains('build_runner:')) {
        // Check in dev_dependencies section
        if (!content.contains('build_runner:')) {
          missing.add('build_runner (dev)');
        }
      }

      if (missing.isNotEmpty) {
        return '''
⚠️  Missing required dependencies in pubspec.yaml:

${missing.map((d) => '   • $d').join('\n')}

   Add them with:
   ${missing.contains('zorphy_annotation') ? 'dart pub add zorphy_annotation' : ''}
   ${missing.contains('build_runner (dev)') ? 'dart pub add dev:build_runner' : ''}

   Or run: zfa doctor
''';
      }

      return null;
    } catch (e, st) {
      st.toString();

      return '❌ Could not read pubspec.yaml: $e';
    }
  }

  Future<void> _handleCreate(
    String command,
    List<String> args,
    ZfaConfig? config,
  ) async {
    final parsed = _parseArgs(args);
    // Issue #2185: reject unknown flags before any validation or write so a
    // typo (`--knd=value_object`) or a removed flag never silently produces
    // the wrong entity. The set is every option `create`/`new` reads plus the
    // documented-but-ignored `--output` and the global `-p/--package`.
    _rejectUnknownFlags(parsed, const {
      'name',
      'output',
      'package',
      'field',
      'fields',
      'json',
      'filter',
      'copywith_fn',
      'compare',
      'sealed',
      'non_sealed',
      'type_key',
      'subtype_wire_value',
      'extends',
      'subtypes',
      'generate_subs',
      'auto_id',
      'kind',
      'allow_forward_refs',
      'dry_run',
    }, command);
    final name = parsed['name'] as String?;

    if (name == null || name.isEmpty) {
      print('Error: Entity name is required. Use -n or --name to specify.');
      print(
        ExitProtocol.fixLine(
          'pass the entity name: `zfa entity create -n <Name> --fields=...`',
        ),
      );
      _bail(ExitProtocol.usage);
    }
    // Issue #942: refuse entity names that collide with the framework's
    // export surface BEFORE writing anything. The generated
    // datasource/mock/repository/usecase/provider templates import the
    // entity file AND the framework barrel unprefixed, so an entity named
    // like a zuraffa core export (e.g. `Credentials`) makes every
    // generated file fail to compile with `ambiguous_import` errors.
    // Fail-open: when the export surface cannot be resolved (e.g. a
    // pub-global snapshot without package context) the preflight is
    // skipped silently — the #942 hide clauses in the generated templates
    // remain the compile-time safety net.
    final surface = FrameworkExportSurface.tryResolve(
      projectRoot: _projectRootPath,
    );
    final collisionSource = surface?.lookup(name);
    if (collisionSource != null) {
      print(
        '❌ Cannot create entity "$name": the name collides with the '
        'zuraffa framework export "$name" ($collisionSource).',
      );
      print('');
      print(
        '   Generated datasources, mocks, repositories, use cases and '
        'providers import the entity file AND the framework barrel '
        '(package:zuraffa/zuraffa.dart, or package:zuraffa/mock.dart for '
        'mocks). With both exporting "$name", the generated files fail to '
        'compile with ambiguous_import errors.',
      );
      print('');
      print(
        '--> fix: rename the entity, e.g. '
        '`zfa entity create ${name}Entity --fields=...` — pick a name '
        'that does not match a zuraffa export.',
      );
      _bail(ExitProtocol.failure);
    }

    // Issue #1429: warn when the entity name collides with a Flutter SDK
    // type (e.g. PlatformException, BuildContext). `tdd run` phase-0
    // scaffolds whatever the spec's Key Entities table declares, so a
    // documentation-only row naming an SDK type materializes a dead
    // domain duplicate whose unqualified references are ambiguous the
    // moment both imports are in scope. A warning, never a refusal: the
    // duplicate may be intentional. phase-0 inherits the warning because
    // it spawns the real `zfa entity create`.
    if (collidesWithFlutterSdkType(name)) {
      print(
        '⚠️  Entity "$name" collides with a Flutter SDK type name '
        '(package:flutter). A same-named domain class invites import '
        'ambiguity when both are in scope — rename it (e.g. '
        '${name}Envelope) unless the duplicate is intentional.',
      );
    }

    final outputDir = _entityOutputDir;
    final fields = _parseFields([
      ..._asStringList(parsed['field']),
      ..._asStringList(parsed['fields']),
    ]);

    // Issue #303: refuse raw Dart-keyword field names (e.g. `in:String`)
    // up front — without this guard the CLI emits `String get in;`, which
    // is invalid Dart and only fails later at `zfa build` with a misleading
    // analyzer error. The user must remap the wire name with
    // `:json=<wire>` (e.g. `in_:String:json=in`).
    final bareKeywords = _findBareKeywordFields(fields);
    if (bareKeywords.isNotEmpty) {
      print('❌ Cannot create entity "$name": field name(s) are Dart keywords.');
      print('');
      for (final field in bareKeywords) {
        print(
          '  • ${field.name} — reserved word; cannot be used as a Dart '
          'identifier.',
        );
        print(
          '    Remap with the \'name:type:json=<wire>\' syntax, e.g. '
          "'${field.name}_:${field.type}:json=${field.name}'",
        );
      }
      print('');
      print('No files were written. See \'zfa entity --help\' for details.');
      print(
        ExitProtocol.fixLine(
          'resolve the errors above and re-run `zfa entity create`',
        ),
      );
      _bail(ExitProtocol.failure);
    }

    // Validate field types BEFORE writing anything (issue #296):
    // if a referenced type is neither a primitive, an existing entity,
    // nor an existing enum, abort with a clear error so the entity is
    // never written with a bogus `$`-prefixed `InvalidType`.
    // `--allow-forward-refs` opts out for batch generation of cyclic schemas
    // (issue #308): the referenced entity will exist by build time. As of
    // #2125 forward references are ACCEPTED BY DEFAULT (the
    // `entity.allowForwardRefs` config default, true) so a parent whose
    // nested entity is created immediately afterwards can be generated
    // without reordering the commands — pass `--allow-forward-refs=false`
    // (or set `entity.allowForwardRefs: false` in .zfa.json) to restore the
    // strict on-disk check.
    final allowForwardRefs =
        _asBool(parsed['allow_forward_refs']) ??
        (config?.allowForwardRefs ?? true);
    final typeErrors = allowForwardRefs
        ? const <UnresolvedTypeError>[]
        : EntityTypeValidator.validate(
            fields: fields,
            outputDir: outputDir,
            selfEntityName: name,
          );
    if (typeErrors.isNotEmpty) {
      print(
        '❌ Cannot create entity "$name": field type(s) could not be resolved.',
      );
      print('');
      for (final err in typeErrors) {
        print('  • ${err.message}');
      }
      print('');
      print('No files were written. Resolve the above and re-run.');
      print(
        ExitProtocol.fixLine(
          'resolve the errors above and re-run `zfa entity create`',
        ),
      );
      _bail(ExitProtocol.failure);
    }

    final useFilter =
        parsed['filter'] == true || (config?.filterByDefault ?? false);

    final entityConfig = EntityConfig(
      name: name,
      outputDir: outputDir,
      fields: fields,
      generateJson: parsed['json'] as bool? ?? true,
      generateCopyWithFn: parsed['copywith_fn'] as bool? ?? false,
      generateCompareTo: parsed['compare'] as bool? ?? true,
      isSealed: parsed['sealed'] as bool? ?? false,
      isNonSealed: parsed['non_sealed'] as bool? ?? false,
      generateFilter: useFilter,
      extendsInterface: parsed['extends'] as String?,
      explicitSubtypes: _asStringList(parsed['subtypes']),
      generateSubtypes: parsed['generate_subs'] as bool? ?? false,
      dryRun: parsed['dry_run'] as bool? ?? false,
      kind: _parseKind(parsed['kind'] as String?),
      typeKey: parsed['type_key'] as String?,
      subtypeWireValue: parsed['subtype_wire_value'] as String?,
    );

    // Issue #416: a `sealed` class and ALL of its direct subtypes must live
    // in the SAME Dart library. `package:zorphy` (which performs the actual
    // subtype file emission) currently writes each `--generate-subs` subtype as
    // an independent library that `implements` the sealed parent. That is
    // illegal for `sealed` and fails `dart analyze` with one
    // `invalid_use_of_type_outside_library` per subtype. The upstream fix
    // (inlining sealed subtypes into the parent library) lives in
    // `arrrrny/zorphy`; until it lands, reject this combination up front with
    // actionable guidance instead of emitting code that cannot compile.
    // See: https://github.com/arrrrny/zuraffa/issues/416
    if (entityConfig.isSealed && entityConfig.generateSubtypes) {
      print('❌ Cannot create sealed entity "$name" with --generate-subs.');
      print('');
      print(
        '   A `sealed` class and all of its direct subtypes must live in the '
        'same Dart library. Zuraffa currently delegates subtype generation to '
        'package:zorphy, which emits each subtype as a separate library that '
        '`implements` the sealed parent — illegal for `sealed`, and it fails '
        '`dart analyze` with `invalid_use_of_type_outside_library`.',
      );
      print('');
      print('   Choose one of:');
      print(
        '   • Drop `--sealed` (or use `--non-sealed`) so subtypes may be '
        'external libraries, or',
      );
      print(
        '   • Drop `--generate-subs` and define the subtypes inline in the '
        'same entity file (zuraffa#416).',
      );
      print('');
      print('No files were written. See \'zfa entity --help\' for details.');
      print(
        ExitProtocol.fixLine(
          'resolve the errors above and re-run `zfa entity create`',
        ),
      );
      _bail(ExitProtocol.failure);
    }

    // Spec 0806-zfa-replay FR-006 (convergent generation): `entity create`
    // is a fixed point. Re-running a recorded generation step against the
    // tree it already produced — exactly what `zfa replay` does in its
    // sandbox — must converge: the existing entity file (which later steps
    // like `tdd wire` enriched with fields) is reported as already present
    // and left byte-identical, exit 0. Overwriting it with a fresh scaffold
    // would clobber the fields and stamp a new `Generated at:` line, making
    // deterministic replay impossible. The zorphy `EntityCreator` path
    // contract this mirrors: `<outputDir>/<snakeName>/<snakeName>.dart`.
    final snakeName = entityConfig.snakeName;
    final entityTarget = p.join(outputDir, snakeName, '$snakeName.dart');
    if (await File(entityTarget).exists()) {
      print(
        '✓ Entity "$name" already exists at $entityTarget — '
        'convergent re-run, nothing to do.',
      );
      print(
        '   (Re-running a recorded generation step against the tree it '
        'already produced is a no-op; delete the file to regenerate.)',
      );
      return;
    }

    final creator = EntityCreator(baseOutputDir: outputDir);

    // Issue #1322 (AC-1): the phase-0 preflight. The entity we are about
    // to write carries @Zorphy part statements the BUILDER package must
    // generate — if the builder package is not even in the dependency
    // graph, build_runner silently generates nothing and the #276 safety
    // net used to misdiagnose the state as a `generate_for` glob problem.
    // Ensure every builder package the effective build.yaml registers (or
    // the canonical scaffold would register) is resolvable BEFORE writing:
    // auto-add the missing dev dependency, refuse as a BLOCKING step when
    // the add fails. A no-op when the package is already resolvable.
    final preflight =
        await BuilderDependencyPreflight.ensureBuilderDependencies(
          projectRoot: _projectRootPath,
          dryRun: entityConfig.dryRun,
          runner: _pubRunner,
        );
    if (preflight.added.isNotEmpty) {
      print(
        '✅ Added missing builder package(s) to dev_dependencies: '
        '${preflight.added.join(", ")}',
      );
      print('    ran: `${preflight.commandLine}`');
    }
    if (preflight.dryRun && preflight.missing.isNotEmpty) {
      print(
        '   Would add missing builder package(s): '
        '${preflight.missing.map((b) => b.package).join(", ")}',
      );
      print('   via `${preflight.commandLine}`');
    }
    if (preflight.blocked) {
      print(
        '❌ Cannot create entity "$name": the builder package(s) '
        '${preflight.failed.join(", ")} are not in the dependency graph '
        '(.dart_tool/package_config.json) and the automatic add failed. '
        'No files were written.',
      );
      print(
        '--> fix: `${preflight.commandLine ?? BuilderDependencyPreflight.pubAddDevCommand(preflight.failed)}` '
        '(then re-run `zfa entity create`) (issue #1322)',
      );
      _bail(ExitProtocol.failure);
    }

    final result = await creator.create(entityConfig);

    if (result.isSuccess) {
      await _fixEntityImports(result.filePath, fields, outputDir);

      // Add imports for explicit subtypes so the zorphy builder can resolve
      // them for polymorphic dispatch (fromJson/toJson with typeKey).
      if (entityConfig.explicitSubtypes.isNotEmpty) {
        await _addSubtypeImports(
          result.filePath,
          entityConfig.explicitSubtypes,
          outputDir,
        );
      }

      // Issue #807: ship the proof with the artifact — a receipt binding
      // the final bytes (after import fixes/patches) to this run.
      await _emitReceipt(
        command: 'entity create',
        target: result.className,
        repro: 'zfa entity create ${args.join(' ')}',
        input: {
          'fields': fields.map(_formatFieldDisplay).toList(),
          if (parsed['kind'] != null) 'kind': parsed['kind'],
          if (entityConfig.generateSubtypes) 'generateSubtypes': true,
        },
        filePaths: [result.filePath],
      );

      print('✓ Created entity: ${result.filePath}');
      print('\n📋 Next steps:');
      print('  1. Run: zfa build');
      print('  2. Import and use your ${entityConfig.className} class');

      if (fields.isNotEmpty) {
        print('\n✨ Generated ${fields.length} fields:');
        for (final field in fields) {
          print('  - ${_formatFieldDisplay(field)}');
        }
      }
    } else {
      print('❌ ${result.error}');
      print(
        ExitProtocol.fixLine(
          'resolve the error above and re-run `zfa entity add-field`',
        ),
      );
      _bail(ExitProtocol.failure);
    }
  }

  /// Bug #1429: `zfa entity remove <Name>` — the receipted entity-removal
  /// verb. Deletes the entity scaffold (the canonical per-entity directory
  /// when the scaffold follows the `<entities>/<snake>/` layout, the
  /// located file otherwise) and writes a TOMBSTONE receipt into
  /// `.zfa/receipts/` whose file entries carry `action: 'delete'` — the
  /// marker `ProofChecker` reads so a receipted absence is provenance,
  /// not drift. Idempotent recovery (the exact path the issue documents):
  /// when the scaffold was already hand-deleted but entity receipts
  /// remain, the tombstone is still written, so a corrected spec never
  /// requires hand-editing the provenance store.
  Future<void> _handleRemove(String command, List<String> args) async {
    final parsed = _parseArgs(args);
    final name = _resolveEntityName(parsed);
    if (name == null || name.isEmpty) {
      print(
        'Error: Entity name is required. Use -n or --name, or pass it '
        'positionally.',
      );
      print(
        ExitProtocol.fixLine(
          'pass the entity name: `zfa entity remove -n <Name>`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    // The same lookup the run driver's phase-0 entity loop uses, so the
    // removal target is exactly what phase-0 would re-create.
    //
    // Cross-layer note: entity_lookup.dart lives under plugins/tdd
    // because the TDD loop owns the canonical-path contract; importing
    // it here keeps `entity remove` and phase-0 on ONE conversion
    // (toSnakeCase) instead of a drifting duplicate.
    final scaffold = await locateEntityScaffold(_projectRootPath, name);
    final snake = toSnakeCase(name);
    final store = ReceiptStore(projectRoot: _projectRootPath);
    final records = await store.loadAll();
    final priorReceipts = records
        .where(
          (r) =>
              r.receipt.plugin == 'entity' &&
              r.receipt.entity?.toLowerCase() == name.toLowerCase(),
        )
        .toList();
    final scaffoldFileExists =
        scaffold.file != null && File(scaffold.file!).existsSync();
    final scaffoldDirExists =
        scaffold.dir != null && Directory(scaffold.dir!).existsSync();
    if (!scaffoldFileExists && !scaffoldDirExists && priorReceipts.isEmpty) {
      print(
        '❌ Cannot remove entity "$name": no scaffold under '
        'lib/src/domain/entities and no entity receipts in .zfa/receipts/.',
      );
      print(
        ExitProtocol.fixLine(
          'check the entity name with `zfa entity list`, then re-run '
          '`zfa entity remove -n <Name>`',
        ),
      );
      _bail(ExitProtocol.failure);
    }

    // Issue #810: human checkpoint gate on `entity remove` — runs after
    // the existence guard so a removal attempt on a non-existent entity
    // never prompts or writes a ledger entry before failing.
    final assumeYes = args.contains('--yes') || args.contains('-y');
    final missionId =
        Platform.environment['ZFA_MISSION_ID'] ??
        'local-${DateTime.now().millisecondsSinceEpoch}';
    final gate = ApprovalGate(
      projectRoot: _projectRootPath,
      gateId: 'entity.remove',
      missionId: missionId,
      requestPayload: <String, dynamic>{'entity': name},
    );
    final approved = await gate.check(assumeYes: assumeYes);
    if (!approved) {
      _bail(ExitProtocol.failure);
    }

    // The tombstone covers every path the entity's prior receipts
    // shipped plus the located scaffold — the union of paths a stale
    // receipt could point at.
    final coveredPaths = <String>{};
    for (final record in priorReceipts) {
      for (final file in record.receipt.files) {
        coveredPaths.add(file.path);
      }
    }
    if (scaffold.file != null) {
      coveredPaths.add(_projectRelativePosix(scaffold.file!));
    }
    if (coveredPaths.isEmpty) {
      coveredPaths.add(
        _projectRelativePosix(p.join(_entityOutputDir, snake, '$snake.dart')),
      );
    }

    String digestFor(String path) {
      final file = File(p.join(_projectRootPath, path));
      if (file.existsSync()) {
        return crypto.sha256.convert(file.readAsBytesSync()).toString();
      }
      // Already-absent path: the empty-content digest (deterministic;
      // the action is what ProofChecker keys on).
      return crypto.sha256.convert(const <int>[]).toString();
    }

    // Covered paths that still exist at tombstone time (prior-receipt
    // stragglers outside the deleted scaffold) record their real byte
    // length so the receipt describes reality; absent paths record 0.
    int bytesFor(String path) {
      final file = File(p.join(_projectRootPath, path));
      if (file.existsSync()) {
        return file.lengthSync();
      }
      return 0;
    }

    // Act: delete the scaffold, then ship the tombstone.
    if (scaffoldDirExists) {
      await Directory(scaffold.dir!).delete(recursive: true);
      print(
        '✓ Removed entity directory: ${_projectRelativePosix(scaffold.dir!)}',
      );
    } else if (scaffoldFileExists) {
      await File(scaffold.file!).delete();
      print('✓ Removed entity file: ${_projectRelativePosix(scaffold.file!)}');
    }
    if (!scaffoldFileExists && !scaffoldDirExists) {
      print(
        'ℹ️  Scaffold already absent (hand-deleted recovery path) — '
        'writing the tombstone that retires the stale receipts.',
      );
    }

    final files = coveredPaths
        .map(
          (path) => GenerationReceiptFile(
            path: path,
            action: 'delete',
            sha256: digestFor(path),
            bytes: bytesFor(path),
          ),
        )
        .toList();
    final saved = await store.saveNamed(
      'entity-remove-$snake.json',
      GenerationReceipt(
        command: 'entity remove',
        target: name,
        repro: 'zfa entity remove -n $name',
        at: DateTime.now().toUtc(),
        generatorVersion: version,
        input: const <String, dynamic>{'removed': true},
        files: files,
        plugin: 'entity',
        capability: 'remove',
        entity: name,
        methodset: const <String>[],
        runHash: CapabilityInvocationWrapper.computeRunHash(
          files: files,
          entity: name,
          methodset: const <String>[],
        ),
        receiptVersion: CapabilityInvocationWrapper.receiptVersion,
      ),
    );
    print('✓ Tombstone receipt written: ${_projectRelativePosix(saved.path)}');
    print(
      '\nThe removal is now provenance: `zfa proof check` treats the '
      'deleted scaffold as expected absence (issue #1429).',
    );
  }

  /// The entity name from `-n/--name` or the first positional argument.
  String? _resolveEntityName(Map<String, dynamic> parsed) {
    final named = parsed['name'] as String?;
    if (named != null && named.isNotEmpty) return named;
    final rest = parsed['rest'];
    if (rest is String && rest.isNotEmpty) return rest;
    if (rest is List && rest.isNotEmpty) return rest.first.toString();
    return null;
  }

  /// Issue #807: emit a proof.v1 generation receipt for the files this
  /// entity run wrote, digesting the FINAL on-disk bytes (post-patches).
  ///
  /// Best-effort by design: the artifacts already exist, so a receipt
  /// write failure degrades to a warning instead of failing the run.
  Future<void> _emitReceipt({
    required String command,
    required String target,
    required String repro,
    required Map<String, dynamic> input,
    required List<String> filePaths,
  }) async {
    try {
      final files = <GenerationReceiptFile>[];
      for (final filePath in filePaths) {
        final file = File(filePath);
        if (!file.existsSync()) continue;
        final bytes = file.readAsBytesSync();
        final keepSnapshot = bytes.length <= ReceiptStore.maxSnapshotBytes;
        files.add(
          GenerationReceiptFile(
            path: _projectRelativePosix(filePath),
            action: command == 'entity create' ? 'create' : 'modify',
            sha256: crypto.sha256.convert(bytes).toString(),
            bytes: bytes.length,
            snapshot: keepSnapshot ? file.readAsStringSync() : null,
          ),
        );
      }
      if (files.isEmpty) return;
      // Issue #1138: full capability provenance on the standalone
      // receipt. The capability name is the command's second segment
      // (`entity create` → create, `entity add-field` → add-field).
      await ReceiptStore(projectRoot: _projectRootPath).save(
        GenerationReceipt(
          command: command,
          target: target,
          repro: repro,
          at: DateTime.now().toUtc(),
          generatorVersion: version,
          input: input,
          files: files,
          plugin: 'entity',
          capability: command.startsWith('entity ')
              ? command.substring('entity '.length)
              : command,
          entity: target,
          methodset: const [],
          runHash: CapabilityInvocationWrapper.computeRunHash(
            files: files,
            entity: target,
            methodset: const [],
          ),
          receiptVersion: CapabilityInvocationWrapper.receiptVersion,
        ),
      );
    } catch (e, st) {
      st.toString();

      print('⚠️  Generation receipt not written: $e');
    }
  }

  /// Normalizes a possibly-relative file path to a project-relative POSIX
  /// path so receipts stay portable across machines.
  String _projectRelativePosix(String filePath) {
    final rel = p.isAbsolute(filePath)
        ? p.relative(filePath, from: _projectRootPath)
        : filePath;
    return p.normalize(rel).replaceAll('\\', '/');
  }

  /// Parses the `--kind` flag: `entity` (default) or
  /// `value_object` / `valueObject`. Anything else aborts with a clear
  /// message.
  ZorphyKind _parseKind(String? kind) {
    switch (kind) {
      case null:
      case 'entity':
        return ZorphyKind.entity;
      case 'value_object':
      case 'valueObject':
      case 'value-object':
        return ZorphyKind.valueObject;
      default:
        print('❌ Unknown kind "$kind". Expected: entity | value_object.');
        print(
          ExitProtocol.fixLine(
            'pass --kind entity (or --kind value_object) and re-run',
          ),
        );
        _bail(ExitProtocol.usage);
    }
  }

  Future<void> _handleEnum(List<String> args) async {
    final parsed = _parseArgs(args);
    // Issue #2185: same unknown-flag guard as `entity create`.
    _rejectUnknownFlags(parsed, const {
      'name',
      'output',
      'package',
      'value',
      'dry_run',
    }, 'enum');
    final name = parsed['name'] as String?;

    if (name == null || name.isEmpty) {
      print('Error: Enum name is required. Use -n or --name to specify.');
      print(
        ExitProtocol.fixLine(
          'pass the enum name: `zfa entity enum -n <Name> --value=...`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    final values = _asStringList(parsed['value']);
    if (values.isEmpty) {
      print(
        'Error: Enum values are required. Use --value with comma-separated values.',
      );
      print(
        ExitProtocol.fixLine(
          'pass at least one value: `zfa entity enum -n <Name> --value=a,b`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    final enumConfig = EnumConfig(
      name: name,
      outputDir: _entityOutputDir,
      values: values,
      dryRun: parsed['dry_run'] as bool? ?? false,
    );

    final creator = EntityCreator(baseOutputDir: _entityOutputDir);

    // Spec 0806 FR-006 (convergent generation) — same fixed-point contract
    // as `entity create`: an existing enum file is a convergent no-op.
    // The zorphy path contract: `<outputDir>/enums/<snakeName>.dart`.
    final enumTarget = p.join(
      fixedEntityOutput,
      'enums',
      '${enumConfig.snakeName}.dart',
    );
    if (await File(enumTarget).exists()) {
      print(
        '✓ Enum "$name" already exists at $enumTarget — '
        'convergent re-run, nothing to do.',
      );
      return;
    }

    final result = await creator.createEnum(enumConfig);

    if (result.isSuccess) {
      print('✓ Created enum: ${result.filePath}');
    } else {
      print('❌ ${result.error}');
      print(
        ExitProtocol.fixLine(
          'resolve the error above and re-run `zfa entity enum`',
        ),
      );
      _bail(ExitProtocol.failure);
    }
  }

  Future<void> _handleAddField(List<String> args, [ZfaConfig? config]) async {
    final parsed = _parseArgs(args);
    // Issue #2185: same unknown-flag guard as `entity create`.
    _rejectUnknownFlags(parsed, const {
      'name',
      'output',
      'package',
      'field',
      'fields',
      'allow_forward_refs',
      'dry_run',
    }, 'add-field');
    final name = parsed['name'] as String?;

    if (name == null || name.isEmpty) {
      print('Error: Entity name is required. Use -n or --name to specify.');
      print(
        ExitProtocol.fixLine(
          'pass the entity name: `zfa entity add-field -n <Name> --field=...`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    final fieldStrings = [
      ..._asStringList(parsed['field']),
      ..._asStringList(parsed['fields']),
    ];
    if (fieldStrings.isEmpty) {
      print(
        'Error: At least one field is required. Use --field or --fields to specify.',
      );
      print(
        ExitProtocol.fixLine(
          'pass at least one field: `zfa entity add-field -n <Name> '
          '--field=name:String`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    final fields = _parseFields(fieldStrings);

    // Issue #303: same raw-keyword guard as `entity create` — refuse to
    // add a field whose Dart name is a reserved word without an explicit
    // `:json=<wire>` remap.
    final bareKeywords = _findBareKeywordFields(fields);
    if (bareKeywords.isNotEmpty) {
      print(
        '❌ Cannot add field(s) to "$name": field name(s) are Dart keywords.',
      );
      print('');
      for (final field in bareKeywords) {
        print(
          '  • ${field.name} — reserved word; cannot be used as a Dart '
          'identifier.',
        );
        print(
          '    Remap with the \'name:type:json=<wire>\' syntax, e.g. '
          "'${field.name}_:${field.type}:json=${field.name}'",
        );
      }
      print('');
      print('No files were modified. See \'zfa entity --help\' for details.');
      print(
        ExitProtocol.fixLine(
          'resolve the errors above and re-run `zfa entity add-field`',
        ),
      );
      _bail(ExitProtocol.failure);
    }

    // Validate field types BEFORE writing anything (issue #296):
    // same guard as `entity create` — refuse to add fields whose types
    // cannot be resolved against the on-disk entity/enum layout.
    // `--allow-forward-refs` opts out (issue #308); as of #2125 forward
    // references are accepted by default (the `entity.allowForwardRefs`
    // config default, true), same as `entity create`.
    final allowForwardRefs =
        _asBool(parsed['allow_forward_refs']) ??
        (config?.allowForwardRefs ?? true);
    final typeErrors = allowForwardRefs
        ? const <UnresolvedTypeError>[]
        : EntityTypeValidator.validate(
            fields: fields,
            outputDir: _entityOutputDir,
            selfEntityName: name,
          );
    if (typeErrors.isNotEmpty) {
      print(
        '❌ Cannot add field(s) to "$name": field type(s) could not be resolved.',
      );
      print('');
      for (final err in typeErrors) {
        print('  • ${err.message}');
      }
      print('');
      print('No files were modified. Resolve the above and re-run.');
      print(
        ExitProtocol.fixLine(
          'resolve the errors above and re-run `zfa entity add-field`',
        ),
      );
      _bail(ExitProtocol.failure);
    }

    final dryRun = parsed['dry_run'] as bool? ?? false;
    // Issue #759: capture the pre-addFields content so the corruption
    // introduced by zorphy 2.3.1 for empty class bodies can be detected and
    // repaired afterwards (see _repairPrependedFields). The path is computed
    // with NamingUtils, which mirrors EntityCreator's naming; the repair is
    // skipped conservatively if the paths ever diverge.
    final snake = NamingUtils.toSnakeCase(name);
    final expectedPath = '$fixedEntityOutput/$snake/$snake.dart';
    final entityFileBefore = File(expectedPath);
    final originalContent = entityFileBefore.existsSync()
        ? entityFileBefore.readAsStringSync()
        : null;

    final creator = EntityCreator(baseOutputDir: _entityOutputDir);
    final result = await creator.addFields(
      name,
      fields,
      outputDir: _entityOutputDir,
      dryRun: dryRun,
    );

    if (result.isSuccess) {
      if (!dryRun &&
          originalContent != null &&
          result.filePath == expectedPath) {
        _repairPrependedFields(
          filePath: result.filePath,
          original: originalContent,
          className: result.className,
        );
      }
      await _fixEntityImports(result.filePath, fields, fixedEntityOutput);

      // Issue #807: an add-field run rewrites the entity, so it must ship
      // a NEWER receipt — otherwise the create receipt goes stale-red on a
      // legitimate mutation.
      if (!dryRun) {
        await _emitReceipt(
          command: 'entity add-field',
          target: result.className,
          repro: 'zfa entity add-field ${args.join(' ')}',
          input: {'fields': fieldStrings},
          filePaths: [result.filePath],
        );
      }

      print('✓ Added ${fields.length} field(s) to ${result.className}');
      for (final field in fields) {
        print('  + ${_formatFieldDisplay(field)}');
      }
    } else {
      print('❌ ${result.error}');
      print(
        ExitProtocol.fixLine(
          'resolve the error above and re-run `zfa entity add-field`',
        ),
      );
      _bail(ExitProtocol.failure);
    }
  }

  /// Issue #759: zorphy 2.3.1's `EntityCreator._insertFields` computes the
  /// insertion point with `content.indexOf('{', classMatch.end)` — but its
  /// class regex already consumed the opening brace, so an EMPTY class body
  /// (the tdd cycle's default field-less entity) yields `insertPosition = 0`
  /// and the new getters are prepended ABOVE the file header and class
  /// declaration — invalid Dart that breaks build_runner. The corruption has
  /// an exact signature (`updated == <prepended members> + <original>`), so
  /// it can be detected safely and the prepended block re-inserted inside
  /// the class body. Files that were inserted correctly are left untouched.
  void _repairPrependedFields({
    required String filePath,
    required String original,
    required String className,
  }) {
    final file = File(filePath);
    if (!file.existsSync()) return;
    final updated = file.readAsStringSync();
    final repaired = EntityFieldInjector.repairPrepended(
      original: original,
      updated: updated,
      className: className,
    );
    if (repaired != null) {
      file.writeAsStringSync(repaired);
    }
  }

  Future<void> _addSubtypeImports(
    String entityPath,
    List<String> explicitSubtypes,
    String outputDir,
  ) async {
    final file = File(entityPath);
    var content = await file.readAsString();

    for (final subtype in explicitSubtypes) {
      final stName = subtype.split(':').first.replaceAll(r'$', '').trim();
      if (stName.isEmpty) continue;
      final stSnake = StringUtils.camelToSnake(stName);
      final imp = "import '../$stSnake/$stSnake.dart';";
      if (!content.contains(imp)) {
        // Insert after the last import line
        final lastImportIdx = content.lastIndexOf('import ');
        final eolIdx = content.indexOf('\n', lastImportIdx);
        if (eolIdx != -1) {
          content =
              '${content.substring(0, eolIdx + 1)}$imp\n${content.substring(eolIdx + 1)}';
        }
      }
    }

    await file.writeAsString(content);
  }

  Future<void> _fixEntityImports(
    String filePath,
    List<FieldDefinition> fields,
    String outputDir,
  ) async {
    final file = File(filePath);
    if (!await file.exists()) return;

    var content = await file.readAsString();
    final imports = <String>{};
    bool hasEnums = false;

    // Process field types
    for (final field in fields) {
      // External types (issue #349) are never entity/enum - skip import resolution.
      // External types (marked with ! prefix, e.g. url:!WebUri?) reference types
      // from external libraries (plugin wrappers, SDK classes, etc). The type name
      // is kept as-is (no $ prefix), and NO import is automatically emitted because
      // the CLI doesn't know which library defines the type. The user must manually
      // add the required import (e.g. import 'package:webview_flutter/webview_flutter.dart';)
      // to the generated entity file after generation, or include it in a custom template.
      if (field.isExternal) continue;
      final types = EntityUtils.extractEntityTypes(field.fullType);
      for (final type in types) {
        final typeSnake = StringUtils.camelToSnake(type);
        final potentialEntityPath = Directory(p.join(outputDir, typeSnake));

        if (await potentialEntityPath.exists()) {
          imports.add("import '../$typeSnake/$typeSnake.dart';");
        } else {
          // If not a primitive and not an entity directory, assume it's an enum
          hasEnums = true;
        }
      }
    }

    // Check for extends/implements clause and add transitive imports
    final parentMatches = RegExp(
      r'(?:extends|implements)\s+([\$\w\s,]+)',
    ).allMatches(content);

    for (final match in parentMatches) {
      final parentsList = match.group(1)!;
      final parents = parentsList
          .split(',')
          .map((s) => s.trim().replaceAll('\$', ''))
          .where((s) => s.isNotEmpty);

      for (final parentType in parents) {
        final parentSnake = StringUtils.camelToSnake(parentType);
        final parentEntityPath = p.join(
          outputDir,
          parentSnake,
          '$parentSnake.dart',
        );
        final parentFile = File(parentEntityPath);

        // Add import for parent entity
        imports.add("import '../$parentSnake/$parentSnake.dart';");

        // Parse parent entity to find its implements clauses
        if (await parentFile.exists()) {
          final parentContent = await parentFile.readAsString();
          final parentImplementsMatches = RegExp(
            r'implements\s+([\$\w\s,]+)',
          ).allMatches(parentContent);

          for (final implMatch in parentImplementsMatches) {
            final implementsList = implMatch.group(1)!;
            final interfaces = implementsList
                .split(',')
                .map((s) => s.trim().replaceAll('\$', ''))
                .where((s) => s.isNotEmpty);

            for (final interface in interfaces) {
              final interfaceSnake = StringUtils.camelToSnake(interface);
              final interfacePath = Directory(
                p.join(outputDir, interfaceSnake),
              );

              if (await interfacePath.exists()) {
                imports.add(
                  "import '../$interfaceSnake/$interfaceSnake.dart';",
                );
              }
            }
          }
        }
      }
    }

    if (hasEnums) {
      imports.add("import '../enums/index.dart';");
    }

    // Import explicit subtypes so the zorphy builder can resolve them
    // for polymorphic dispatch (fromJson/toJson with typeKey).
    // This is handled by the entity creation flow, not here.

    if (imports.isEmpty) return;

    var updated = content;
    for (final import in imports) {
      if (!updated.contains(import)) {
        // Insert after existing imports or at the top
        final lastImportMatch = RegExp(
          r'^import .*;',
          multiLine: true,
        ).allMatches(updated).toList();

        if (lastImportMatch.isEmpty) {
          updated = "$import\n$updated";
        } else {
          final insertPos = lastImportMatch.last.end;
          updated =
              "${updated.substring(0, insertPos)}\n$import${updated.substring(insertPos)}";
        }
      }
    }

    if (updated != content) {
      await file.writeAsString(updated);
    }
  }

  Future<void> _handleRenameField(List<String> args) async {
    final parsed = _parseArgs(args);
    final name = parsed['name'] as String?;

    if (name == null || name.isEmpty) {
      print('Error: Entity name is required. Use -n or --name to specify.');
      print(
        ExitProtocol.fixLine(
          'pass the entity name: `zfa entity rename-field -n <Name> '
          '--from=<old> --to=<new>`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    final from = parsed['from'] as String?;
    final to = parsed['to'] as String?;
    if (from == null || from.isEmpty || to == null || to.isEmpty) {
      print('Error: Both --from and --to are required for rename-field.');
      print(
        ExitProtocol.fixLine(
          'pass both names: `zfa entity rename-field -n <Name> '
          '--from=oldField --to=newField`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    final dryRun = parsed['dry_run'] as bool? ?? false;

    print(
      'Schema evolution guard (issue #815): rename-field is scaffolded only.',
    );
    print('  entity: $name');
    print('  rename: $from -> $to');
    print('  dry-run: $dryRun');
    print(
      '  Status: migration stub + affected-artifact list + compatibility '
      'score are pending (VISION Pillar D).',
    );
    if (dryRun) {
      print('  --dry-run: no files were modified.');
    }
  }

  Future<void> _handleEvolve(List<String> args) async {
    final parsed = _parseArgs(args);
    final dryRun = parsed['dry_run'] as bool? ?? false;

    print(
      'Schema evolution guard (issue #815): `entity evolve` is '
      'scaffolded only.',
    );
    print('  dry-run: $dryRun');
    print(
      '  Status: transactional apply (migration plan + receipts) is '
      'pending (VISION Pillar D).',
    );
    if (dryRun) {
      print('  --dry-run: no files were modified.');
    }
  }

  Future<void> _handleList(List<String> args) async {
    final outputDir = _entityOutputDir;
    final dir = Directory(outputDir);

    if (!await dir.exists()) {
      print('No entities found. Directory does not exist: $outputDir');
      return;
    }

    print('📂 Zorphy Entities in $outputDir:\n');

    await for (final entity in dir.list()) {
      if (entity is Directory) {
        final entityName = entity.path.split('/').last;
        final dartFile = File('${entity.path}/$entityName.dart');
        if (await dartFile.exists()) {
          final contents = await dartFile.readAsString();
          print('  📄 $entityName');
          if (contents.contains('generateJson: true')) {
            print('     ✓ JSON support');
          }
          if (contents.contains('abstract class \$\$')) {
            print('     🔒 Sealed class');
          }
        }
      }
    }
  }

  Future<void> _handleFromJson(List<String> args, ZfaConfig? config) async {
    final rest = args.where((a) => !a.startsWith('-')).toList();
    if (rest.isEmpty) {
      print('Error: JSON file path is required.');
      print(
        ExitProtocol.fixLine(
          'pass the JSON file: `zfa entity from-json <path/to/file.json>`',
        ),
      );
      _bail(ExitProtocol.usage);
    }

    final jsonFile = File(rest.first);
    if (!await jsonFile.exists()) {
      print('Error: JSON file not found: ${jsonFile.path}');
      print(
        ExitProtocol.fixLine(
          'check the path (missing file: ${jsonFile.path}) and re-run '
          '`zfa entity from-json`',
        ),
      );
      _bail(ExitProtocol.failure);
    }

    final parsed = _parseArgs(args);
    final content = await jsonFile.readAsString();
    final json = _parseJsonContent(content);

    final name =
        parsed['name'] as String? ??
        jsonFile.path.split('/').last.replaceAll('.json', '');
    final fields = _extractFieldsFromJson(json);

    final entityConfig = EntityConfig(
      name: name,
      outputDir: _entityOutputDir,
      fields: fields,
      generateJson: parsed['json'] as bool? ?? true,
      generateFilter:
          parsed['filter'] == true || (config?.filterByDefault ?? false),
      dryRun: parsed['dry_run'] as bool? ?? false,
    );

    final creator = EntityCreator(baseOutputDir: _entityOutputDir);
    final result = await creator.create(entityConfig);

    if (result.isSuccess) {
      print('✓ Created entity: ${result.filePath}');
      if (fields.isNotEmpty) {
        print('\n✨ Generated ${fields.length} fields:');
        for (final field in fields) {
          print('  - ${_formatFieldDisplay(field)}');
        }
      }
    } else {
      print('❌ ${result.error}');
      print(
        ExitProtocol.fixLine(
          'resolve the error above and re-run `zfa entity from-json`',
        ),
      );
      _bail(ExitProtocol.failure);
    }
  }

  /// Interprets a parsed flag value as a nullable boolean.
  ///
  /// The custom [_parseArgs] stores a bare `--flag` as the bool `true`, but
  /// `--flag=false` (or `--flag false`) as the STRING `'false'`/`'true'`.
  /// A plain `as bool?` cast on the string form throws (#2125), so this
  /// helper accepts both shapes and returns null for anything that is not a
  /// recognizable boolean (so the caller's config default applies).
  bool? _asBool(dynamic value) {
    if (value is bool) return value;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      if (normalized == 'true') return true;
      if (normalized == 'false') return false;
      // #296 philosophy: never silently accept an unrecognized flag value —
      // warn so a typo like `--allow-forward-refs=yes` (which falls through
      // to the permissive default) is never mistaken for an explicit strict
      // opt-out.
      print(
        "⚠️  unrecognized boolean value '$value' for --allow-forward-refs; "
        'expected true or false — using the default.',
      );
    }
    return null;
  }

  /// Issue #2185: reject options the subcommand does not recognise.
  ///
  /// The entity subcommands parse args with the custom [_parseArgs], which
  /// stores every `--flag` into a map and never validates it — the handlers
  /// read only the keys they know, so an unrecognised option (a typo like
  /// `--knd=value_object`, or a removed flag like `--totally-bogus-flag`)
  /// was silently swallowed and the command exited 0 as if it were never
  /// passed. This guard names each offending flag and bails with the usage
  /// exit code, pointing at the subcommand's `--help`. [parsed] keys are the
  /// normalised (dash→underscore) flag names; `rest` (bare positionals) is
  /// left to the handler, which is the only reader of positional arguments.
  ///
  /// Malformed dash-prefixed tokens and an explicit `--rest` option are
  /// recorded by [_parseArgs] under [_invalidTokenKey]; they never appear as
  /// a normal key, so bare positionals stay valid while those tokens are
  /// still reported here.
  void _rejectUnknownFlags(
    Map<String, dynamic> parsed,
    Set<String> allowed,
    String subcommand,
  ) {
    final unknown = <String>[];
    final invalidTokens = parsed[_invalidTokenKey];
    if (invalidTokens is String) {
      unknown.add(invalidTokens);
    } else if (invalidTokens is List) {
      unknown.addAll(invalidTokens.map((e) => e.toString()));
    }
    for (final key in parsed.keys) {
      if (key == _invalidTokenKey || key == 'rest') continue;
      if (!allowed.contains(key)) {
        unknown.add('--${key.replaceAll('_', '-')}');
      }
    }
    if (unknown.isEmpty) return;
    print(
      'Error: unknown option(s) for `zfa entity $subcommand`: '
      '${unknown.join(', ')}.',
    );
    print(
      ExitProtocol.fixLine(
        'remove the unknown option(s) and run `zfa entity $subcommand '
        '--help` for the supported flags',
      ),
    );
    _bail(ExitProtocol.usage);
  }

  Map<String, dynamic> _parseArgs(List<String> args) {
    final result = <String, dynamic>{};
    String? currentKey;

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg.startsWith('--')) {
        final parts = arg.substring(2).split('=');
        final rawKey = parts[0];
        final key = rawKey.replaceAll('-', '_');
        if (key == 'rest') {
          // An explicit `--rest` is an option, not a bare positional. Record
          // it for the guard instead of letting the `rest` exemption swallow
          // it (a `--rest=ignored` typo must be a usage error).
          _addValue(result, _invalidTokenKey, '--$rawKey');
          currentKey = null;
          continue;
        }
        currentKey = key;
        if (parts.length > 1) {
          final value = parts.sublist(1).join('=');
          _addValue(result, key, value);
        } else if (i + 1 < args.length && !args[i + 1].startsWith('-')) {
          _addValue(result, key, args[++i]);
        } else {
          result[key] = true;
        }
      } else if (arg.startsWith('-') && arg.length == 2) {
        final key = _shortFlagToKey(arg[1]);
        currentKey = key;
        if (i + 1 < args.length && !args[i + 1].startsWith('-')) {
          _addValue(result, key, args[++i]);
        } else {
          result[key] = true;
        }
      } else if (arg.startsWith('-') && arg.length > 2) {
        // `-nn`, `-abc`, ... are not valid two-character short options. This
        // token used to fall into `rest` (when no option preceded it) or into
        // that option's value list (when one had), where the allow-set check
        // could not see it. Record it for the guard; a lone `-` (length 1)
        // stays a bare positional.
        _addValue(result, _invalidTokenKey, arg);
        currentKey = null;
      } else {
        if (currentKey != null) {
          _addValue(result, currentKey, arg);
        } else {
          _addValue(result, 'rest', arg);
        }
      }
    }
    return result;
  }

  void _addValue(Map<String, dynamic> result, String key, String value) {
    if (result.containsKey(key)) {
      final existing = result[key];
      if (existing is List<String>) {
        existing.add(value);
      } else if (existing is List) {
        result[key] = [...existing.map((e) => e.toString()), value];
      } else {
        result[key] = [existing.toString(), value];
      }
    } else {
      result[key] = value;
    }
  }

  String _shortFlagToKey(String flag) {
    const mapping = {
      'n': 'name',
      'o': 'output',
      'p': 'package',
      'f': 'field',
      'F': 'fields',
    };
    return mapping[flag] ?? flag;
  }

  List<FieldDefinition> _parseFields(dynamic fieldStrings) {
    if (fieldStrings == null) return [];

    final fields = <FieldDefinition>[];
    List<String> fieldList;
    if (fieldStrings is List<String>) {
      fieldList = fieldStrings;
    } else if (fieldStrings is String) {
      fieldList = [fieldStrings];
    } else {
      return fields;
    }

    for (final group in fieldList) {
      final parts = _smartSplit(group);
      for (final part in parts) {
        try {
          final parsed = FieldDefinition.parse(part);
          // Issue #1270: recognize built-in primitive aliases in the field
          // TYPE (`Boolean` → `bool`) BEFORE validation/emission so
          // primitives are emitted directly as Dart built-ins instead of
          // being rejected as unresolvable custom entity references. The
          // alias rewrite applies to the parsed type only — field names and
          // JSON wire names are untouched, and non-primitive resolution is
          // unchanged.
          fields.add(
            parsed.copyWith(
              type: EntityUtils.normalizePrimitiveTypeAliases(parsed.type),
            ),
          );
        } catch (e, st) {
          st.toString();

          print('Warning: $e');
        }
      }
    }
    return fields;
  }

  /// Dart reserved words (contextual + built-in) that cannot be used as a
  /// field identifier in generated entity source. Issue #303: when a user
  /// writes `--field in:String` the CLI used to emit `String get in;` —
  /// invalid Dart — and `zfa build` later failed with
  /// `'in' can't be used as an identifier because it's a keyword.`
  ///
  /// The intended workflow for a Dart-keyword JSON wire name is to pick a
  /// Dart-safe field name and remap the wire name via `:json=<wire>`
  /// (e.g. `in_:String:json=in`). [_findBareKeywordFields] refuses the
  /// bare-keyword form up front with an actionable error.
  /// Dart hard-reserved words that CANNOT be used as a field identifier.
  /// Built-in identifiers (dynamic, deferred, external, etc.) and contextual
  /// keywords/modifiers (base, sealed, when, record, view, etc.) are legal
  /// field names — only hard reserved words are rejected.
  /// See: https://dart.dev/language/keywords
  static const Set<String> _dartKeywords = {
    // Hard reserved words — cannot be identifiers.
    'abstract', 'as', 'assert', 'break', 'case', 'catch', 'class', 'const',
    'continue', 'covariant', 'default', 'do', 'else',
    'enum', 'export', 'extends', 'false', 'final', 'finally',
    'for', 'if', 'implements', 'import', 'in', 'interface', 'is', 'late',
    'library', 'mixin', 'new', 'null', 'part', 'rethrow', 'return', 'static',
    'super', 'switch', 'this', 'throw', 'true', 'try', 'var', 'void',
    'while', 'with',
  };

  bool _isDartKeyword(String name) => _dartKeywords.contains(name);

  /// Maps a raw JSON wire key to a Dart-safe (name, jsonName) pair.
  ///
  /// Rules (issue #303):
  /// - Dart keyword (`in`, `required`, ...): Dart name = `<key>_`, jsonName
  ///   = `<key>` (preserves the wire contract while keeping the Dart source
  ///   compilable). Example: `in` -> (`in_`, `in`).
  /// - Leading underscore (`_and`, `_or`): Dart name = `<key>` without the
  ///   leading underscore (a leading `_` would mark the member private),
  ///   jsonName = `<key>`. Example: `_and` -> (`and`, `_and`).
  /// - Anything else: returned as-is with a null jsonName (no `@JsonKey`
  ///   needed — the Dart name already matches the wire name).
  ///
  /// Used by `zfa entity from-json` (which has no field-string syntax to
  /// lean on) so that JSON payloads carrying Dart-keyword or `_`-prefixed
  /// keys produce compilable entities with the correct wire names.
  ({String dartName, String? jsonName}) _resolveFieldName(String jsonKey) {
    if (_isDartKeyword(jsonKey)) {
      return (dartName: '${jsonKey}_', jsonName: jsonKey);
    }
    if (jsonKey.startsWith('_') && jsonKey.length > 1) {
      return (dartName: jsonKey.substring(1), jsonName: jsonKey);
    }
    return (dartName: jsonKey, jsonName: null);
  }

  /// Issue #303 guard: refuses field definitions whose Dart name is a raw
  /// Dart keyword AND that do not carry an explicit `jsonName`. The user
  /// must use the `name:type:json=<wire>` syntax (e.g. `in_:String:json=in`)
  /// so the generated source stays compilable and the wire name is
  /// preserved. Returns the list of offending field definitions.
  List<FieldDefinition> _findBareKeywordFields(List<FieldDefinition> fields) {
    return fields
        .where((f) => f.jsonName == null && _isDartKeyword(f.name))
        .toList();
  }

  /// Pretty-prints a single field for success messages, appending
  /// `(json: '<wire>')` when the field carries an explicit json wire name
  /// (issue #303 — makes the remap visible to the caller).
  String _formatFieldDisplay(FieldDefinition field) {
    final base = '${field.name}: ${field.fullType}';
    if (field.jsonName != null && field.jsonName != field.name) {
      return "$base (json: '${field.jsonName}')";
    }
    return base;
  }

  List<String> _asStringList(dynamic value) {
    if (value == null) return [];
    final List<String> result = [];
    if (value is List) {
      for (final item in value) {
        result.addAll(_smartSplit(item.toString()));
      }
    } else if (value is String) {
      result.addAll(_smartSplit(value));
    }

    return result.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  }

  List<String> _smartSplit(String input) {
    final parts = <String>[];
    var depth = 0;
    var current = <String>[];

    for (final char in input.split('')) {
      if (char == '<') depth++;
      if (char == '>') depth--;
      if (char == ',' && depth == 0) {
        if (current.join().trim().isNotEmpty) {
          parts.add(current.join().trim());
        }
        current = <String>[];
      } else {
        current.add(char);
      }
    }
    if (current.join().trim().isNotEmpty) {
      parts.add(current.join().trim());
    }
    return parts;
  }

  Map<String, dynamic> _parseJsonContent(String content) {
    return Map<String, dynamic>.from(
      const JsonDecoder().convert(content) as Map,
    );
  }

  List<FieldDefinition> _extractFieldsFromJson(Map<String, dynamic> json) {
    final fields = <FieldDefinition>[];
    for (final entry in json.entries) {
      final key = entry.key;
      final value = entry.value;
      final isNullable = key.endsWith('?');
      final rawKey = isNullable ? key.substring(0, key.length - 1) : key;

      // Issue #303: a JSON key may be a Dart keyword (`in`, `required`) or
      // carry a leading underscore (`_and`, `_or`) — neither is a valid
      // Dart identifier. Resolve to a Dart-safe (name, jsonName) pair so
      // the generated source compiles AND the wire contract is preserved.
      final resolved = _resolveFieldName(rawKey);
      final fieldName = resolved.dartName;
      final jsonName = resolved.jsonName;

      String type;
      if (value is Map<String, dynamic>) {
        final nestedName = NamingUtils.toPascalCase(fieldName);
        type = '\$$nestedName';
      } else if (value is List && value.isNotEmpty && value.first is Map) {
        final nestedName = NamingUtils.toPascalCase(_singularize(fieldName));
        type = 'List<\$$nestedName>';
      } else {
        type = _inferType(value);
      }

      fields.add(
        FieldDefinition(
          name: fieldName,
          type: type,
          nullable: isNullable || value == null,
          jsonName: jsonName,
        ),
      );
    }
    return fields;
  }

  String _inferType(dynamic value) {
    if (value == null) return 'dynamic';
    if (value is String) {
      return DateTime.tryParse(value) != null ? 'DateTime' : 'String';
    }
    if (value is int) return 'int';
    if (value is double) return 'double';
    if (value is bool) return 'bool';
    if (value is List) return 'List<dynamic>';
    return 'dynamic';
  }

  String _singularize(String s) {
    if (s.endsWith('ies')) return '${s.substring(0, s.length - 3)}y';
    if (s.endsWith('es')) return s.substring(0, s.length - 2);
    if (s.endsWith('s')) return s.substring(0, s.length - 1);
    return s;
  }

  Future<void> _runBuild() async {
    final process = await Process.start('dart', [
      'run',
      'build_runner',
      'build',
      '--delete-conflicting-outputs',
    ], mode: ProcessStartMode.inheritStdio);

    final exitCode = await process.exitCode;
    if (exitCode != 0) exit(exitCode);
  }

  Future<void> _runFormat() async {
    // Issue #1506: the format scope is the generated entity output tree —
    // the ONLY place this command writes Dart sources (create, add-field,
    // enum and from-json all target fixedEntityOutput). The previous
    // `dart format .` swept the whole package tree (test/, bin/, tool/,
    // corpus/, examples/) and, in a project without package resolution,
    // spammed per-file `Package resolution error` warnings while
    // rewriting hundreds of unrelated files. FormatRunner additionally
    // enforces `dart pub get --no-example` before any formatter run and
    // skips with a single actionable warning when resolution cannot be
    // established.
    final runner = _formatRunner ?? FormatRunner();
    final result = await runner.formatPaths([
      fixedEntityOutput,
    ], workingDirectory: _projectRootPath);
    if (result.pubGetRan) {
      // The enforcement is a real side effect in a consumer project (it
      // can rewrite pubspec.lock and touch the network) — name it so the
      // mutation is observable instead of silent.
      print(
        'ℹ️  resolved dependencies with `dart pub get --no-example` '
        'before formatting.',
      );
    }
    final output = result.output?.trim();
    if (output != null && output.isNotEmpty) {
      // The `Formatted N files (M changed)` summary (and any formatter
      // error) reached the console through the previous inheritStdio
      // path; carry it through instead of dropping it.
      print(output);
    }
    if (result.warning != null) {
      print('⚠️  ${result.warning}');
    } else if (result.exitCode != 0) {
      print('⚠️  dart format exited ${result.exitCode} for $fixedEntityOutput');
    }
  }

  Future<void> _handleBuild(List<String> subArgs) async {
    final args = ['run', 'build_runner', 'build'];
    if (subArgs.contains('--clean') || subArgs.contains('-c')) {
      args.insert(2, '--delete-conflicting-outputs');
    }
    if (subArgs.contains('--force')) {
      args.addAll(['--build-filter=**']);
    }
    final process = await Process.start(
      'dart',
      args,
      mode: ProcessStartMode.inheritStdio,
    );
    final exitCode = await process.exitCode;
    if (exitCode != 0) {
      throw Exception('Build failed with exit code $exitCode');
    }
  }

  Future<void> _handleWatch() async {
    final process = await Process.start('dart', [
      'run',
      'build_runner',
      'watch',
      '--delete-conflicting-outputs',
    ], mode: ProcessStartMode.inheritStdio);
    final exitCode = await process.exitCode;
    if (exitCode != 0) {
      throw Exception('Watch failed with exit code $exitCode');
    }
  }

  /// Every `part '<uri>';` [src] declares, outside comments.
  static List<String> _declaredPartUris(String src) => RegExp(
    r"^\s*part\s+'([^']+)'\s*;",
    multiLine: true,
  ).allMatches(stripComments(src)).map((m) => m.group(1)!).toList();

  Future<void> _handleValidate(List<String> subArgs) async {
    // Scan entity dirs for missing generated files
    final dir = Directory(fixedEntityOutput);
    if (!await dir.exists()) {
      print('No entities found at $fixedEntityOutput');
      return;
    }
    int issues = 0;
    await for (final entity in dir.list()) {
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      final mainFile = File(p.join(entity.path, '$name.dart'));
      if (!await mainFile.exists()) continue;
      final content = await mainFile.readAsString();
      // The shared part a zorphy-annotated source declares, at the path
      // build_runner writes it (the source's own path under `_br_/`).
      if (declaresZorphyArchetype(content)) {
        final library = p.relative(mainFile.path);
        final part = File(sharedPartPath(library));
        if (!await part.exists()) {
          print('  MISSING: ${p.relative(part.path)}');
          issues++;
        }
      }
      // A `.g.dart` is owed only when the source declares one.
      for (final uri in _declaredPartUris(content)) {
        if (!uri.endsWith('.g.dart')) continue;
        final g = File(p.join(entity.path, uri));
        if (!await g.exists()) {
          print('  MISSING: $uri');
          issues++;
        }
      }
    }
    if (issues == 0) {
      print('✅ All entity files valid');
    } else {
      print('❌ $issues issue(s) found — run zfa build');
      throw Exception('Validation failed with $issues issue(s)');
    }
  }

  Future<void> _handleCli(List<String> subArgs) async {
    if (subArgs.isEmpty) {
      // Issue #1059: bare `zfa entity cli` printed usage and returned without
      // setting exitCode — a command that did nothing exited 0. Usage errors
      // go to stderr with exit 64 and the ❌ banner (the #1039 fleet sweep
      // convention shared with reportSubcommandUsage in
      // base_plugin_command.dart) — a bare usage line with no error banner
      // is the lying-success family bug #1107 pins.
      stderr.writeln('❌ Usage: zfa entity cli <EntityName>');
      stderr.writeln('   Run `zfa entity cli --help` for the full contract.');
      exitCode = ExitProtocol.usage;
      return;
    }
    // Delegate to the CliGeneratorPlugin which handles writing + receipts.
    final runner = CommandRunner<void>('zfa-entity-cli', 'cli generator');
    runner.addCommand(CliGeneratorPlugin(outputDir: 'lib/src').createCommand());
    await runner.run(['cli', ...subArgs]);
  }

  void _printHelp() {
    print('''
zfa entity - Zorphy Entity Generation Commands

USAGE:
  zfa entity <subcommand> [options]

SUBCOMMANDS:
  create      Create a new Zorphy entity with fields
  new         Quick-create a simple entity (basic defaults)
  enum        Create a new Zorphy enum
  add-field   Add field(s) to an existing entity
  rename-field Rename a field (schema evolution, issue #815)
  evolve      Apply a schema evolution plan (issue #815)
  remove      Remove an entity and write a tombstone receipt (issue #1429)
  delete      Alias of remove
  from-json   Create entity from JSON file
  list        List all Zorphy entities
  build       Run build_runner build (with optional --clean, --force)
  watch       Run build_runner watch (live rebuild on changes)
  validate    Check entity dirs for missing generated files
  cli         Generate a standardized CLI command for an entity (FR-011)

CREATE COMMAND:
  zfa entity create -n <Name> [options]
  Options:
    -n, --name              Entity name (required)
        --output            Ignored in v5 (entities always generate under lib/src/domain/entities)
    --json                  Enable JSON serialization (default: true)
    --filter                Enable type-safe filters
    --copywith-fn           Function-based copyWith
    --compare               Enable compareTo (default: true)
    --sealed                Create sealed class
    --non-sealed            Create non-sealed class
    --type-key <key>        Custom JSON key for polymorphic dispatch (default: __typename)
    --subtype-wire-value    Custom wire value for this subtype in polymorphic JSON
    --field                 Add field "name:type"
    -F, --fields            Add multiple fields "name:type,name:type"
    --extends               Interface to extend
    --subtypes              Explicit subtypes, e.g. "Admin:1,Guest:2"
                            Each entry is name:wireValue. Used with
                            --type-key for polymorphic dispatch.
    --generate-subs         Generate subtype files
    --kind=<entity|value_object>
                            Semantic kind. value_object marks an immutable
                            composition type: no id required and `zfa make`
                            generates no repository/usecase/controller/
                            presenter for it.
    --allow-forward-refs    Accept forward references (field types created later).
                            This is the DEFAULT since #2125 — a parent entity can
                            reference a nested entity that is created immediately
                            afterwards without reordering the commands. Pass
                            `--allow-forward-refs=false` to require referenced
                            types to exist on disk at creation time.
                            For types that are NEVER entities (external classes
                            like plugin wrappers), use the `!Type` prefix
                            instead (see FIELD SYNTAX below).

ADD-FIELD COMMAND:
  zfa entity add-field -n <Name> [options]
  Options:
    -n, --name              Entity name (required)
    --field                 Add field "name:type"
    -F, --fields            Add multiple fields "name:type,name:type"
    --allow-forward-refs    Accept forward references (field types created later).
                            This is the DEFAULT since #2125. Pass
                            `--allow-forward-refs=false` to require referenced
                            types to exist on disk at add-field time.
                            For types that are NEVER entities (external classes
                            like plugin wrappers), use the `!Type` prefix
                            instead (see FIELD SYNTAX below).

REMOVE COMMAND:
  zfa entity remove -n <Name>   (alias: delete)
  Deletes the entity scaffold (lib/src/domain/entities/<snake>/) and writes
  a tombstone receipt to .zfa/receipts/ (file entries action: 'delete') so
  `zfa proof check` treats the absence as provenance, not drift. When the
  scaffold is already gone but entity receipts remain (a hand-deleted
  mis-declared entity), the tombstone is still written — the documented
  recovery path from issue #1429, no hand-editing the provenance store.

FIELD SYNTAX:
  name:type                 Basic field, Dart name = JSON wire name
                            (e.g. `id:String`, `note:String?`)
  name:!type                External type - the `!` prefix marks a type as
                            external (non-entity, non-enum). The type name is
                            kept as-is (no `\$` prefix), on-disk validation is
                            skipped, and no entity/enum import is emitted.
                            Use for types that live outside the entity tree,
                            e.g. plugin wrappers (`WebUri`), SDK classes, etc.
                            Example:
                              url:!WebUri?              # external WebUri type
  name:type:json=<wire>     Dart name differs from the JSON wire name.
                            Required when the wire name is a Dart keyword
                            (`in`, `required`) or starts with `_`
                            (Vendure `_and` / `_or`). Emits
                            `@JsonKey(name: '<wire>')` on the getter so
                            json_serializable serializes with the wire name.
                            Examples:
                              in_:String:json=in            # `in` wire key
                              and:ProductFilterParameter:json=_and
                              required:ConfigArgDef:json=required

  The same syntax is accepted by `--field` (single) and `-F/--fields`
  (comma-separated). `zfa entity from-json` resolves Dart-keyword and
  `_`-prefixed JSON keys automatically (no manual `:json=` needed).

EXAMPLES:
  zfa entity create -n User --field id:String --field name:String
  zfa entity create -n Product --field name:String --field price:double --filter
  zfa entity create -n ChatMessage --field id:String --field role:ChatMessageRole
    --field content:String --field timestamp:DateTime
  zfa entity create -n ParserConfig --kind=value_object
    --field separator:String --field trimWhitespace:bool
  # Forward reference is accepted by default since #2125 — a parent can be
  # created before its nested entity (the nested entity is created next):
  zfa entity create -n PriceCheckRun
    --field id:String? --field 'results:List<PriceCheckRetailerResult>'
  # Vendure-style filter parameter with nested _and/_or composition:
  zfa entity create -n ProductFilterParameter
    --field and:ProductFilterParameter:json=_and
    --field or:ProductFilterParameter:json=_or
  # External (non-entity) type - no \$ prefix, no import, no validation:
  zfa entity create -n JsAlertRequest --kind=value_object
    --field url:!WebUri? --field message:String?
  # IdOperators with `in` (Dart keyword) remapped to `in_`:
  zfa entity create -n IdOperators --field in_:String:json=in --field eq:String
  zfa entity enum -n Status --value pending,active,completed
  zfa entity add-field -n User --field email:String?
  zfa entity list

NOTES:
  - Entities always live under lib/src/domain/entities in Zuraffa v5.
  - Legacy --output values are accepted for compatibility but ignored.
  - Raw Dart-keyword field names (e.g. `--field in:String`) are rejected;
    remap with `:json=<wire>` so the generated source compiles.

For more information, visit: https://github.com/arrrrny/zorphy
''');
  }
}

/// SPEC 917: the embedded-mode unwind sentinel — thrown by [_bail] when the
/// command does NOT own the process, so the failure unwinds through the
/// switch to [execute]'s `on _EntityBail` handler instead of a raw `exit()`
/// killing the host isolate (the embedding runner reads `exitCode`).
final class _EntityBail implements Exception {
  _EntityBail(this.code);

  final int code;

  @override
  String toString() => '_EntityBail($code)';
}
