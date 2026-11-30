/// The public testing surface for zuraffa (issue #2169, ZFA-019).
///
/// One import for the deterministic verification runner and the persistence
/// test harness, so a test (or a generated consumer's test) reaches the
/// framework's own verification + fixture primitives through
/// `package:zuraffa/testing.dart` instead of deep `src/` paths.
library;

export 'src/testing/persistence_test_harness.dart';
export 'src/verify/contract_discoverer.dart';
export 'src/verify/zfa_verify_runner.dart';
