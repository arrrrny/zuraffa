import 'package:meta/meta.dart';

import 'signal.dart';

/// A lazy, cached derived value over explicitly declared [ReadonlySignal]
/// dependencies.
///
/// Unlike [Signal.map] / [Signal.combine], which are always-hot (the transform
/// runs on every source change regardless of readers), a [Computed]
/// recomputes only on the FIRST read after a dependency actually changed:
///
/// - No listeners and no read: a dependency change only marks this computed
///   dirty — [compute] never runs. Derived state that nobody reads costs
///   nothing.
/// - [value] returns the cache until a dependency marks it dirty.
/// - With active [listen] subscribers the computed switches to push mode:
///   a dependency change recomputes and notifies immediately (subscribers
///   are readers).
///
/// ## Contract
///
/// - Dependencies are EXPLICIT: there is no automatic read tracking.
/// - Reading [value] inside [compute] (directly or transitively) throws a
///   [StateError] — recursion fails fast instead of hanging.
/// - A disposed dependency read propagates its [StateError]; nothing is
///   swallowed.
/// - [listen] delivers the current value synchronously at subscribe time
///   (same eager-delivery contract as [Signal.listen]).
/// - Notifications are gated by change detection: a dependency change that
///   leaves the computed value equal (identity, then `==`) notifies nobody.
///
/// Dispose via [dispose] cancels all dependency subscriptions and releases
/// listeners; it is idempotent.
class Computed<T> implements ReadonlySignal<T> {
  /// Create a lazy derived value over [dependencies].
  ///
  /// [compute] reads the dependency values it needs; it is called at most
  /// once per read-after-actual-change (or once per change while listeners
  /// are attached).
  Computed(List<ReadonlySignal<dynamic>> dependencies, T Function() compute)
    : _dependencies = List.of(dependencies),
      _compute = compute {
    for (final dep in _dependencies) {
      try {
        _subscriptions.add(dep.listen((_) => _markDirty()));
      } catch (e, st) {
        // A disposed dependency throws from `listen` and the caller never
        // receives this Computed, so nobody can dispose it: release the
        // subscriptions already taken before propagating.
        for (final sub in _subscriptions) {
          sub.cancel();
        }
        _subscriptions.clear();
        Error.throwWithStackTrace(e, st);
      }
    }
  }

  final List<ReadonlySignal<dynamic>> _dependencies;
  final T Function() _compute;
  final List<SignalSubscription> _subscriptions = [];
  final List<_ComputedListener<T>> _listeners = [];
  final List<void Function()> _disposeHooks = [];

  /// Dependency-freshness validations performed since the last reset.
  ///
  /// Test-only instrumentation: the shared-dependency regression tests read it
  /// to prove that a validation pass is linear in the number of nodes instead
  /// of exponential in the graph depth. Nothing in the library reads or depends
  /// on it, and it is not writable from outside this library: a public mutable
  /// static would ship in the release AOT as caller-reachable state.
  static int _freshnessCheckCount = 0;

  /// The [_freshnessCheckCount] value. Visible for testing only.
  @visibleForTesting
  static int get freshnessCheckCount => _freshnessCheckCount;

  /// Zeroes [_freshnessCheckCount] before a measured validation pass.
  @visibleForTesting
  static void resetFreshnessCheckCount() => _freshnessCheckCount = 0;

  T? _value;
  bool _hasValue = false;
  bool _dirty = true;
  bool _computing = false;
  bool _disposed = false;
  int _listenerEpoch = 0; // incremented on listener mutations (O(n²) guard)
  // Bumped on every successful recompute; the freshness token a dependent
  // Computed compares against.
  int _version = 0;
  // Dependency versions captured at last compute time for freshness validation
  final List<int> _depVersions = [];
  // Last value delivered to listeners; used to detect changes across batch reads
  T? _lastDelivered;
  bool _hasDelivered = false;

  /// Current derived value. O(1) — returns the cache unless a dependency
  /// changed since the last compute.
  ///
  /// Inside a [batch], reads validate freshness: if any dependency changed
  /// since the last compute, the cache is stale and recompute runs immediately
  /// (the dirty flag won't be set until the batch flushes). A dependency that
  /// is itself a [Computed] is validated the same way, so an outer value never
  /// serves a cache built from an inner value the batch already invalidated.
  @override
  T get value {
    _assertNotDisposed();
    if (_dirty || !_hasValue || _isStale()) {
      _recompute();
    }
    return _value as T;
  }

