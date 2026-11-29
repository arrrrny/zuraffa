@Tags(['e2e'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/src/core/project/receipt_store.dart';

import '../helpers/run_zfa_source.dart';

/// Issue #2166 (ZFA-018) — `zfa proof chain` as the unified proof.v2 gate.
///
/// One command catches misplaced `.fromWire` / `.fromTrusted` calls,
/// behavioral boolean flags without `@ZorphyDomainBool()`, and manifest
/// drift — alongside the existing receipt/behavior/test/route/usecase/
/// xray links. Exit codes follow the ratified protocol: 0 intact,
/// 1 receipt drift, 2 infra, 3 hygiene/manifest drift, 4 state conflict.
void main() {
  setUpAll(initZfaSourceBin);

  late Directory workspace;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('zfa_proof_v2_cmd_');
    await Directory(
      p.join(workspace.path, 'lib', 'src'),
    ).create(recursive: true);
  });

  tearDown(() {
    if (workspace.existsSync()) {
      try {
        workspace.deleteSync(recursive: true);
      } on PathNotFoundException {
        // Already gone.
      }
    }
  });

  Future<void> write(String relative, String content) async {
    final file = File(p.join(workspace.path, relative));
    await file.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<void> seedHealthyReceipt() async {
    final artifact = 'lib/src/domain/entities/product/product.dart';
    final content = 'class Product {}\n';
    await write(artifact, content);
    final bytes = const Utf8Encoder().convert(content);
    await ReceiptStore(projectRoot: workspace.path).save(
      GenerationReceipt(
        command: 'entity create',
        target: 'Product',
        repro: 'zfa entity create Product',
        at: DateTime.utc(2026, 11, 29, 10),
        generatorVersion: '8.0.0',
        input: const {},
        files: [
          GenerationReceiptFile(
            path: artifact,
            action: 'create',
            sha256: crypto.sha256.convert(bytes).toString(),
            bytes: bytes.length,
            snapshot: content,
          ),
        ],
      ),
    );
  }

  group('zfa proof chain (proof.v2)', () {
    test('--json emits one parseable proof-chain.v2 verdict object', () async {
      await seedHealthyReceipt();

      final result = await runZfaSource([
        'proof',
        'chain',
        '--json',
      ], workingDirectory: workspace.path);

      expect(result.exitCode, 0, reason: 'stdout=${result.stdout}');
      final decoded = jsonDecode(result.stdout) as Map<String, dynamic>;
      expect(decoded['schema'], 'proof-chain.v2');
      expect(decoded['ok'], isTrue);
      expect(decoded['exitCode'], 0);
    });

    test('a misplaced .fromWire in domain/ exits 3 with a fix line', () async {
      await write(
        'lib/src/domain/entities/product/product_dto.dart',
        'class ProductDto {\n'
            '  factory ProductDto.fromWire(Map<String, Object?> json) =>\n'
            '      ProductDto();\n'
            '}\n',
      );

      final result = await runZfaSource([
        'proof',
        'chain',
      ], workingDirectory: workspace.path);

      expect(result.exitCode, 3, reason: 'stdout=${result.stdout}');
      expect(result.stdout, contains('boundary_placement'));
      expect(result.stdout, contains('--> fix:'));
      expect(result.stdout, contains('FAIL'));
    });

    test(
      '.fromTrusted on a raw remote map exits 3 (trusted ingress)',
      () async {
        await write(
          'lib/src/data/remote/product_remote_datasource.dart',
          'class ProductRemoteDatasource {\n'
              '  Product decode(Map<String, Object?> raw) =>\n'
              '      Product.fromTrusted(raw);\n'
              '}\n',
        );

        final result = await runZfaSource([
          'proof',
          'chain',
          '--json',
        ], workingDirectory: workspace.path);

        expect(result.exitCode, 3, reason: 'stdout=${result.stdout}');
        final decoded = jsonDecode(result.stdout) as Map<String, dynamic>;
        final items = (decoded['items'] as List).cast<Map<String, dynamic>>();
        final item = items.firstWhere(
          (i) => i['category'] == 'trusted_ingress',
        );
        expect(item['severity'], 'drift');
        expect(item['fix'], isNotEmpty);
      },
    );

    test('a behavioral bool without @ZorphyDomainBool exits 3', () async {
      await write(
        'lib/src/domain/entities/product/product.dart',
        'class Product {\n'
            '  const Product({required this.isAvailable});\n'
            '  final bool isAvailable;\n'
            '}\n',
      );

      final result = await runZfaSource([
        'proof',
        'chain',
        '--json',
      ], workingDirectory: workspace.path);

      expect(result.exitCode, 3, reason: 'stdout=${result.stdout}');
      final decoded = jsonDecode(result.stdout) as Map<String, dynamic>;
      final items = (decoded['items'] as List).cast<Map<String, dynamic>>();
      expect(items.any((i) => i['category'] == 'bool_flag'), isTrue);
    });

    test('a drifted contract manifest exits 3 (manifest drift)', () async {
      // A repository contract manifest whose interface digest no longer
      // matches disk is manifest drift — the #807 engine's finding,
      // surfaced under the proof.v2 manifest_drift category.
      final interfaceFile = File(
        p.join(
          workspace.path,
          'lib/src/domain/repositories/product_repository.dart',
        ),
      );
      await interfaceFile.create(recursive: true);
      await interfaceFile.writeAsString(
        'abstract class ProductRepository {\n'
        '  Future<void> get(String id);\n'
        '}\n',
      );
      final recorded = crypto.sha256
          .convert(await interfaceFile.readAsBytes())
          .toString();
      await interfaceFile.writeAsString(
        'abstract class ProductRepository {\n'
        '  Future<void> get(String id);\n'
        '  Future<void> delete(String id);\n'
        '}\n',
      );
      await write(
        '.zfa/receipts/repository-Product.json',
        jsonEncode({
          'schema': 'repository-contract.v1',
          'entity': 'Product',
          'methods_sha256': 'placeholder',
          'methods': [
            {
              'name': 'get',
              'returns': 'Future<void>',
              'params': ['String id'],
            },
          ],
          'interface': {
            'class_name': 'ProductRepository',
            'path': 'lib/src/domain/repositories/product_repository.dart',
            'sha256': recorded,
          },
          'implementation': {'class_name': '', 'path': '', 'sha256': ''},
        }),
      );

      final result = await runZfaSource([
        'proof',
        'chain',
        '--json',
      ], workingDirectory: workspace.path);

      expect(result.exitCode, 3, reason: 'stdout=${result.stdout}');
      final decoded = jsonDecode(result.stdout) as Map<String, dynamic>;
      final items = (decoded['items'] as List).cast<Map<String, dynamic>>();
      expect(items.any((i) => i['category'] == 'manifest_drift'), isTrue);
    });

    test('receipt drift still exits 1 (regression, not 3)', () async {
      await seedHealthyReceipt();
      await File(
        p.join(workspace.path, 'lib/src/domain/entities/product/product.dart'),
      ).writeAsString('class Product { /* drifted */ }\n');

      final result = await runZfaSource([
        'proof',
        'chain',
      ], workingDirectory: workspace.path);

      expect(result.exitCode, 1, reason: 'stdout=${result.stdout}');
      expect(result.stdout, contains('receipt_digest'));
    });

    test('infra error still exits 2 (regression)', () async {
      final receiptsFile = File(p.join(workspace.path, '.zfa', 'receipts'));
      await receiptsFile.create(recursive: true);

      final result = await runZfaSource([
        'proof',
        'chain',
      ], workingDirectory: workspace.path);

      expect(result.exitCode, 2, reason: 'stdout=${result.stdout}');
    });
  });
}
