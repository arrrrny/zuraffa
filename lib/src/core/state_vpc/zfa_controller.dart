import 'package:zorphy_annotation/zorphy_annotation.dart'
    show ZorphyIntentBase, ZorphyStateBase;

import '../context/zfa_context.dart';
import '../failure.dart';
import '../middleware/telemetry_cost_middleware.dart' show zfaIntentDigest;
import '../reactions/zfa_reaction_bus.dart';
import '../result.dart';
import '../signals/zfa_signal.dart';
import '../signals/zfa_state_signal.dart';

/// The lean v8 controller: a typed `dispatch(ZorphyIntent, ZfaContext)` loop
/// over a pair of reactive state signals, replacing the multi-method
/// `Controller` + redundant `Presenter` ceremony.
///
/// A [ZfaController] owns exactly two reactive slices — the generated
/// [domainState] (`D`) and the transient [uiState] (`U`) — and a single entry
/// point, [dispatch], that runs an intent through a [runner] (and, when a
/// [ZfaReactionBus] is supplied, the bus's choreography) under a derived
/// [ZfaContext].
///
/// ## Execution loop
///
/// [dispatch]:
///
/// 1. derives an active context from the caller's [ZfaContext] (or a fresh
///    root), and — when a [sourceContractId] is given — opens a child
///    [TelemetrySpan] and stamps the id into both the span `attributes` and the
///    context [ZfaContext.baggage], so every use case and reaction in the
///    cascade can read it;
/// 2. records the intent's canonical `intentDigest()` in [inFlightIntentDigests]
///    for the duration of the run (intents without replay metadata are still
///    dispatched, just not tracked);
/// 3. executes the runner (or the reaction bus around it) and returns its
///    [Result];
/// 4. clears the in-flight digest when the run settles.
///
/// ## Ownership & cancellation
///
/// Pass an [owner] to bind both signals to it: [ZfaSignal.disposeOwner] then
/// disposes the signals and — through the controller's dispose hook — cancels
/// every context still active in flight, so a disposed owner never leaves a
/// use case running against a dead scope. [dispose] does the same explicitly.
///
/// ## Strict Chord rule
///
/// The controller carries no repositories, database handles or HTTP clients.
/// The [runner] is the only thing that touches the outside world, and it
/// receives the derived [ZfaContext] explicitly.
class ZfaController<D extends ZorphyStateBase, U extends ZorphyStateBase> {
  /// Create a controller over an initial [initialDomain] and [initialUi] state.
  ///
  /// [runner] executes one intent under a context and returns its [Result]; it
  /// is the same shape a [ZfaReactionBus] expects, so a single runner serves
  /// both the direct and the choreographed path. When [bus] is given, [dispatch]
  /// runs the intent through it. Bind both signals to [owner] to tie their
  /// lifetime (and the cancellation of in-flight work) to it.
  ZfaController({
    required D initialDomain,
    required U initialUi,
    required ReactionRunner runner,
    ZfaReactionBus? bus,
    Object? owner,
  }) : _runner = runner,
       _bus = bus,
       domainState = ZfaStateSignal<D>(initialDomain, owner: owner),
       uiState = ZfaStateSignal<U>(initialUi, owner: owner) {
    // When the owner disposes the domain signal, run the controller's terminal
    // transition so in-flight contexts are cancelled, both signals are disposed,
    // and later dispatches are rejected. Idempotent with an explicit [dispose]
    // (both guard on [_disposed]).
    domainState.onDispose(dispose);
  }

  final ReactionRunner _runner;
  final ZfaReactionBus? _bus;

  /// The generated domain state slice.
  final ZfaStateSignal<D> domainState;

  /// The transient UI state slice.
  final ZfaStateSignal<U> uiState;

  final Map<String, int> _inFlightIntentDigests = <String, int>{};
  final List<ZfaContext> _activeContexts = <ZfaContext>[];
  bool _disposed = false;

