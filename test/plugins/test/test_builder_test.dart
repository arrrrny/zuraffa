import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:test/test.dart';
import 'package:zuraffa_core/src/core/context/file_system.dart';
import 'package:zuraffa/src/core/generator_options.dart';
import 'package:zuraffa/src/core/plugin_system/discovery_engine.dart';
import 'package:zuraffa/src/models/generator_config.dart';
import 'package:zuraffa/src/plugins/test/builders/test_builder.dart';

void main() {
  late Directory tempDir;
  late String projectRoot;
  late String outputDir;
  late TestBuilder builder;

  Future<void> writeSource(String relativePath, String content) async {
    final file = File(path.join(outputDir, relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('zuraffa_test_builder_');
    projectRoot = tempDir.path;
    outputDir = path.join(projectRoot, 'lib', 'src');
    await Directory(outputDir).create(recursive: true);
    await File(path.join(projectRoot, 'pubspec.yaml')).writeAsString('''
name: fixture_app
environment:
  sdk: ^3.11.0
''');

    final fileSystem = FileSystem.create(root: projectRoot);
    builder = TestBuilder(
      outputDir: outputDir,
      options: const GeneratorOptions(force: true),
      fileSystem: fileSystem,
      discovery: DiscoveryEngine(
        projectRoot: projectRoot,
        fileSystem: fileSystem,
      ),
    );
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test(
    'dependency fakes preserve members and use non-null typed defaults',
    () async {
      await writeSource(
        'domain/usecases/example/search_usecase.dart',
        'class SearchUseCase {}',
      );
      await writeSource('domain/entities/search_params/search_params.dart', '''
abstract class SearchParams {
  String get label;
  set label(String value);
}
''');
      await writeSource('domain/repositories/sample_repository.dart', '''
abstract class SampleRepository {
  Object objectValue();
  Future<Object> futureObject();
  CustomResult customValue();
  void positional(String value, [int count = 1]);
  void named({required String name, bool enabled = false});
}
''');

      final generated = await builder.generateCustom(
        GeneratorConfig(
          name: 'Search',
          domain: 'example',
          repo: 'Sample',
          paramsType: 'SearchParams',
          noEntity: true,
          outputDir: outputDir,
        ),
      );
      final content = generated.content!;

      expect(
        content,
        contains('class FakeSearchParams implements SearchParams'),
      );
      expect(content, contains('String get label'));
      expect(content, contains('set label(String value)'));
      expect(content, contains('return Object();'));
      expect(content, contains('return Future.value(Object());'));
      expect(
        content,
        contains(
          "throw UnimplementedError('No typed fake value for customValue')",
        ),
      );
      expect(
        content,
        contains('void positional(String value, [int count = 1])'),
      );
      expect(
        content,
        contains('void named({required String name, bool enabled = false})'),
      );
    },
  );

  test('emits a placeholder dependency fake instead of failing when source is '
      'missing', () async {
    await writeSource(
      'domain/usecases/example/search_usecase.dart',
      'class SearchUseCase {}',
    );

    // The builder degrades gracefully (see test_builder_helpers.dart
    // `_requireFakeClassForDependency`): when a dependency's source file is not
    // on disk, it emits a usable `Fake*` stub instead of aborting generation
    // with a StateError. Verify that contract rather than the old fail-loud one.
    final generated = await builder.generateCustom(
      GeneratorConfig(
        name: 'Search',
        domain: 'example',
        repo: 'Missing',
        noEntity: true,
        outputDir: outputDir,
      ),
    );

    final content = generated.content!;
    expect(
      content,
      contains('class FakeMissingRepository implements MissingRepository'),
    );
  });

  group('entity native-mock tests', () {
    Future<void> writeEntityFixture(String method) async {
      // generateForMethod resolves the usecase source by a method-specific
      // filename: the list methods map to `get_product_list_usecase.dart` /
      // `watch_product_list_usecase.dart`, everything else to
      // `<method>_product_usecase.dart` (#2187 regression coverage needs the
      // real file so generation is not skipped as missing-dependency).
      final useCaseFileName = switch (method) {
        'getList' || 'list' => 'get_product_list_usecase.dart',
        'watchList' => 'watch_product_list_usecase.dart',
        _ => '${method}_product_usecase.dart',
      };
      await writeSource(
        'domain/entities/product/product.dart',
        'class Product { String uuid = "1"; bool active = false; }',
      );
      await writeSource(
        'domain/repositories/product_repository.dart',
        'abstract class ProductRepository {}',
      );
      await writeSource(
        'domain/usecases/product/$useCaseFileName',
        'class ${method[0].toUpperCase()}${method.substring(1)}ProductUseCase {}',
      );
      await writeSource(
        'data/datasources/product/product_datasource.dart',
        'abstract class ProductDataSource {}',
      );
      await writeSource(
        'data/datasources/product/product_mock_datasource.dart',
        'class ProductMockDataSource {}',
      );
      await writeSource(
        'data/mock/product_mock_data.dart',
        'class ProductMockData {}',
      );
      await writeSource(
        'data/repositories/data_product_repository.dart',
        'class DataProductRepository {}',
      );
    }

    GeneratorConfig config() => GeneratorConfig(
      name: 'Product',
      repo: 'Product',
      idField: 'uuid',
      idFieldType: 'String',
      queryField: 'active',
      queryFieldType: 'bool',
      outputDir: outputDir,
    );

    test(
      'uses the identity field for CRUD ids and query type for toggle',
      () async {
        for (final method in ['update', 'toggle', 'delete']) {
          await writeEntityFixture(method);
          final generated = await builder.generateForMethod(config(), method);
          final content = generated.content!;

          expect(content, contains('id: tProduct.uuid'));
          expect(content, isNot(contains('id: tProduct.active')));
          if (method == 'toggle') {
            expect(content, contains('field: ProductFields.active'));
            expect(content, contains('value: true'));
          }
        }
      },
    );

    test('awaits watch refresh and checks signal failures', () async {
      await writeEntityFixture('watch');
      final generated = await builder.generateForMethod(config(), 'watch');
      final content = generated.content!;

      expect(content, contains('await Future.delayed(Duration.zero)'));
      expect(content, contains('expect(result.value.isFailure, true)'));
      expect(content, contains('WatchUseCaseIntent<QueryParams<Product>>'));
      expect(content, isNot(contains('throwsA(')));
    });

    test(
      'skips generation when native mock infrastructure is missing',
      () async {
        await writeEntityFixture('get');
        await File(
          path.join(outputDir, 'data', 'mock', 'product_mock_data.dart'),
        ).delete();

        final generated = await builder.generateForMethod(config(), 'get');

        expect(generated.action, 'skipped');
      },
    );

    // #2187: the generated usecase test must analyze warning-clean. It only
    // ever instantiates the concrete Data<Entity>Repository, so the abstract
    // domain/repositories/<e>_repository.dart import is unused; and the
    // getList/watchList params expression is a bare ListQueryParams<Entity>()
    // that never references the t<Entity> sample local.
    test(
      '#2187 omits the unused abstract-repository import for every method',
      () async {
        for (final method in [
          'get',
          'getList',
          'create',
          'update',
          'toggle',
          'delete',
        ]) {
          await writeEntityFixture(method);
          final generated = await builder.generateForMethod(config(), method);
          final content = generated.content!;

          expect(
            content,
            isNot(contains('domain/repositories/product_repository.dart')),
            reason: '$method must not import the abstract repository',
          );
          // The concrete data repository import stays.
          expect(
            content,
            contains('data/repositories/data_product_repository.dart'),
          );
        }
      },
    );

    test(
      '#2187 declares t<Entity> only when the method references it',
      () async {
        for (final method in ['getList', 'watchList']) {
          await writeEntityFixture(method);
          final generated = await builder.generateForMethod(config(), method);
          final content = generated.content!;

          expect(
            content,
            isNot(contains('final tProduct')),
            reason: '$method never references the t<Entity> sample local',
          );
        }

        for (final method in ['get', 'create', 'update', 'toggle', 'delete']) {
          await writeEntityFixture(method);
          final generated = await builder.generateForMethod(config(), method);
          final content = generated.content!;

          expect(
            content,
            contains('final tProduct'),
            reason: '$method references the t<Entity> sample local',
          );
        }
      },
    );

    // #2498: the Throwing fake must mirror the datasource interface the same
    // config generates. It used to declare a fixed eight-method superset:
    // toggle/watch/watchList were emitted on an interface that had dropped
    // them, and delete returned Future<Map<String, dynamic>> against the
    // interface's Future<void> (an invalid_override, not just noise).
    test(
      '#2498 throwing fake mirrors exactly the declared interface',
      () async {
        await writeEntityFixture('get');
        await writeSource(
          'data/datasources/product/product_datasource.dart',
          '''
abstract class ProductDataSource {
  Future<Product> get(QueryParams<Product> params);
  Future<List<Product>> getList(ListQueryParams<Product> params);
  Future<Product> create(Product product);
  Future<Product> update(UpdateParams<String, ProductPatch> params);
  Future<void> delete(DeleteParams<String> params);
}
''',
        );

        final generated = await builder.generateForMethod(
          GeneratorConfig(
            name: 'Product',
            repo: 'Product',
            idField: 'uuid',
            idFieldType: 'String',
            queryField: 'active',
            queryFieldType: 'bool',
            methods: const ['get', 'getList', 'create', 'update', 'delete'],
            outputDir: outputDir,
          ),
          'get',
        );
        final content = generated.content!;
        final fake = content.substring(
          content.indexOf('class ThrowingProductDataSource'),
          content.indexOf('void main()'),
        );

        for (final method in ['get', 'getList', 'create', 'update', 'delete']) {
          expect(fake, contains('$method('), reason: '$method is declared');
        }
        for (final method in ['toggle', 'watch', 'watchList', 'list']) {
          expect(
            fake,
            isNot(contains('$method(')),
            reason: '$method is not on the interface',
          );
        }
        // Signature parity, not only name parity: the interface's delete is
        // Future<void>, so the fake's must be too.
        expect(fake, contains('Future<void> delete('));
        expect(fake, isNot(contains('Future<Map<String, dynamic>> delete(')));
      },
    );

    test(
      '#2498 an interface method absent from the old superset is emitted',
      () async {
        await writeEntityFixture('get');
        await writeSource(
          'data/datasources/product/product_datasource.dart',
          '''
abstract class ProductDataSource {
  Future<Product> get(QueryParams<Product> params);
  Future<List<Product>> list(NoParams params);
}
''',
        );

        final generated = await builder.generateForMethod(
          GeneratorConfig(
            name: 'Product',
            repo: 'Product',
            idField: 'uuid',
            idFieldType: 'String',
            queryField: 'active',
            queryFieldType: 'bool',
            methods: const ['get', 'list'],
            outputDir: outputDir,
          ),
          'get',
        );
        final content = generated.content!;
        final fake = content.substring(
          content.indexOf('class ThrowingProductDataSource'),
          content.indexOf('void main()'),
        );

        expect(fake, contains('Future<List<Product>> list(NoParams params)'));
        expect(fake, isNot(contains('toggle(')));
        expect(fake, isNot(contains('watchList(')));
      },
    );
  });
}
