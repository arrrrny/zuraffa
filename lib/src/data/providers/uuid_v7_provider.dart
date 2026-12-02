import 'package:uuid/uuid.dart';
import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/random_id_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// UUIDv7-backed [RandomIdService] provider (issue #2304).
final class UuidV7Provider implements RandomIdService {
  /// Creates a UUIDv7 provider with optional injected [uuid] generator.
  UuidV7Provider({Uuid? uuid}) : _uuid = uuid ?? Uuid();

  final Uuid _uuid;

  @override
  Result<String, AppFailure> generate(ZfaContext ctx) {
    try {
      return Result.success(runGuarded(ctx, () => _uuid.v7()));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<String, AppFailure> generateWithPrefix(String prefix, ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () {
          final id = _uuid.v7();
          if (prefix.isEmpty) {
            return id;
          }
          return '$prefix-$id';
        }),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
