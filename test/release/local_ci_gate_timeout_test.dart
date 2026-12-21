// Issue #2556: scripts/local_ci.sh must declare its gate budget.
//
// gate-run.sh budgets a CI gate from `--budget` > $GATE_TIMEOUT >
// `# gate-timeout: <seconds>` in the repo's scripts/local_ci.sh > a 5400s
// fallback. Without the declaration a merge task's gate inherits a budget
// nobody declared, and the gate was killed at the 300s agent step cap with no
// repo policy to raise it.
import 'dart:io';

import 'package:test/test.dart';

void main() {
  final declarations = File('scripts/local_ci.sh')
      .readAsLinesSync()
      .where((line) => RegExp(r'^# *gate-timeout: *[0-9]+').hasMatch(line))
      .toList();

  test('scripts/local_ci.sh declares exactly one # gate-timeout budget', () {
    expect(
      declarations,
      hasLength(1),
      reason:
          'gate-run.sh reads the first declaration; a second one is '
          'ambiguity about which budget is repo policy',
    );
  });

  test('the declared budget clears the 300s agent step cap', () {
    final seconds = int.parse(
      RegExp(r'[0-9]+').firstMatch(declarations.single)!.group(0)!,
    );
    expect(
      seconds,
      greaterThan(300),
      reason: 'the gate was killed at the 300s step cap (#2556)',
    );
  });
}
