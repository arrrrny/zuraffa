// CodeRabbit finding on PR #2274 (make_plan_gate.dart): the 3-token
// `entity create -n=User` form was rejected before `flagValue` could read
// the name, so `gateExistingEntityCreateSteps` kept the create step and
// overwrote a hand-tuned entity. The argv-length guard now admits three
// tokens; the split form still works and a bare `-n` still returns null.
library;

import 'package:test/test.dart';
import 'package:zuraffa/src/plugins/tdd/commands/make_plan_gate.dart';
import 'package:zuraffa/src/plugins/tdd/commands/make_test_runner.dart';

void main() {
  final gate = MakePlanGate(testRunner: const MakeTestRunner());

  String? name(List<String> args) => gate.entityCreateStepName(args);

  test('joined three-token form `-n=User` is recognized', () {
    expect(name(['entity', 'create', '-n=User']), 'User');
  });

  test('split four-token form `-n User` is still recognized', () {
    expect(name(['entity', 'create', '-n', 'User']), 'User');
  });

  test('a bare `-n` with no value still returns null', () {
    expect(name(['entity', 'create', '-n']), isNull);
  });

  test('a too-short argv returns null', () {
    expect(name(['entity', 'create']), isNull);
    expect(name(['entity']), isNull);
  });

  test('a non-entity-create argv returns null', () {
    expect(name(['make', 'User']), isNull);
    expect(name(['entity', 'add-field', '-n=User']), isNull);
  });
}
