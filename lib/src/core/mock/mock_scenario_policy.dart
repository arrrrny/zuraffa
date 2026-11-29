import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'mock_scenario_policy.zorphy.dart';

/// The scenario a mock-first [ZfaStore] backend replays (v8, ZFA-014).
///
/// A closed `@ZorphyUnion` of four sibling variants that govern how a
/// `Mock<Entity>DataSource` behaves against its [ZfaStore] partition:
///
/// - [MockScenarioPolicy.nominal] — the happy path: every read/write succeeds.
/// - [MockScenarioPolicy.failing] — operations fail with a domain error.
/// - [MockScenarioPolicy.corruptBoundary] — a raw payload is routed through the
///   entity descriptor's `fromWire` trust boundary, so a malformed wire map
///   decodes to a [ZorphyBoundaryResult] instead of throwing.
/// - [MockScenarioPolicy.crashAfter] — operations succeed for
///   [MockCrashAfterScenario.callsBeforeCrash] calls, then crash.
///
/// Construct a variant through its root factory
/// (`MockScenarioPolicy.nominal()`, … — also reachable through Dart 3
/// dot-shorthand as `.nominal(...)`), and decode one with
/// [MockScenarioPolicy.fromWire].
@ZorphyUnion()
abstract class $MockScenarioPolicy {
  factory $MockScenarioPolicy.nominal() => const $MockNominalScenario();

  factory $MockScenarioPolicy.failing() => const $MockFailingScenario();

  factory $MockScenarioPolicy.corruptBoundary() =>
      const $MockCorruptBoundaryScenario();

  factory $MockScenarioPolicy.crashAfter(int callsBeforeCrash) =>
      $MockCrashAfterScenario(callsBeforeCrash: callsBeforeCrash);
}

/// The nominal scenario: every operation against the backend succeeds.
@ZorphyValue()
class $MockNominalScenario implements $MockScenarioPolicy {
  const $MockNominalScenario();
}

/// The failing scenario: operations fail with a domain error.
@ZorphyValue()
class $MockFailingScenario implements $MockScenarioPolicy {
  const $MockFailingScenario();
}

/// The corrupt-boundary scenario: a raw payload is decoded through the
/// descriptor's `fromWire` trust boundary.
@ZorphyValue()
class $MockCorruptBoundaryScenario implements $MockScenarioPolicy {
  const $MockCorruptBoundaryScenario();
}

/// The crash-after scenario: operations succeed for [callsBeforeCrash] calls,
/// then crash.
@ZorphyValue()
class $MockCrashAfterScenario implements $MockScenarioPolicy {
  /// The number of successful calls before the scenario crashes.
  final int callsBeforeCrash;

  const $MockCrashAfterScenario({required this.callsBeforeCrash});
}
