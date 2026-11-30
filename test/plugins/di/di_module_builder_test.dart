import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/src/core/generator_options.dart';
import 'package:zuraffa/src/models/generator_config.dart';
import 'package:zuraffa/src/plugins/di/builders/di_module_builder.dart';
import 'package:zuraffa/src/plugins/di/di_plugin.dart';

void main() {
  group('DiModuleBuilder', () {
    test(
      'emits registry.register<Entity>(Entity.descriptor) via code_builder',
      () {
        final builder = const DiModuleBuilder();

        final content = builder.buildModuleFile(
          entityName: 'Product',
          entitySnake: 'product',
        );

        // The v8 contract: the di/ module registers the generated descriptor
        // into the ZfaTypeRegistry so generic ZfaStore/ZfaQuery surfaces can
        // resolve Product without naming it.
        expect(
          content,
          contains('registry.register<Product>(Product.descriptor)'),
        );
        // The module is a real, importable Dart library.
        expect(content, contains("import 'package:zuraffa/zuraffa.dart'"));
        expect(
          content,
          contains("import '../domain/entities/product/product.dart'"),
        );
        // No legacy StringBuffer-based emission — the builder is pure
        // code_builder, so the output carries the generated marker.
        expect(content, contains('GENERATED - DO NOT EDIT'));
      },
    );

    test('is idempotent — re-registering the identical descriptor is a no-op '
        'by ZfaTypeRegistry contract', () {
      final builder = const DiModuleBuilder();
      final content = builder.buildModuleFile(
        entityName: 'Product',
        entitySnake: 'product',
      );
      // A single register call — the registry itself dedups identical
      // descriptors, so the module must not guard/unregister.
      expect(content, isNot(contains('unregister')));
    });
  });

  group('DiPlugin entity module emission', () {
    late Directory tempDir;
    late String outputDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('zuraffa_di_module_');
      outputDir = Directory('${tempDir.path}/lib/src').path;
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    /// Writes the fixture entity at the canonical path the module imports.
    /// [zorphy] declares the `@ZorphyEntity` archetype — the precondition for
    /// `<Entity>descriptor` to exist.
    Future<void> writeEntity({bool zorphy = true}) async {
      final file = File('$outputDir/domain/entities/product/product.dart');
      await file.create(recursive: true);
      await file.writeAsString(
        zorphy
            ? "import 'package:zorphy_annotation/zorphy_annotation.dart';\n\n"
                  '@ZorphyEntity(principalKey: #id)\n'
                  'abstract class \$Product {\n'
                  '  String get id;\n'
                  '}\n'
            : 'class Product {\n'
                  '  final String id;\n'
                  '  const Product({required this.id});\n'
                  '}\n',
      );
    }

    test('emits di/<entity>_module.dart registering the descriptor', () async {
      await writeEntity();
      final plugin = DiPlugin(
        outputDir: outputDir,
        options: const GeneratorOptions(
          dryRun: false,
          force: false,
          verbose: false,
        ),
      );

      await plugin.generate(
        GeneratorConfig(
          name: 'Product',
          methods: const ['get'],
          generateUseCase: true,
          generateDi: true,
          outputDir: outputDir,
        ),
      );

      final moduleFile = File('$outputDir/di/product_module.dart');
      expect(moduleFile.existsSync(), isTrue);
      expect(
        moduleFile.readAsStringSync(),
        contains('registry.register<Product>(Product.descriptor)'),
      );
    });

    test('emits no module for a plain entity without @ZorphyEntity', () async {
      await writeEntity(zorphy: false);
      final plugin = DiPlugin(
        outputDir: outputDir,
        options: const GeneratorOptions(
          dryRun: false,
          force: true,
          verbose: false,
        ),
      );

      await plugin.generate(
        GeneratorConfig(
          name: 'Product',
          methods: const ['get'],
          generateDi: true,
          outputDir: outputDir,
        ),
      );

      // `Product.descriptor` only exists on a Zorphy entity — emitting the
      // module for a plain one emits code that cannot compile.
      expect(
        File('$outputDir/di/product_module.dart').existsSync(),
        isFalse,
        reason: 'a plain entity has no descriptor to register',
      );
    });

    test(
      '#512: the emitted module imports the flavor-resolved core barrel',
      () async {
        await writeEntity();
        final plugin = DiPlugin(
          outputDir: outputDir,
          options: const GeneratorOptions(
            dryRun: false,
            force: true,
            verbose: false,
          ),
        );

        // Pure-Dart target: pubspec without `flutter:` → zuraffa core.
        await File('${tempDir.path}/pubspec.yaml').writeAsString('''
name: di_module_pure_dart_fixture
environment:
  sdk: ^3.11.0
''');
        await plugin.generate(
          GeneratorConfig(
            name: 'Product',
            methods: const ['get'],
            generateDi: true,
            outputDir: outputDir,
          ),
        );
        final pureContent = File(
          '$outputDir/di/product_module.dart',
        ).readAsStringSync();
        expect(pureContent, contains("import 'package:zuraffa/zuraffa.dart';"));
        expect(
          pureContent,
          isNot(contains('zuraffa_flutter')),
          reason: 'pure-Dart targets must not reference zuraffa_flutter (#512)',
        );

        // Flutter target: pubspec with `flutter:` → zuraffa_flutter barrel.
        await File('${tempDir.path}/pubspec.yaml').writeAsString('''
name: di_module_flutter_fixture
environment:
  sdk: ^3.11.0
dependencies:
  flutter:
    sdk: flutter
  zuraffa_flutter: ^6.1.0
''');
        await plugin.generate(
          GeneratorConfig(
            name: 'Product',
            methods: const ['get'],
            generateDi: true,
            outputDir: outputDir,
          ),
        );
        final flutterContent = File(
          '$outputDir/di/product_module.dart',
        ).readAsStringSync();
        expect(
          flutterContent,
          contains("import 'package:zuraffa_flutter/zuraffa_flutter.dart';"),
        );
      },
    );

    test('removes a stale di/<entity>_module.dart when the entity becomes '
        'plain', () async {
      // Generate a module for an annotated Product, then replace the entity
      // with the plain fixture and generate again: the previous
      // product_module.dart still references the removed Product.descriptor
      // and would not compile, so the plain path must remove it.
      await writeEntity();
      final plugin = DiPlugin(
        outputDir: outputDir,
        options: const GeneratorOptions(
          dryRun: false,
          force: true,
          verbose: false,
        ),
      );
      final config = GeneratorConfig(
        name: 'Product',
        methods: const ['get'],
        generateDi: true,
        outputDir: outputDir,
      );

      await plugin.generate(config);
      final moduleFile = File('$outputDir/di/product_module.dart');
      expect(moduleFile.existsSync(), isTrue);

      // Entity becomes plain; a fresh generation must sweep the stale module.
      await writeEntity(zorphy: false);
      await plugin.generate(config);
      expect(
        moduleFile.existsSync(),
        isFalse,
        reason:
            'the obsolete module references a descriptor that no longer '
            'exists and must be removed',
      );
    });

    test('a plain entity whose source only mentions @ZorphyEntity in a '
        'comment emits no module', () async {
      // The raw-text check would match the comment and emit
      // Product.descriptor for a class that has none — the module would not
      // compile. Declaration-aware detection must skip it.
      final file = File('$outputDir/domain/entities/product/product.dart');
      await file.create(recursive: true);
      await file.writeAsString(
        '// Previously used @ZorphyEntity.\n'
        'class Product {\n'
        '  final String id;\n'
        '  const Product({required this.id});\n'
        '}\n',
      );
      final plugin = DiPlugin(
        outputDir: outputDir,
        options: const GeneratorOptions(
          dryRun: false,
          force: true,
          verbose: false,
        ),
      );

      await plugin.generate(
        GeneratorConfig(
          name: 'Product',
          methods: const ['get'],
          generateDi: true,
          outputDir: outputDir,
        ),
      );

      expect(
        File('$outputDir/di/product_module.dart').existsSync(),
        isFalse,
        reason: '@ZorphyEntity in a comment must not enable generation',
      );
    });

    test('--revert deletes di/<entity>_module.dart', () async {
      await writeEntity();
      final plugin = DiPlugin(
        outputDir: outputDir,
        options: const GeneratorOptions(
          dryRun: false,
          force: true,
          verbose: false,
        ),
      );
      final config = GeneratorConfig(
        name: 'Product',
        methods: const ['get'],
        generateDi: true,
        outputDir: outputDir,
      );

      await plugin.generate(config);
      final moduleFile = File('$outputDir/di/product_module.dart');
      expect(moduleFile.existsSync(), isTrue);

      await plugin.generate(
        GeneratorConfig(
          name: 'Product',
          methods: const ['get'],
          generateDi: true,
          revert: true,
          outputDir: outputDir,
        ),
      );
      expect(
        moduleFile.existsSync(),
        isFalse,
        reason: 'the revert sweep must remove the emitted module',
      );
    });
  });
}
