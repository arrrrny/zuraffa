import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/clock_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Wall-clock [ClockService] provider backed by `DateTime.now()` (issue #2304).
final class SystemClockProvider implements ClockService {
  /// Creates a system clock provider with optional injected [nowSource].
  SystemClockProvider({DateTime Function()? nowSource})
    : _clock = nowSource ?? DateTime.now;

  final DateTime Function() _clock;
  DateTime? _startedAt;

  @override
  Result<DateTime, AppFailure> now(ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () {
          final current = _clock();
          _startedAt ??= current;
          return current;
        }),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<int, AppFailure> nowMs(ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () {
          final current = _clock();
          _startedAt ??= current;
          return current.millisecondsSinceEpoch;
        }),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<Duration, AppFailure> elapsed(ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () {
          final current = _clock();
          final started = _startedAt ??= current;
          return current.difference(started);
        }),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
