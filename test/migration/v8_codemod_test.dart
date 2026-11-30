import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

void main() {
  group('V8Codemod', () {
    late Directory tmpDir;

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('v8_codemod_test_');
      Directory(p.join(tmpDir.path, 'lib')).createSync(recursive: true);
    });

    tearDown(() async {
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    });

    test('migrates a v7 use case to context-last v8 shape', () async {
      final file = File(p.join(tmpDir.path, 'lib', 'get_user_usecase.dart'));
      file.writeAsStringSync(_v7UseCase);

      final codemod = V8Codemod();
      final report = await codemod.run(projectDir: tmpDir.path);

      final migrated = file.readAsStringSync();
      expect(migrated, contains('ZfaContext ctx'));
      expect(migrated, contains('extends UseCase'));
      expect(migrated, isNot(contains('BackgroundUseCase')));
      expect(report.manualItems, isEmpty);
      expect(report.filesChanged, contains('lib/get_user_usecase.dart'));
    });

    test('migrates a v7 stream use case to WatchUseCase', () async {
      final file = File(p.join(tmpDir.path, 'lib', 'watch_count_usecase.dart'));
      file.writeAsStringSync(_v7StreamUseCase);

      final codemod = V8Codemod();
      await codemod.run(projectDir: tmpDir.path);

      final migrated = file.readAsStringSync();
      expect(migrated, contains('extends WatchUseCase'));
      expect(migrated, isNot(contains('StreamUseCase')));
    });

    test(
      'replaces a v7 background use case with the v8 UseCase family',
      () async {
        final file = File(
          p.join(tmpDir.path, 'lib', 'sync_items_usecase.dart'),
        );
        file.writeAsStringSync(_v7BackgroundUseCase);

        final codemod = V8Codemod();
        await codemod.run(projectDir: tmpDir.path);

        final migrated = file.readAsStringSync();
        expect(migrated, isNot(contains('BackgroundUseCase')));
        expect(migrated, contains('extends UseCase'));
      },
    );

    test('moves a standalone mock map to ZfaStore.backend wiring', () async {
      final file = File(p.join(tmpDir.path, 'lib', 'mock_registry.dart'));
      file.writeAsStringSync(_v7MockMap);

      final codemod = V8Codemod();
      await codemod.run(projectDir: tmpDir.path);

      final migrated = file.readAsStringSync();
      expect(migrated, contains('ZfaStore'));
      expect(migrated, contains('backend'));
      expect(migrated, isNot(contains('mockMap')));
    });

    test('emits a manual item for an unprovable presenter shape', () async {
      final file = File(p.join(tmpDir.path, 'lib', 'product_presenter.dart'));
      file.writeAsStringSync(_v7Presenter);

      final codemod = V8Codemod();
      final report = await codemod.run(projectDir: tmpDir.path);

      expect(report.manualItems, isNotEmpty);
      final item = report.manualItems.first;
      expect(item.filePath, contains('product_presenter.dart'));
      expect(item.spanStart, greaterThan(0));
      expect(item.reason, isNotEmpty);
      expect(item.targetApi, isNotEmpty);
    });

    test('preserves comments and unrelated serializers', () async {
      final file = File(p.join(tmpDir.path, 'lib', 'product_dto.dart'));
      file.writeAsStringSync(_v7WithCommentAndSerializer);

      final codemod = V8Codemod();
      await codemod.run(projectDir: tmpDir.path);

      final migrated = file.readAsStringSync();
      expect(migrated, contains('// keep this comment'));
      expect(migrated, contains('ProductDto.fromJson'));
    });

    test('dry run changes no files', () async {
      final file = File(p.join(tmpDir.path, 'lib', 'get_user_usecase.dart'));
      file.writeAsStringSync(_v7UseCase);
      final before = file.readAsStringSync();

      final codemod = V8Codemod();
      final report = await codemod.run(projectDir: tmpDir.path, dryRun: true);

      expect(file.readAsStringSync(), equals(before));
      expect(report.filesChanged, isNotEmpty);
    });

    test('a second run is a no-op (idempotent)', () async {
      final file = File(p.join(tmpDir.path, 'lib', 'get_user_usecase.dart'));
      file.writeAsStringSync(_v7UseCase);

      final codemod = V8Codemod();
      await codemod.run(projectDir: tmpDir.path);
      final once = file.readAsStringSync();

      final second = await codemod.run(projectDir: tmpDir.path);
      final twice = file.readAsStringSync();

      expect(twice, equals(once));
      expect(second.filesChanged, isEmpty);
    });
  });
}

const _v7UseCase = '''
import 'package:zuraffa/zuraffa.dart';

class GetUserUseCase extends BackgroundUseCase<User, String> {
  final UserRepository _repository;

  GetUserUseCase(this._repository);

  @override
  Future<User> execute(String userId, CancelToken? cancelToken) async {
    return _repository.getUser(userId);
  }
}
''';

const _v7StreamUseCase = '''
import 'package:zuraffa/zuraffa.dart';

class WatchCountUseCase extends StreamUseCase<int, CountIntent> {
  @override
  Stream<int> execute(CountIntent intent, CancelToken? cancelToken) {
    return _repo.watchCount(intent.id);
  }
}
''';

const _v7BackgroundUseCase = '''
import 'package:zuraffa/zuraffa.dart';

class SyncItemsUseCase extends BackgroundUseCase<void, SyncIntent> {
  @override
  Future<void> execute(SyncIntent intent, CancelToken? cancelToken) async {
    await _sync.run();
  }
}
''';

const _v7MockMap = '''
import 'package:zuraffa/zuraffa.dart';

final Map<Type, Object Function()> mockMap = {
  Product: () => Product.fake(),
  User: () => User.fake(),
};
''';

const _v7Presenter = '''
import 'package:zuraffa/zuraffa.dart';

class ProductPresenter {
  final ProductState state;
  ProductPresenter(this.state);

  void onProductTap(Product product) {
    if (product.price > 100) {
      state.selected = product;
    } else {
      state.selected = null;
    }
  }
}
''';

const _v7WithCommentAndSerializer = '''
import 'package:zuraffa/zuraffa.dart';

// keep this comment
class ProductDto {
  final String id;
  final String name;
  ProductDto(this.id, this.name);

  factory ProductDto.fromJson(Map<String, dynamic> json) {
    return ProductDto(json['id'] as String, json['name'] as String);
  }
}
''';
