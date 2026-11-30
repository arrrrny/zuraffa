import 'dart:collection';

/// Internal coordination hook implemented by computed nodes so a single signal
/// write can mark every affected computed dirty before any of them recomputes
/// or delivers — the precondition for glitch-free diamond updates.
abstract class ZfaPropagationNode {
  void deliverPendingZfa();
}

// ── Propagation coordination ────────────────────────────────────────────────
//
// A signal write opens a scope, notifies ALL of its listeners (each dependent
// computed merely marks itself dirty and schedules itself), then closes the
// scope. Only the closing edge drains the scheduled nodes. That ordering is
// what prevents a diamond from delivering an intermediate value: both `b` and
// `c` are invalidated before `d` is allowed to recompute.
int _propagationDepth = 0;
final LinkedHashSet<ZfaPropagationNode> _pendingComputed =
    LinkedHashSet<ZfaPropagationNode>();
bool _flushingComputed = false;

void zfaEnterPropagation() => _propagationDepth++;

void zfaExitPropagation() {
  if (_propagationDepth > 0) _propagationDepth--;
  if (_propagationDepth == 0) _flushComputed();
}

void zfaScheduleComputed(ZfaPropagationNode node) {
  _pendingComputed.add(node);
  if (_propagationDepth == 0) _flushComputed();
}

void _flushComputed() {
  if (_flushingComputed || _pendingComputed.isEmpty) return;
  _flushingComputed = true;
  Object? firstError;
  StackTrace? firstStack;
  try {
    while (_pendingComputed.isNotEmpty) {
      final batch = _pendingComputed.toList(growable: false);
      _pendingComputed.clear();
      for (final node in batch) {
        try {
          node.deliverPendingZfa();
        } on Object catch (e, st) {
          firstError ??= e;
          firstStack ??= st;
        }
      }
    }
  } finally {
    _flushingComputed = false;
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStack!);
  }
}

/// Runs every hook even when one throws, then rethrows the FIRST failure with
/// its original stack trace. A throwing hook must never strand the cleanup
/// behind it (the node is already marked disposed and its hooks cleared).
void zfaRunDisposeHooks(Iterable<void Function()> hooks) {
  Object? firstError;
  StackTrace? firstStack;
  for (final hook in hooks) {
    try {
      hook();
    } on Object catch (e, st) {
      firstError ??= e;
      firstStack ??= st;
    }
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStack!);
  }
}

/// A pure-Dart signal primitive for Zuraffa v8 with Expando + WeakReference owner bindings.
class ZfaSignal<T> implements ZfaReadonlySignal<T> {
  ZfaSignal(T initialValue, {Object? owner, bool Function(T a, T b)? equals})
    : _value = initialValue,
      _equals = equals ?? _defaultEquals,
      _listeners = [] {
    if (owner != null) {
      _bindOwner(owner, this);
    }
  }

  T _value;
  int _version = 0;
  int get version => _version;
  final bool Function(T a, T b) _equals;
  final List<_ZfaSignalListener<T>> _listeners;
  int _listenerEpoch = 0;
  bool _disposed = false;

  // Weak back-reference to the owner this signal is registered under, so an
  // individual dispose can unlink itself from the owner's expando list without
  // the signal holding a strong reference to its owner (#2271).
  WeakReference<Object>? _ownerRef;

  // Set while this signal is notifying its listeners, so a write made by a
  // listener during notification is queued as a follow-up pass instead of
  // recursing (#2271).
  bool _notifying = false;
  bool _pendingNotify = false;

  // Expando for weak ownership tracking. There is deliberately NO strong
  // global registry: a signal owned by an expando key must become collectible
  // as soon as its owner and its callers drop it.
  static final Expando<List<ZfaSignal<dynamic>>> _ownerExpando =
      Expando<List<ZfaSignal<dynamic>>>();

  static void _bindOwner(Object owner, ZfaSignal<dynamic> signal) {
    final list = _ownerExpando[owner] ??= [];
    list.add(signal);
    signal._ownerRef = WeakReference<Object>(owner);
  }

  void _unlinkOwner() {
    final ref = _ownerRef;
    if (ref == null) return;
    _ownerRef = null;
    final owner = ref.target;
    if (owner == null) return;
    final list = _ownerExpando[owner];
    if (list == null) return;
    list.remove(this);
    if (list.isEmpty) _ownerExpando[owner] = null;
  }

  /// Automatically dispose all signals owned by [owner] (via WeakReference / Expando).
  static void disposeOwner(Object owner) {
    final list = _ownerExpando[owner];
    if (list == null) return;
    _ownerExpando[owner] = null;
    final signals = List<ZfaSignal<dynamic>>.from(list);
    zfaRunDisposeHooks(signals.map((s) => s.dispose));
  }

  @override
  T get value {
    _assertNotDisposed();
    return _value;
  }

  set value(T newValue) {
    _assertNotDisposed();
    if (_equals(_value, newValue)) return;
    _value = newValue;
    _version++;
    if (_batchDepth > 0) {
      _pendingSignals.add(this);
    } else if (_notifying) {
      // A listener is writing to this same signal while it is being notified.
      // Queue a follow-up pass instead of recursing, so every listener sees
      // the current pass's value before the queued value is delivered (#2271).
      _pendingNotify = true;
    } else {
      _notify();
    }
  }

  void update(T Function(T current) updater) {
    value = updater(_value);
  }

