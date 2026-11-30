/// SDD-TDD suite for issue #2166 (ZFA-018) — the `boundary-hygiene`
/// named doctor check.
///
/// The check surfaces the proof.v2 hygiene findings (misplaced
/// `.fromWire`, `.fromTrusted` on raw remote/MCP maps, behavioral bool
/// flags without `@ZorphyDomainBool()`) through `zfa doctor`, with the
/// `zfa proof chain` command as the suggested fix.
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/src/commands/doctor_checks.dart';

Future<Directory> _sandbox() async {
  final dir = await Directory.systemTemp.createTemp('zfa-doctor-2166-');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });
  return dir;
}

void main() {
  group('doctor boundary-hygiene check (#2166)', () {
    test('a clean project passes the check', () async {
      final dir = await _sandbox();
      File('${dir.path}/lib/src/domain/entities/product/product.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('class Product {}\n');

      final results = await DoctorChecksRunner(
        projectDir: dir.path,
      ).runAll(fix: false);
      final check = results.firstWhere((r) => r.id == 'boundary-hygiene');

      expect(check.status, DoctorCheckStatus.pass);
      expect(check.ok, isTrue);
    });

    test(
      'a misplaced .fromWire fails the check with a proof chain fix',
      () async {
        final dir = await _sandbox();
        File('${dir.path}/lib/src/domain/entities/product/product_dto.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            'class ProductDto {\n'
            '  factory ProductDto.fromWire(Map<String, Object?> json) =>\n'
            '      ProductDto();\n'
            '}\n',
          );

        final results = await DoctorChecksRunner(
          projectDir: dir.path,
        ).runAll(fix: false);
        final check = results.firstWhere((r) => r.id == 'boundary-hygiene');

        expect(check.status, DoctorCheckStatus.fail);
        expect(check.ok, isFalse);
        expect(check.suggestedFix, contains('zfa proof chain'));
        expect(check.detail, contains('boundary_placement'));
      },
    );

    test('the check is part of the doctor.v1 JSON verdict', () async {
      final dir = await _sandbox();

      final results = await DoctorChecksRunner(
        projectDir: dir.path,
      ).runAll(fix: false);
      final json = doctorChecksJson(results);

      expect(json['schema'], 'doctor.v1');
      final checks = (json['checks'] as List).cast<Map<String, dynamic>>();
      expect(checks.any((c) => c['id'] == 'boundary-hygiene'), isTrue);
    });
  });
}
