import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/random_id_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Seed-deterministic sequential [RandomIdService] provider (issue #2304).
final class DeterministicIdProvider implements RandomIdService {
  /// Creates a deterministic ID provider from [seed] and [initialCounter].
  DeterministicIdProvider({int seed = 0, int initialCounter = 0})
    : _seed = seed,
      _counter = initialCounter;

  final int _seed;
  int _counter;

  @override
  Result<String, AppFailure> generate(ZfaContext ctx) {
    try {
      return Result.success(runGuarded(ctx, () => 'id-$_seed-${_counter++}'));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<String, AppFailure> generateWithPrefix(String prefix, ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () {
          final current = _counter++;
          if (prefix.isEmpty) {
            return 'id-$_seed-$current';
          }
          return '$prefix-$_seed-$current';
        }),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