  /// Check if any dependency changed since the last compute (batch freshness).
  ///
  /// [memo] carries the answers already established by this validation pass.
  /// A [Computed] reached from several parents — the same node in two branches
  /// of a layered diamond — is validated once per pass instead of once per
  /// path: without it the pass costs O(2^depth) on a graph of O(depth) nodes.
  bool _isStale({_FreshnessMemo? memo}) {
    if (!_hasValue) return false; // nothing cached to be stale
    if (_dependencies.isEmpty) return false; // nothing can invalidate it
    if (_depVersions.length != _dependencies.length) return true;
    // Created at the first computed dependency of the pass, so a graph of
    // plain signals keeps this check allocation-free.
    _FreshnessMemo? seen = memo;
    for (var i = 0; i < _dependencies.length; i++) {
      final dep = _dependencies[i];
      final captured = _depVersions[i];
      if (dep is Signal) {
        if (dep.version != captured) return true;
      } else if (dep is Computed) {
        final answers = seen ??= <_FreshnessKey, bool>{};
        final key = _FreshnessKey(dep, captured);
        final cached = answers[key];
        if (cached != null) {
          if (cached) return true;
          continue;
        }
        final changed = dep._mayHaveChangedSince(captured, answers);
        answers[key] = changed;
        if (changed) return true;
      }
    }
    return false;
  }

  /// Whether this computed's value may differ from the one a reader saw at
  /// [version]: a newer recompute, a pending invalidation, or a cache of its
  /// own that is already stale. Never recomputes — the caller decides.
  bool _mayHaveChangedSince(int version, _FreshnessMemo? memo) {
    _freshnessCheckCount++;
    if (_disposed) return false;
    if (_version != version) return true;
    return _dirty || !_hasValue || _isStale(memo: memo);
  }

  /// Subscribe to derived value changes. Returns an unsubscribable
  /// [SignalSubscription]. The current value is delivered synchronously at
  /// subscribe time; while at least one subscriber is attached, dependency
  /// changes recompute and push immediately.
  @override
  SignalSubscription listen(void Function(T value) callback) {
    _assertNotDisposed();
    final enteringPushMode = _listeners.isEmpty;
    final listener = _ComputedListener<T>(callback);
    _listeners.add(listener);
    _listenerEpoch++; // mutation guard for O(n²) avoidance
    // Eager delivery of current value (same cold-start contract as Signal).
    try {
      callback(value);
      if (enteringPushMode) {
        // Lazy → push transition: baseline the delivery tracker at what this
        // subscriber just received. `_lastDelivered` still holds the value
        // from an earlier push session, so a later change back to it would be
        // compared against a stale baseline and suppressed. Only reset when
        // there are no other subscribers — their pending notification stands.
        _lastDelivered = _value;
        _hasDelivered = true;
      }
    } catch (e, st) {
      // Eager delivery failed — remove the registration before propagating
      _listeners.remove(listener);
      _listenerEpoch++;
      Error.throwWithStackTrace(e, st);
    }
    return SignalSubscription(() {
      _listeners.remove(listener);
      _listenerEpoch++; // mutation guard for O(n²) avoidance
    });
  }

  /// Transform this computed into a derived [Signal] of type [R].
  ///
  /// The derived signal disposes together with this computed when
  /// [autoDispose] is true (default).
  @override
  Signal<R> map<R>(R Function(T value) transform, {bool autoDispose = true}) {
    final derived = Signal<R>(transform(value));
    final sub = listen((v) {
      // Same shape as [Signal.map]: the transform is the user's code and it
      // runs before the write, so the disposal it can cause is only visible
      // after it returns.
      final next = transform(v);
      if (derived.isDisposed) return;
      derived.value = next;
    });
    // A transform that disposed the scope owning `derived` during the eager
    // delivery above leaves this computed subscribed to a dead output: cancel
    // before installing the hooks, which a disposed signal ignores anyway.
    if (derived.isDisposed) {
      sub.cancel();
      return derived;
    }
    // Cancel the subscription when the mapped output is disposed, even if this
    // computed remains alive. The parent registration is removed at the same
    // time: otherwise this computed's dispose hooks keep every disposed output
    // (and its last value) alive until the computed itself is disposed.
    final removeParentHook = _onDispose(() {
      sub.cancel();
      if (autoDispose) derived.dispose();
    });
    derived.onDispose(() {
      sub.cancel();
      removeParentHook();
    });
    return derived;
  }

