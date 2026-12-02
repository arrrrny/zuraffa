// Issue #2303 — the public barrel `package:zuraffa/zuraffa_testing.dart`.
//
// The main harness suite imports the `src/testing/*` files directly; this suite
// imports ONLY the public barrel and touches every symbol it exports, so a
// missing or typo'd export fails here instead of passing green.
library;

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa_testing.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

void main() {
  group('public barrel package:zuraffa/zuraffa_testing.dart (2303)', () {
    test('every exported symbol is reachable through the barrel', () {
      // Proof harness + virtual clock.
      final harness = ZfaProofHarness();
      expect(harness.clock.now, isA<DateTime>());
      expect(VirtualClockProvider(0).now, isA<DateTime>());

      // Driver differential gate + world binding.
      const gate = DriverDifferentialGate<int>();
      expect(gate, isA<DriverDifferentialGate<int>>());
      final world = InMemoryZfaWorld<int>();
      expect(world, isA<ZfaWorld<int>>());
      final row = const DriverDiffRow<int>(
        index: 0,
        reference: Result<int, AppFailure>.success(1),
        target: Result<int, AppFailure>.success(1),
        matched: true,
      );
      expect(row.matched, isTrue);
      const report = DriverDifferentialResult<int>(matched: true, rows: []);
      expect(report.matched, isTrue);

      // Fault-injecting adapters.
      final injector = FaultInjector(failOnCall: 1);
      expect(injector.callCount, 0);
      final source = FaultInjectingDataSource<int>(read: () async => 1);
      expect(source, isA<FaultInjectingDataSource<int>>());
      final service = FaultInjectingService<int>(call: (r) async => r as int);
      expect(service, isA<FaultInjectingService<int>>());
    });
  });
}
