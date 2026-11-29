import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/src/core/generator_options.dart';
import 'package:zuraffa/src/models/generator_config.dart';
import 'package:zuraffa/src/plugins/di/di_plugin.dart';

/// Issue #2254 — follow-up to #2247 (ZFA-017).
///
/// #2247 emits `di/<entity>_module.dart` with
/// `register<Entity>Module(ZfaTypeRegistry registry)`, but nothing called it:
/// `di/index.dart`'s `setupDependencies(getIt)` only emitted `registerAll*` /
/// `registerSimulationBindings`, and no template constructed a
/// `ZfaTypeRegistry`. So `ZfaStore(registry: ...).backend<T>()` still threw
/// `No ZorphyEntityDescriptor registered for T` unless the app hand-wired the
/// registry.
///
/// These tests pin the connection in the generated composition root:
///   (a) `di/index.dart` constructs a `ZfaTypeRegistry` and registers it into
///       GetIt so the app's `ZfaStore` can reach it;
///   (b) `setupDependencies` calls `register<Entity>Module(registry)` for every
///       emitted module.
void main() {
  late Directory tempDir;
  late String outputDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('zfa_2254_');
    outputDir = Directory('${tempDir.path}/lib/src').path;
  });

  tearDown(() async {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  /// Writes a `@ZorphyEntity` fixture at the canonical path so the module is
  /// emitted (the precondition for `<Entity>descriptor` to exist).
  Future<void> writeZorphyEntity() async {
    final file = File('$outputDir/domain/entities/product/product.dart');
    await file.create(recursive: true);
    await file.writeAsString(
      "import 'package:zorphy_annotation/zorphy_annotation.dart';\n\n"
      '@ZorphyEntity(principalKey: #id)\n'
      'abstract class \$Product {\n'
      '  String get id;\n'
      '}\n',
    );
  }

  Future<void> generateDi({bool force = true}) async {
    await DiPlugin(
      outputDir: outputDir,
      options: GeneratorOptions(dryRun: false, force: force),
    ).generate(
      GeneratorConfig(
        name: 'Product',
        methods: const ['get'],
        generateUseCase: true,
        generateDi: true,
        outputDir: outputDir,
      ),
    );
  }

  test('di/index.dart constructs a ZfaTypeRegistry and registers it into '
      'GetIt so ZfaStore can reach it', () async {
    await writeZorphyEntity();
    await generateDi();

    final index = File('$outputDir/di/index.dart').readAsStringSync();

    expect(
      index,
      contains('ZfaTypeRegistry'),
      reason: 'the composition root must construct the type registry (#2254)',
    );
    expect(
      index,
      contains('registerSingleton<ZfaTypeRegistry>'),
      reason:
          'the registry must be reachable from the app ZfaStore via GetIt '
          '(#2254)',
    );
  });

  test('setupDependencies calls register<Entity>Module(registry) for every '
      'emitted module', () async {
    await writeZorphyEntity();
    await generateDi();

    // The module is emitted by #2247.
    expect(
      File('$outputDir/di/product_module.dart').existsSync(),
      isTrue,
      reason: 'precondition: #2247 emits the per-entity module',
    );

    final index = File('$outputDir/di/index.dart').readAsStringSync();
    expect(
      index,
      contains('registerProductModule('),
      reason:
          'setupDependencies must invoke the emitted module, passing the '
          'registry (#2254)',
    );
  });

  test('the incremental (force:false) path connects the module seam exactly '
      'once on re-run', () async {
    // First pass (full regeneration) emits the module and writes the index.
    await writeZorphyEntity();
    await generateDi();

    // Second pass over the existing index takes the incremental
    // `_updateIndexFile` branch (force:false). The shared `moduleStatements`
    // feed that branch too (via `extraStatements`), and the duplicate-statement
    // no-op in `FunctionStatementAppendStrategy` must keep the re-run from
    // double-appending — so each statement appears exactly once.
    await generateDi(force: false);

    final index = File('$outputDir/di/index.dart').readAsStringSync();

    expect(
      _countOccurrences(index, 'final registry = ZfaTypeRegistry();'),
      1,
      reason:
          'the registry construction must appear exactly once after a '
          'force:false re-run (#2254)',
    );
    expect(
      _countOccurrences(index, 'registerSingleton<ZfaTypeRegistry>'),
      1,
      reason:
          'the registry registration must appear exactly once after a '
          'force:false re-run (#2254)',
    );
    expect(
      _countOccurrences(index, 'registerProductModule(registry);'),
      1,
      reason:
          'the module invocation must appear exactly once after a force:false '
          're-run (#2254)',
    );
  });
}

/// Number of non-overlapping occurrences of [needle] in [haystack].
int _countOccurrences(String haystack, String needle) =>
    needle.allMatches(haystack).length;
