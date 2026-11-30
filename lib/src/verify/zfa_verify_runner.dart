// Issue #2169 (ZFA-019) — the lean `zfa verify` runner.
//
// `ZfaVerifyRunner` replaces the deleted `plugins/tdd` verify surface with a
// single deterministic pass: it discovers the v8 contract seams
// ([ContractDiscoverer]) and writes one `verify.v1` receipt under
// `.zfa/receipts/`. The receipt is a pure function of the tree — no
// wall-clock, no host load — so re-running against an unchanged tree yields
// byte-identical output.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'contract_discoverer.dart';

/// The outcome of one verify run.
class ZfaVerifyResult {
  /// True when discovery completed and the receipt was written.
  final bool ok;

  /// Absolute path of the written receipt, or null on failure.
  final String? receiptPath;

  /// The inventory that was serialized.
  final ContractInventory inventory;

  const ZfaVerifyResult({
    required this.ok,
    required this.receiptPath,
    required this.inventory,
  });
}

/// Discovers the v8 contract seams under [root] and writes the receipt.
class ZfaVerifyRunner {
  final String root;

  ZfaVerifyRunner({required this.root});

  /// The receipt schema identifier this runner writes.
  static const String schema = 'verify.v1';

  Future<ZfaVerifyResult> run() async {
    final inventory = ContractDiscoverer(root: root).discover();

    final receiptsDir = Directory(p.join(root, '.zfa', 'receipts'));
    receiptsDir.createSync(recursive: true);
    final receiptFile = File(p.join(receiptsDir.path, 'verify.v1.json'));

    final body = <String, dynamic>{
      'schema': schema,
      'root': 'lib',
      ...inventory.toJson(),
    };
    const encoder = JsonEncoder.withIndent('  ');
    receiptFile.writeAsStringSync('${encoder.convert(body)}\n');

    return ZfaVerifyResult(
      ok: true,
      receiptPath: receiptFile.path,
      inventory: inventory,
    );
  }
}
