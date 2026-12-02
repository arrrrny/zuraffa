import 'package:zuraffa_core/zuraffa_core.dart';

/// Behavioral contract for generating unique or deterministic identifiers.
abstract interface class RandomIdService {
  /// Generates a new identifier.
  Result<String, AppFailure> generate(ZfaContext ctx);

  /// Generates a new identifier prefixed with [prefix].
  Result<String, AppFailure> generateWithPrefix(String prefix, ZfaContext ctx);
}
