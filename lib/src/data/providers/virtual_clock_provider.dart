import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/clock_service.dart';
import 'package:zuraffa/src/simulation/worlds/virtual_clock.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Seed-deterministic virtual [ClockService] provider (issue #2304).
final class VirtualClockProvider implements ClockService {
  /// Creates a virtual clock provider deterministically seeded by [seed].
  VirtualClockProvider([int seed = 0]) : _clock = VirtualClock(seed);

  /// Creates a virtual clock provider pinned to [epochMs].
  VirtualClockProvider.atEpoch(int epochMs)
    : _clock = VirtualClock.atEpoch(epochMs);

  final VirtualClock _clock;

  /// Advances virtual time by [duration].
  void advance(Duration duration) {
    _clock.advance(duration.inMilliseconds);
  }

  @override
  Result<DateTime, AppFailure> now(ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(
          ctx,
          () => DateTime.fromMillisecondsSinceEpoch(_clock.nowMs, isUtc: true),
        ),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<int, AppFailure> nowMs(ZfaContext ctx) {
    try {
      return Result.success(runGuarded(ctx, () => _clock.nowMs));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<Duration, AppFailure> elapsed(ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () => Duration(milliseconds: _clock.elapsedMs)),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