  /// The canonical digests of the intents currently executing.
  ///
  /// A digest is present for the whole duration of its [dispatch] and removed
  /// once the run settles. Concurrent dispatches of the same intent are
  /// reference-counted, so a digest stays present until the last of them
  /// settles. Intents that expose no `intentDigest()` are not tracked here.
  Set<String> get inFlightIntentDigests =>
      Set<String>.unmodifiable(_inFlightIntentDigests.keys);

  /// Replace the UI state with [updater]'s result.
  void patchUiState(U Function(U current) updater) {
    uiState.value = updater(uiState.value);
  }

  /// Replace the domain state with [updater]'s result.
  void patchDomainState(D Function(D current) updater) {
    domainState.value = updater(domainState.value);
  }

  /// Dispatch [intent] under a context derived from [ctx] (or a fresh root).
  ///
  /// When [sourceContractId] is given it is propagated into the active
  /// context's span attributes and [ZfaContext.baggage], and the child span's
  /// cost is absorbed back into the caller's ledger once the run settles. The
  /// intent's digest is tracked in [inFlightIntentDigests] while it runs. The
  /// runner's (or the reaction bus's) [Result] is returned with its success
  /// value cast to [O]; a value that does not match [O] becomes a
  /// [Result.failure] rather than a thrown exception.
  Future<Result<O, AppFailure>> dispatch<I extends ZorphyIntentBase, O>(
    I intent, {
    ZfaContext? ctx,
    String? sourceContractId,
  }) async {
    _assertNotDisposed();
    final base = ctx ?? ZfaContext.root();
    // Every dispatch runs in its own derived scope with a cancellation token
    // linked to the caller's, so disposing this controller cancels only this
    // dispatch — never the caller's token or other work sharing the caller
    // context. The stamped path also opens a child span; the unstamped path
    // keeps the caller's span (no new span).
    final active = sourceContractId == null
        ? base.childScope()
        : base.childSpan(
            operation: 'dispatch',
            attributes: {'sourceContractId': sourceContractId},
            baggage: {'sourceContractId': sourceContractId},
          );

    final digest = zfaIntentDigest(intent);
    if (digest != null) {
      _inFlightIntentDigests[digest] =
          (_inFlightIntentDigests[digest] ?? 0) + 1;
    }
    _activeContexts.add(active);
    final Result<Object?, AppFailure> result;
    try {
      final bus = _bus;
      if (bus == null) {
        result = await _runner(intent, active);
      } else {
        result = await bus.run(intent, runner: _runner, context: active);
      }
    } finally {
      _activeContexts.remove(active);
      if (digest != null) {
        final remaining = (_inFlightIntentDigests[digest] ?? 1) - 1;
        if (remaining <= 0) {
          _inFlightIntentDigests.remove(digest);
        } else {
          _inFlightIntentDigests[digest] = remaining;
        }
      }
      // A dispatch runs in a derived scope (a child span when stamped, a child
      // scope otherwise) with its own ledger; roll that spend back into the
      // caller's ledger, the same way the reaction bus absorbs a child's cost in
      // its `_advance`.
      if (active != base) base.cost.absorb(active.cost);
    }
    return result.fold((value) {
      try {
        return Result<O, AppFailure>.success(value as O);
      } catch (e, st) {
        return Result<O, AppFailure>.failure(
          AppFailure.unexpected(
            message: 'Dispatch result did not match the expected type $O.',
            cause: e.toString(),
            stackTrace: st.toString(),
          ),
        );
      }
    }, (failure) => Result<O, AppFailure>.failure(failure));
  }

  /// Cancel every in-flight context and dispose both state signals.
  ///
  /// Idempotent. Also invoked automatically when an [owner] disposes the
  /// signals it was bound to.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelActiveContexts();
    domainState.dispose();
    uiState.dispose();
  }

  void _cancelActiveContexts() {
    for (final context in _activeContexts.toSet()) {
      context.cancellation.cancel('ZfaController disposed');
    }
    _activeContexts.clear();
  }

  void _assertNotDisposed() {
    if (_disposed) throw StateError('ZfaController has been disposed.');
  }
}
