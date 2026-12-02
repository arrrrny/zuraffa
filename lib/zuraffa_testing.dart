/// Public entry point for the zuraffa testing harness (issue #2303).
///
/// Import as `package:zuraffa/zuraffa_testing.dart`. It bundles the proof
/// harness ([ZfaProofHarness] / [VirtualClockProvider]), the driver
/// differential gate ([DriverDifferentialGate] / [ZfaWorld] /
/// [InMemoryZfaWorld]), and the deterministic fault-injecting adapters
/// ([FaultInjector] / [FaultInjectingDataSource] / [FaultInjectingService]).
library;

export 'src/testing/fault_injecting_adapter.dart';
export 'src/testing/world_differential_gate.dart';
export 'src/testing/zfa_proof_harness.dart';
