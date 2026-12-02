/// The proof harness (issue #2303): a deterministic, isolated runtime a test
/// drives a feature's real wiring through.
///
/// A [ZfaProofHarness] bundles the five pieces a proof needs, all isolated per
/// instance so two harnesses never share state:
///
///   1. an isolated [ZfaStore] over its own [ZfaTypeRegistry];
///   2. a [ZfaReactionBus] for use-case choreography;
///   3. a [VirtualClockProvider] — seed-deterministic time, never the wall
///      clock;
///   4. a deterministic [ZfaContext] (fixed baggage, fresh cost ledger);
///   5. [ZfaCostLedger] assertions ([recordCost] / [costSnapshot] /
///      [expectCost]).
library;

import 'package:zuraffa/src/simulation/worlds/virtual_clock.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// A seed-deterministic time provider for tests.
///
/// Wraps the simulation [VirtualClock] and is callable as a
/// `DateTime Function()`, so it plugs directly into every API that accepts a
/// clock source (e.g. a [FaultInjector] deadline). Advancing it moves virtual
/// time only — two providers built from the same seed always report the same
/// instant, and nothing here ever reads `DateTime.now()`.
class VirtualClockProvider {
  /// A provider whose epoch is deterministically derived from [seed].
  VirtualClockProvider([int seed = 0]) : _clock = VirtualClock(seed);

  final VirtualClock _clock;

  /// The current virtual instant (UTC).
  DateTime get now =>
      DateTime.fromMillisecondsSinceEpoch(_clock.nowMs, isUtc: true);

  /// The provider as a plain `DateTime` source.
  DateTime call() => now;

  /// Advance virtual time by [duration] — never by sleeping.
  void advance(Duration duration) => _clock.advance(duration.inMilliseconds);
}

/// A deterministic, isolated proof runtime (issue #2303).
///
/// Build one per test, register the entity descriptors the feature needs, and
/// drive the real store / bus / context through it. The cost ledger is the
/// context's own, so [recordCost] and [expectCost] assert against exactly what
/// the harness's work recorded.
class ZfaProofHarness {
  /// A harness with a fresh registry, store, bus, clock and context.
  ///
  /// [seed] fixes the virtual clock's epoch; [baggage] seeds the deterministic
  /// context; supply [registry] to share a pre-wired registry.
  ZfaProofHarness({
    this.seed = 0,
    Map<String, String> baggage = const <String, String>{},
    ZfaTypeRegistry? registry,
  }) : registry = registry ?? ZfaTypeRegistry(),
       clock = VirtualClockProvider(seed),
       context = ZfaContext.root(baggage: baggage) {
    store = ZfaStore(registry: this.registry);
  }

  /// The seed the harness's clock and context are derived from.
  final int seed;

  /// The entity-type registry backing [store].
  final ZfaTypeRegistry registry;

  /// The isolated entity store.
  late final ZfaStore store;

  /// The reaction bus for use-case choreography.
  final ZfaReactionBus bus = ZfaReactionBus();

  /// The seed-deterministic virtual clock.
  final VirtualClockProvider clock;

  /// The deterministic root context (fixed baggage, fresh cost ledger).
  final ZfaContext context;

  /// Record one usage event against the harness's cost ledger.
  void recordCost({
    int inputTokens = 0,
    int outputTokens = 0,
    double cost = 0.0,
  }) => context.cost.record(
    inputTokens: inputTokens,
    outputTokens: outputTokens,
    cost: cost,
  );

  /// An immutable snapshot of the harness's cost ledger.
  ZfaCostSnapshot get costSnapshot => context.cost.snapshot;

  /// Assert the cost ledger matches the supplied totals.
  ///
  /// Only the supplied fields are checked; an omitted field is ignored. A
  /// mismatch throws a [StateError] naming the expected and actual totals.
  /// [cost] is compared with a small [costEpsilon] tolerance because the
  /// ledger accumulates a running `double` sum (so `0.1 + 0.2` is
  /// `0.30000000000000004`, not `0.3`).
  void expectCost({
    int? inputTokens,
    int? outputTokens,
    double? cost,
    double costEpsilon = 1e-9,
  }) {
    final snapshot = context.cost.snapshot;
    if (inputTokens != null && snapshot.inputTokens != inputTokens) {
      throw StateError(
        'expected inputTokens $inputTokens but the ledger has '
        '${snapshot.inputTokens}',
      );
    }
    if (outputTokens != null && snapshot.outputTokens != outputTokens) {
      throw StateError(
        'expected outputTokens $outputTokens but the ledger has '
        '${snapshot.outputTokens}',
      );
    }
    if (cost != null && (snapshot.cost - cost).abs() >= costEpsilon) {
      throw StateError(
        'expected cost $cost but the ledger has ${snapshot.cost}',
      );
    }
  }
}
