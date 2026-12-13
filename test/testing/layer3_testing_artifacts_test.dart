// The two thin Layer 3 testing artifacts ship in `package:zuraffa/zuraffa_testing.dart`
// and had no test at all: the fleet's coverage report listed them at 0 covered
// lines. They are small, but they are not decoration — `faultableOps` is the
// list a consumer's harness arms faults against, and `ZfaProofHarnessBuilder`
// is how a consumer runs the certified proof suite — so a rewiring of either
// would be invisible without this file.
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

void main() {
  test('the faultable ops are the whole store surface, in order', () {
    const datasource = FaultInjectingDataSource();
    const provider = FaultInjectingProvider();

    expect(
      datasource.faultableOps,
      ZfaStoreOp.values,
      reason:
          'a store operation missing from this list can never be armed, so a '
          'consumer harness would silently stop covering it',
    );
    expect(provider.faultableOps, ZfaStoreOp.values);
  });

  test('the proof harness builder carries its flags and certifies a plan', () {
    const defaults = ZfaProofHarnessBuilder();
    expect(defaults.injectFakes, isTrue);
    expect(defaults.deterministicClock, isTrue);

    const explicit = ZfaProofHarnessBuilder(
      injectFakes: false,
      deterministicClock: false,
    );
    expect(explicit.injectFakes, isFalse);
    expect(explicit.deterministicClock, isFalse);

    final report = defaults.certify(<ZfaProofFlow>[]);
    expect(
      report,
      isNotNull,
      reason: 'an empty plan still has to come back as a report, not a crash',
    );
  });
}