  /// Dispose this computed: cancel all dependency subscriptions, release
  /// listeners, and run dispose hooks. Idempotent.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final hooks = List.of(_disposeHooks);
    _disposeHooks.clear();
    _listeners.clear();
    _listenerEpoch++; // mutation guard for O(n²) avoidance
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    for (final hook in hooks) {
      hook();
    }
  }

  bool get isDisposed => _disposed;

  // ── Internal ──

  void _assertNotDisposed() {
    if (_disposed) throw StateError('Computed has been disposed.');
  }

  void _recompute() {
    if (_computing) {
      throw StateError(
        'Computed value was read inside its own compute callback.',
      );
    }
    _computing = true;
    try {
      _value = _compute();
      _hasValue = true;
      _dirty = false;
      _version++;
      // Capture dependency versions for freshness validation (batch staleness fix)
      _depVersions.clear();
      for (final dep in _dependencies) {
        _depVersions.add(_depVersionOf(dep));
      }
    } finally {
      _computing = false;
    }
  }

  /// The freshness token a dependency reports at compute time: a [Signal]
  /// bumps on every accepted write, a [Computed] on every recompute. Anything
  /// else has no token and is never validated.
  int _depVersionOf(ReadonlySignal<dynamic> dep) {
    if (dep is Signal) return dep.version;
    if (dep is Computed) return dep._version;
    return 0;
  }

  void _markDirty() {
    if (_disposed) return;
    if (_listeners.isEmpty) {
      // Lazy mode: nobody is reading — just invalidate.
      _dirty = true;
      return;
    }
    // Push mode: subscribers are readers — recompute now, notify on change.
    _dirty = true; // a failed recompute must leave the cache invalid for retry
    final hadValue = _hasDelivered;
    final previous = _lastDelivered;
    _recompute();
    final changed =
        !hadValue || !(identical(previous, _value) || previous == _value);
    if (changed) {
      _lastDelivered = _value;
      _hasDelivered = true;
      _notifyListeners();
    }
  }

  void _notifyListeners() {
    final snapshot = List.of(_listeners);
    final epoch = _listenerEpoch;
    for (final listener in snapshot) {
      if (_disposed) return;
      // Only check contains() if the list was mutated (O(n²) → O(n) fast path)
      if (epoch != _listenerEpoch && !_listeners.contains(listener)) continue;
      listener.callback(_value as T);
    }
  }

  /// Register [hook] to run when this computed is disposed. Returns a function
  /// that removes the hook again (a hook whose resource is already gone must
  /// not keep it — and what it captures — alive).
  void Function() _onDispose(void Function() hook) {
    _disposeHooks.add(hook);
    return () {
      _disposeHooks.remove(hook);
    };
  }
}

/// A dependency and the version a caller captured for it — the identity of one
/// freshness question inside a validation pass.
///
/// Equality is IDENTITY-based on the dependency, not `==`: [Computed] is an
/// ordinary class, so a subclass may override `==`/`hashCode`, and two
/// distinct dependencies that compare equal must never share a memo entry. A
/// Dart record compares its fields with `==` and is therefore the wrong key
/// here.
class _FreshnessKey {
  _FreshnessKey(this.computed, this.capturedVersion);

  final Computed<dynamic> computed;
  final int capturedVersion;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _FreshnessKey &&
          identical(other.computed, computed) &&
          other.capturedVersion == capturedVersion);

  @override
  int get hashCode => Object.hash(identityHashCode(computed), capturedVersion);

  @override
  String toString() =>
      '_FreshnessKey(${identityHashCode(computed)}, $capturedVersion)';
}

/// Answers established by the current validation pass. A pair's answer cannot
/// change mid-pass (no validation step recomputes), so reusing it is sound.
typedef _FreshnessMemo = Map<_FreshnessKey, bool>;

/// Internal listener wrapper. Identity-based equality so cancellation
/// and the mid-notification membership check are precise.
class _ComputedListener<T> {
  _ComputedListener(this.callback);
  final void Function(T value) callback;

  @override
  bool operator ==(Object other) => identical(this, other);
  @override
  int get hashCode => identityHashCode(this);
}
