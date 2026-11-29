import 'package:zuraffa/src/core/context/zfa_context.dart';

/// One model usage report, in the shape a `pi_ai`-style runtime emits
/// (issue #2256).
final class AgentUsage {
  /// Creates a usage report.
  const AgentUsage({
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.cost = 0.0,
  });

  /// The prompt tokens the call consumed.
  final int inputTokens;

  /// The completion tokens the call produced.
  final int outputTokens;

  /// The monetary cost of the call.
  final double cost;
}

/// Pipes agent spend into the [ZfaCostLedger] the request context owns
/// (issue #2256).
///
/// The ledger is the one cost surface the chord runtime already meters and a
/// parent context rolls a child's spend up from, so the agent records into it
/// rather than keeping a second, parallel token counter.
abstract final class AgentCostBridge {
  /// Records [usage] on [context]'s ledger.
  static void record({required ZfaContext context, required AgentUsage usage}) {
    context.cost.record(
      inputTokens: usage.inputTokens,
      outputTokens: usage.outputTokens,
      cost: usage.cost,
    );
  }
}

/// The agent's cooperative abort signal (issue #2256).
///
/// The framework's [CancellationToken] is checked at cooperative cancellation
/// points rather than observed through a listener, so the signal is a LIVE
/// view of the context: [aborted] re-reads the token and the deadline on every
/// call instead of caching a flag that a cancel would never flip.
final class AgentAbortSignal {
  AgentAbortSignal._(this._context);

  final ZfaContext _context;

  /// Whether the context has been cancelled or its deadline has passed.
  bool get aborted =>
      _context.cancellation.isCancelled ||
      (_context.deadline?.isExpired ?? false);

  /// Raises [CancellationTokenException] when [aborted], at a cancellation
  /// point in the agent's tool loop.
  void throwIfAborted() => _context.cancellation.throwIfCancelled();
}

/// Bridges [ZfaContext] cancellation and deadline into an [AgentAbortSignal]
/// (issue #2256).
///
/// A `pi` `AbortController` is the runtime's cancellation primitive; the
/// framework's is the context's cooperative [CancellationToken] plus its
/// advisory [Deadline]. This bridge hands the runtime one signal that folds
/// both, so a single `ctx` cancels the model call, the tool loop and the
/// store writes together.
abstract final class AgentCancellationBridge {
  /// Returns the signal over [context]'s cancellation and deadline.
  static AgentAbortSignal signal(ZfaContext context) =>
      AgentAbortSignal._(context);
}
