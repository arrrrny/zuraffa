/// Deterministic fault injection for tests (issue #2303).
///
/// A [FaultInjector] decides — by call-count, by a predicate over the request,
/// or by a virtual-clock deadline — when the next call should fail, and yields
/// the [AppFailure] to raise. [FaultInjectingDataSource] wraps a read delegate
/// and THROWS the injected failure (data sources throw);
/// [FaultInjectingService] wraps a call delegate and RETURNS it as a
/// `Result.failure` (services return `Result`). Neither uses an `Impl` suffix
/// (issue #2196): the role is in the name.
library;

import 'package:zuraffa_core/zuraffa_core.dart';

/// A deterministic, stateful fault schedule (issue #2303).
///
/// Configure any of [failOnCall] (1-based call index), [predicate] (over the
/// request) or [deadline] (a virtual instant, read through [clock]); the first
/// matching rule fires. With nothing configured, [nextFault] never faults.
///
/// A [deadline] requires an explicit [clock]: the schedule is deterministic
/// only when time is read from an injected clock, never the wall clock, so
/// supplying a [deadline] without a [clock] throws an [ArgumentError]. The
/// call-count and predicate schedules need no clock and stay valid without one.
class FaultInjector {
  /// A schedule with the given call-count, predicate and deadline rules.
  ///
  /// Supplying [deadline] without [clock] throws an [ArgumentError] — a
  /// deadline read from the wall clock is non-deterministic.
  FaultInjector({
    this.failOnCall,
    this.predicate,
    this.deadline,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (deadline != null && clock == null) {
      throw ArgumentError(
        'a deadline schedule requires an explicit clock; pass a '
        'deterministic clock (e.g. VirtualClockProvider.call) so the '
        'deadline is not read from the wall clock',
      );
    }
  }

  /// The 1-based call index that throws, or `null` to disable call-count rules.
  final int? failOnCall;

  /// A predicate over the request; a `true` result throws, or `null` to disable.
  final bool Function(Object? request)? predicate;

  /// A virtual instant after which every call throws, or `null` to disable.
  final DateTime? deadline;

  final DateTime Function() _clock;

  int _calls = 0;

  /// How many calls have been evaluated so far.
  int get callCount => _calls;

  /// Evaluate one call, returning the [AppFailure] to inject or `null` to pass.
  AppFailure? nextFault(Object? request) {
    _calls++;
    final failOnCall = this.failOnCall;
    if (failOnCall != null && _calls == failOnCall) {
      return AppFailure.timeout(
        message: 'injected fault on call $_calls',
        isRetryable: true,
      );
    }
    final predicate = this.predicate;
    if (predicate != null && predicate(request)) {
      return AppFailure.network(
        message: 'injected fault by predicate',
        isRetryable: true,
      );
    }
    final deadline = this.deadline;
    if (deadline != null && !_clock().isBefore(deadline)) {
      return AppFailure.timeout(
        message: 'injected fault past deadline',
        isRetryable: true,
      );
    }
    return null;
  }
}

/// A data source wrapper that injects deterministic faults (issue #2303).
///
/// [next] throws the injector's [AppFailure] when a rule fires, otherwise it
/// delegates to [read]. The entity type is [T].
class FaultInjectingDataSource<T> {
  /// A source reading through [read], guarded by [injector].
  FaultInjectingDataSource({
    required Future<T> Function() read,
    FaultInjector? injector,
  }) : _read = read,
       injector = injector ?? FaultInjector();

  final Future<T> Function() _read;

  /// The fault schedule guarding this source.
  final FaultInjector injector;

  /// The next read, or a thrown [AppFailure] when the injector fires.
  ///
  /// A data source has no request object, so the injector's [FaultInjector.predicate]
  /// always sees `null` here — only the call-count and deadline rules can fire
  /// on a data source. Use [FaultInjectingService] when a predicate over the
  /// request is needed.
  Future<T> next() async {
    final fault = injector.nextFault(null);
    if (fault != null) throw fault;
    return _read();
  }

  /// How many calls have been evaluated.
  int get callCount => injector.callCount;
}

/// A service wrapper that injects deterministic faults (issue #2303).
///
/// [callWithFault] returns the injector's failure as a `Result.failure` when a
/// rule fires, otherwise it returns `Result.success` of the [call] delegate.
/// The request type is [S].
class FaultInjectingService<S> {
  /// A service calling through [call], guarded by [injector].
  FaultInjectingService({
    required Future<S> Function(Object? request) call,
    FaultInjector? injector,
  }) : _call = call,
       injector = injector ?? FaultInjector();

  final Future<S> Function(Object? request) _call;

  /// The fault schedule guarding this service.
  final FaultInjector injector;

  /// Invoke the service, surfacing an injected fault as a `Result.failure`.
  Future<Result<S, AppFailure>> callWithFault(Object? request) async {
    final fault = injector.nextFault(request);
    if (fault != null) return Result.failure(fault);
    return Result.success(await _call(request));
  }

  /// How many calls have been evaluated.
  int get callCount => injector.callCount;
}
