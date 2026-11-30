// Issue #2169 (ZFA-019) — the lean `zfa verify` runner.
//
// `ZfaVerifyRunner` is the deterministic, AST-driven replacement for the
// deleted `plugins/tdd` verify surface: it discovers the v8 contract seams
// (`@ZorphyIntent` archetypes, `.fromWire` decode constructors,
// `zuraffa_ui`/`skin` `contractId`s, and `ZfaSignal` leak seams) and writes a
// single `verify.v1` receipt under `.zfa/receipts/`. The run is a pure
// function of the tree on disk — no wall-clock, no host load — so the same
// tree always yields the same receipt.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/src/verify/zfa_verify_runner.dart';

void main() {
  group('ZfaVerifyRunner', () {
    late Directory project;
    late Directory lib;

    setUp(() {
      project = Directory.systemTemp.createTempSync('zfa_verify_2169_');
      lib = Directory(p.join(project.path, 'lib'))..createSync(recursive: true);
    });

    tearDown(() {
      if (project.existsSync()) project.deleteSync(recursive: true);
    });

    void writeLib(String rel, String body) {
      final f = File(p.join(lib.path, rel));
      f.createSync(recursive: true);
      f.writeAsStringSync(body);
    }

    test(
      'discovers every v8 contract seam and writes a verify.v1 receipt',
      () async {
        writeLib('domain/entities/order/order.dart', '''
import 'package:zorphy_annotation/zorphy_annotation.dart';

@ZorphyIntent()
class PlaceOrder with _\$PlaceOrder {
  factory PlaceOrder.fromJson(Map<String, Object?> json) =>
      PlaceOrder.fromWire(json);
}
''');
        writeLib('skin/contracts.dart', '''
class OrderContract {
  static const String contractId = 'order.contract.v1';
}
''');
        writeLib('state/order_controller.dart', '''
import 'package:zuraffa/zuraffa.dart';

class OrderController {
  final ZfaSignal<int> count = ZfaSignal<int>(0);
}
''');

        final runner = ZfaVerifyRunner(root: project.path);
        final result = await runner.run();

        expect(result.ok, isTrue);
        expect(result.receiptPath, isNotNull);

        final receipt =
            jsonDecode(File(result.receiptPath!).readAsStringSync())
                as Map<String, dynamic>;
        expect(receipt['schema'], 'verify.v1');

        final intents = receipt['intents'] as List<dynamic>;
        expect(intents.length, 1);
        expect((intents.first as Map)['file'], endsWith('order.dart'));

        final fromWire = receipt['fromWire'] as List<dynamic>;
        expect(fromWire.length, 1);

        final contractIds = receipt['contractIds'] as List<dynamic>;
        expect(contractIds.length, 1);
        expect((contractIds.first as Map)['contractId'], 'order.contract.v1');

        final signals = receipt['signals'] as List<dynamic>;
        expect(signals.length, 1);
      },
    );

    test('a tree with no seams yields an empty, still-valid receipt', () async {
      writeLib('plain.dart', 'int add(int a, int b) => a + b;\n');

      final runner = ZfaVerifyRunner(root: project.path);
      final result = await runner.run();

      expect(result.ok, isTrue);
      final receipt =
          jsonDecode(File(result.receiptPath!).readAsStringSync())
              as Map<String, dynamic>;
      expect(receipt['schema'], 'verify.v1');
      expect(receipt['intents'], isEmpty);
      expect(receipt['fromWire'], isEmpty);
      expect(receipt['contractIds'], isEmpty);
      expect(receipt['signals'], isEmpty);
    });

    test('the receipt is deterministic across two runs', () async {
      writeLib('a.dart', '@ZorphyIntent()\nclass A with _\$A {}\n');

      final first = await ZfaVerifyRunner(root: project.path).run();
      final firstBody = File(first.receiptPath!).readAsStringSync();
      final second = await ZfaVerifyRunner(root: project.path).run();
      final secondBody = File(second.receiptPath!).readAsStringSync();

      expect(secondBody, firstBody);
    });
  });
}