  @override
  ZfaSignalSubscription listen(void Function(T value) callback) {
    _assertNotDisposed();
    final listener = _ZfaSignalListener<T>(callback);
    _listeners.add(listener);
    _listenerEpoch++;
    try {
      callback(_value);
    } on Object {
      _listeners.remove(listener);
      _listenerEpoch++;
      rethrow;
    }
    return ZfaSignalSubscription(() {
      _listeners.remove(listener);
      _listenerEpoch++;
    });
  }

  @override
  ZfaSignal<R> map<R>(
    R Function(T value) transform, {
    bool autoDispose = true,
  }) {
    final derived = ZfaSignal<R>(transform(_value));
    if (derived.isDisposed) return derived;
    final sub = listen((v) {
      final next = transform(v);
      if (derived.isDisposed) return;
      derived.value = next;
    });
    if (derived.isDisposed) {
      sub.cancel();
      return derived;
    }
    // Keep the remover so a disposed mapping does not leave a capturing hook
    // in this (possibly long-lived) source's hook list forever.
    void Function()? removeParentHook;
    if (autoDispose) {
      removeParentHook = onDispose(() => derived.dispose());
    }
    derived.onDispose(() {
      sub.cancel();
      removeParentHook?.call();
    });
    return derived;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unlinkOwner();
    final hooks = _disposeHooks;
    _disposeHooks = null;
    _listeners.clear();
    _listenerEpoch++;
    zfaRunDisposeHooks(hooks ?? const <void Function()>[]);
  }

  bool get isDisposed => _disposed;

  void _assertNotDisposed() {
    if (_disposed) throw StateError('ZfaSignal has been disposed.');
  }

  void _notify() {
    if (_disposed) return;
    _notifying = true;
    Object? firstError;
    StackTrace? firstStack;
    // Keep the whole listener pass in one propagation scope: every dependent
    // computed is invalidated before the first of them is allowed to deliver.
    zfaEnterPropagation();
    try {
      // Capture a fixed value for this pass: a listener that reads or writes
      // the signal mid-pass must not change what the remaining listeners in
      // this pass receive (#2271).
      final value = _value;
      final snapshot = _listeners.toList(growable: false);
      final epoch = _listenerEpoch;
      for (final listener in snapshot) {
        if (_disposed) break;
        if (epoch != _listenerEpoch && !_listeners.contains(listener)) continue;
        try {
          listener.callback(value);
        } on Object catch (e, st) {
          // A throwing callback must not stop later listeners — in particular
          // the computed-subscription listeners that invalidate dependents.
          firstError ??= e;
          firstStack ??= st;
        }
      }
    } finally {
      zfaExitPropagation();
      _notifying = false;
    }
    // Deliver same-signal writes queued during the pass above in order, each as
    // its own propagation scope, before reporting any listener failure.
    while (_pendingNotify && !_disposed) {
      _pendingNotify = false;
      _notify();
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  List<void Function()>? _disposeHooks;

  void Function() onDispose(void Function() hook) {
    if (_disposed) return () {};
    _disposeHooks ??= [];
    _disposeHooks!.add(hook);
    return () {
      _disposeHooks?.remove(hook);
    };
  }

  static bool _defaultEquals<T>(T a, T b) => identical(a, b) || a == b;
}

/// A handle to a subscription created by [ZfaSignal.listen] or
/// [ZfaReadonlySignal.listen]. Call [cancel] to stop receiving updates.
class ZfaSignalSubscription {
  ZfaSignalSubscription(this._cancel);
  final void Function() _cancel;
  void cancel() => _cancel();
}

class _ZfaSignalListener<T> {
  _ZfaSignalListener(this.callback);
  final void Function(T value) callback;

  @override
  bool operator ==(Object other) => identical(this, other);
  @override
  int get hashCode => identityHashCode(this);
}

/// A read-only view of a reactive value: a [value] getter and a [listen]
/// subscription, with no write surface. Implemented by [ZfaSignal] and
/// [ZfaComputed].
abstract class ZfaReadonlySignal<T> {
  T get value;
  ZfaSignalSubscription listen(void Function(T value) callback);
  ZfaSignal<R> map<R>(R Function(T value) transform, {bool autoDispose = true});
}

// Batching support
int _batchDepth = 0;
final LinkedHashSet<ZfaSignal<dynamic>> _pendingSignals = LinkedHashSet();

T batch<T>(T Function() callback) {
  _batchDepth++;
  try {
    return callback();
  } finally {
    _batchDepth--;
    if (_batchDepth == 0) {
      _flushBatch();
    }
  }
}

void _flushBatch() {
  if (_pendingSignals.isEmpty && _pendingComputed.isEmpty) return;
  _batchDepth++;
  Object? firstError;
  StackTrace? firstStack;
  try {
    // Drain both pending queues to a stable state before returning. Each wave
    // keeps its signal notifications in one propagation scope so computed
    // delivery (which runs at the scope's close) cannot start before every
    // sibling invalidation. A computed listener that writes to another signal
    // re-queues it; the outer loop runs those waves until nothing is pending
    // (#2271) — otherwise the second signal's listeners stay stale until the
    // next batch.
    while (_pendingSignals.isNotEmpty || _pendingComputed.isNotEmpty) {
      zfaEnterPropagation();
      try {
        while (_pendingSignals.isNotEmpty) {
          final pending = _pendingSignals.toList(growable: false);
          _pendingSignals.clear();
          for (final signal in pending) {
            if (signal._disposed) continue;
            try {
              signal._notify();
            } on Object catch (e, st) {
              firstError ??= e;
              firstStack ??= st;
            }
          }
        }
      } finally {
        zfaExitPropagation();
      }
    }
  } finally {
    _batchDepth--;
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStack!);
  }
}
