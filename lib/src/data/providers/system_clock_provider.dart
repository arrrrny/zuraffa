import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/clock_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Wall-clock [ClockService] provider backed by `DateTime.now()` (issue #2304).
///
/// [now] and [nowMs] read the wall-clock source; [elapsed] reads a monotonic
/// source started at construction, so a backward wall-clock move can never
/// yield a negative or decreasing duration.
final class SystemClockProvider implements ClockService {
  /// Creates a system clock provider with optional injected [nowSource]
  /// (wall clock) and [elapsedSource] (monotonic duration since construction).
  SystemClockProvider({
    DateTime Function()? nowSource,
    Duration Function()? elapsedSource,
  }) : _clock = nowSource ?? DateTime.now,
       _elapsed = elapsedSource ?? _defaultElapsed();

  final DateTime Function() _clock;
  final Duration Function() _elapsed;

  @override
  Result<DateTime, AppFailure> now(ZfaContext ctx) {
    try {
      return Result.success(runGuarded(ctx, _clock));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<int, AppFailure> nowMs(ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () => _clock().millisecondsSinceEpoch),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<Duration, AppFailure> elapsed(ZfaContext ctx) {
    try {
      return Result.success(runGuarded(ctx, _elapsed));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  /// A monotonic elapsed source started now, immune to wall-clock changes.
  static Duration Function() _defaultElapsed() {
    final stopwatch = Stopwatch()..start();
    return () => stopwatch.elapsed;
  }
}
