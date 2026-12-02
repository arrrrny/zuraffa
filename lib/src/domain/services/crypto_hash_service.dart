import 'package:zuraffa_core/zuraffa_core.dart';

/// Behavioral contract for cryptographic hashing.
abstract interface class CryptoHashService {
  /// Computes the SHA-256 digest of [input] as a lowercase hex string.
  Result<String, AppFailure> sha256Hex(String input, ZfaContext ctx);

  /// Computes the SHA-256 digest of [input] as a standard Base64 string.
  Result<String, AppFailure> sha256Base64(String input, ZfaContext ctx);
}
