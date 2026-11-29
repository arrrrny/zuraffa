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

    test('emits di/<entity>_module.dart registering the descriptor', () async {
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
  });
}
