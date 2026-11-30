import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/src/proof/boundary_hygiene_auditor.dart';

/// Issue #2166 (ZFA-018) — AST-based [BoundaryHygieneAuditor].
///
/// The auditor is the static engine behind `zfa proof chain` (proof.v2):
/// it walks a project tree and reports misplaced `.fromWire` /
/// `.fromTrusted` decode calls and behavioral boolean flags that lack
/// the `@ZorphyDomainBool()` marker.
void main() {
  late Directory workspace;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp(
      'zfa_boundary_hygiene_auditor_',
    );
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

  group('BoundaryHygieneAuditor', () {
    test('a clean domain tree audits clean', () async {
      await write(
        'lib/src/domain/entities/product/product.dart',
        'class Product {\n'
            '  const Product({required this.id});\n'
            '  final String id;\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.findings, isEmpty);
      expect(report.ok, isTrue);
    });

    test('.fromWire under domain/ is a boundary-placement violation', () async {
      await write(
        'lib/src/domain/entities/product/product_dto.dart',
        'class ProductDto {\n'
            '  factory ProductDto.fromWire(Map<String, Object?> json) =>\n'
            '      ProductDto();\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.ok, isFalse);
      final finding = report.findings.single;
      expect(finding.check, BoundaryHygieneCheck.boundaryPlacement);
      expect(finding.file, 'lib/src/domain/entities/product/product_dto.dart');
      expect(finding.line, 2);
      expect(finding.fix, isNotEmpty);
    });

    test(
      '.fromWire under presentation/ is a boundary-placement violation',
      () async {
        await write(
          'lib/src/presentation/pages/product_page_model.dart',
          'class ProductPageModel {\n'
              '  factory ProductPageModel.fromWire(Map<String, Object?> json) =>\n'
              '      ProductPageModel();\n'
              '}\n',
        );

        final report = BoundaryHygieneAuditor(
          projectRoot: workspace.path,
        ).audit();

        expect(report.ok, isFalse);
        expect(
          report.findings.map((f) => f.check),
          contains(BoundaryHygieneCheck.boundaryPlacement),
        );
      },
    );

    test('.fromWire outside domain/presentation is allowed', () async {
      await write(
        'lib/src/data/remote/product_remote_dto.dart',
        'class ProductRemoteDto {\n'
            '  factory ProductRemoteDto.fromWire(Map<String, Object?> json) =>\n'
            '      ProductRemoteDto();\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.findings, isEmpty);
    });

    test(
      '.fromTrusted on a raw remote map is a trusted-ingress violation',
      () async {
        await write(
          'lib/src/data/remote/product_remote_datasource.dart',
          'class ProductRemoteDatasource {\n'
              '  Product decode(Map<String, Object?> raw) =>\n'
              '      Product.fromTrusted(raw);\n'
              '}\n',
        );

        final report = BoundaryHygieneAuditor(
          projectRoot: workspace.path,
        ).audit();

        expect(report.ok, isFalse);
        final finding = report.findings.single;
        expect(finding.check, BoundaryHygieneCheck.trustedIngress);
        expect(finding.line, 3);
      },
    );

    test('.fromTrusted inside an MCP tool file is a trusted-ingress '
        'violation', () async {
      await write(
        'lib/src/module/mcp_product_tool.dart',
        'class McpProductTool {\n'
            '  Product decode(Map<String, Object?> raw) =>\n'
            '      Product.fromTrusted(raw);\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.ok, isFalse);
      expect(
        report.findings.map((f) => f.check),
        contains(BoundaryHygieneCheck.trustedIngress),
      );
    });

    test('.fromTrusted on a typed entity inside domain/ is allowed', () async {
      await write(
        'lib/src/domain/entities/product/product.dart',
        'class Product {\n'
            '  factory Product.fromTrusted(Map<String, Object?> json) =>\n'
            '      Product();\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.findings, isEmpty);
    });

    test('.fromTrusted(wireName) outside a remote file is a trusted-ingress '
        'violation', () async {
      // The AST is unresolved, so the rule is syntactic: an identifier
      // whose name reads as wire data (here `raw`) is flagged even when
      // the call is not inside lib/src/data/remote/ or an MCP file.
      await write(
        'lib/src/domain/entities/product/product_mapper.dart',
        'class ProductMapper {\n'
            '  Product decode(Map<String, Object?> raw) =>\n'
            '      Product.fromTrusted(raw);\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.ok, isFalse);
      expect(
        report.findings.map((f) => f.check),
        contains(BoundaryHygieneCheck.trustedIngress),
      );
    });

    test(
      '.fromTrusted(decodedValue) is allowed — an already-decoded identifier '
      'is not raw wire data',
      () async {
        // The false-positive the orange finding called out: a value already
        // decoded by .fromWire must NOT be flagged by the syntactic rule.
        await write(
          'lib/src/domain/entities/product/product_mapper.dart',
          'class ProductMapper {\n'
              '  Product decode(Map<String, Object?> decoded) =>\n'
              '      Product.fromTrusted(decoded);\n'
              '}\n',
        );

        final report = BoundaryHygieneAuditor(
          projectRoot: workspace.path,
        ).audit();

        expect(report.findings, isEmpty);
      },
    );

    test(
      'a behavioral bool field without @ZorphyDomainBool is flagged',
      () async {
        await write(
          'lib/src/domain/entities/product/product.dart',
          'class Product {\n'
              '  const Product({required this.isAvailable});\n'
              '  final bool isAvailable;\n'
              '}\n',
        );

        final report = BoundaryHygieneAuditor(
          projectRoot: workspace.path,
        ).audit();

        expect(report.ok, isFalse);
        final finding = report.findings.single;
        expect(finding.check, BoundaryHygieneCheck.boolFlag);
        expect(finding.line, 3);
      },
    );

    test('a behavioral bool field WITH @ZorphyDomainBool is clean', () async {
      await write(
        'lib/src/domain/entities/product/product.dart',
        'import \'package:zorphy_annotation/zorphy_annotation.dart\';\n'
            '\n'
            'class Product {\n'
            '  const Product({required this.isAvailable});\n'
            '\n'
            '  @ZorphyDomainBool()\n'
            '  final bool isAvailable;\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.findings, isEmpty);
    });

    test(
      'non-behavioral bool names (isEnabled-style config) are allowed',
      () async {
        await write(
          'lib/src/core/config/feature_flags.dart',
          'class FeatureFlags {\n'
              '  const FeatureFlags({required this.isEnabled});\n'
              '  final bool isEnabled;\n'
              '}\n',
        );

        final report = BoundaryHygieneAuditor(
          projectRoot: workspace.path,
        ).audit();

        expect(report.findings, isEmpty);
      },
    );

    test('the config carve-out is path-scoped: the same isEnabled field under '
        'domain/ IS flagged', () async {
      // Pins the asymmetry in the other direction: the carve-out is the
      // lib/src/core/config/ PATH, not the isEnabled NAME. Outside that
      // path the identical field is a behavioral bool and is flagged.
      await write(
        'lib/src/domain/entities/product/product.dart',
        'class Product {\n'
            '  const Product({required this.isEnabled});\n'
            '  final bool isEnabled;\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.ok, isFalse);
      expect(
        report.findings.map((f) => f.check),
        contains(BoundaryHygieneCheck.boolFlag),
      );
    });

    test('generated files are never audited', () async {
      await write(
        'lib/src/domain/entities/product/product.zorphy.dart',
        'part of \'product.dart\';\n'
            '// ignore_for_file: type=lint\n'
            'class ProductWire {\n'
            '  factory ProductWire.fromWire(Map<String, Object?> json) =>\n'
            '      ProductWire();\n'
            '  final bool isAvailable = false;\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(report.findings, isEmpty);
    });

    test(
      'a file with parse errors degrades to a finding, not a crash',
      () async {
        await write(
          'lib/src/domain/entities/product/broken.dart',
          'class Broken { void nope( }\n',
        );

        final report = BoundaryHygieneAuditor(
          projectRoot: workspace.path,
        ).audit();

        expect(report.ok, isFalse);
        expect(report.findings.single.check, BoundaryHygieneCheck.parseError);
      },
    );

    test('findings are ordered deterministically by file then line', () async {
      await write(
        'lib/src/domain/entities/zeta/zeta.dart',
        'class Zeta {\n  final bool isReady = false;\n}\n',
      );
      await write(
        'lib/src/domain/entities/alpha/alpha.dart',
        'class Alpha {\n  final bool isActive = false;\n}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();

      expect(
        report.findings.map((f) => f.file).toList(),
        orderedEquals([
          'lib/src/domain/entities/alpha/alpha.dart',
          'lib/src/domain/entities/zeta/zeta.dart',
        ]),
      );
    });

    test('toJson round-trips the schema and every finding', () async {
      await write(
        'lib/src/domain/entities/product/product_dto.dart',
        'class ProductDto {\n'
            '  factory ProductDto.fromWire(Map<String, Object?> json) =>\n'
            '      ProductDto();\n'
            '}\n',
      );

      final report = BoundaryHygieneAuditor(
        projectRoot: workspace.path,
      ).audit();
      final json = report.toJson();

      expect(json['schema'], 'boundary-hygiene.v1');
      expect(json['ok'], isFalse);
      final items = (json['findings'] as List).cast<Map<String, dynamic>>();
      expect(items.single['check'], 'boundary_placement');
      expect(items.single['line'], 2);
    });
  });
}
