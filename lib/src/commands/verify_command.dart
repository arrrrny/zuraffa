import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';

import '../cli/exit_protocol.dart';
import '../verify/zfa_verify_runner.dart';

/// `zfa verify` — the lean, deterministic contract-seam verify pass
/// (issue #2169, ZFA-019).
///
/// Discovers the v8 contract seams under `lib/` (`@ZorphyIntent`
/// archetypes, `.fromWire` decode constructors, `zuraffa_ui`/`skin`
/// `contractId`s, and `ZfaSignal` leak seams) and writes one `verify.v1`
/// receipt to `.zfa/receipts/verify.v1.json`. The run is a pure function
/// of the tree — no wall-clock, no host load — so the same tree always
/// yields the same receipt.
class VerifyCommand extends Command<void> {
  @override
  final String name = 'verify';

  @override
  final String description =
      'Deterministic contract-seam verify: discover @ZorphyIntent / '
      '.fromWire / contractId / ZfaSignal seams and write '
      '.zfa/receipts/verify.v1.json (issue #2169).';

  VerifyCommand() {
    argParser.addFlag('json', abbr: 'j', help: 'Emit a JSON summary.');
  }

  @override
  Future<void> run() async {
    final root = Directory.current.path;
    final result = await ZfaVerifyRunner(root: root).run();
    final inv = result.inventory;

    if (argResults?['json'] == true) {
      final body = {
        'ok': result.ok,
        'receipt': result.receiptPath,
        'intents': inv.intents.length,
        'fromWire': inv.fromWire.length,
        'contractIds': inv.contractIds.length,
        'signals': inv.signals.length,
      };
      print(const JsonEncoder.withIndent('  ').convert(body));
    } else {
      stdout.writeln('verify.v1 receipt: ${result.receiptPath}');
      stdout.writeln('  @ZorphyIntent : ${inv.intents.length}');
      stdout.writeln('  .fromWire     : ${inv.fromWire.length}');
      stdout.writeln('  contractId    : ${inv.contractIds.length}');
      stdout.writeln('  ZfaSignal     : ${inv.signals.length}');
    }

    exitCode = result.ok ? ExitProtocol.success : ExitProtocol.failure;
  }
}
