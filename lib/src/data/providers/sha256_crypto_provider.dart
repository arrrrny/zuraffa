import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/crypto_hash_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// SHA-256 [CryptoHashService] provider (issue #2304).
final class Sha256CryptoProvider implements CryptoHashService {
  @override
  Result<String, AppFailure> sha256Hex(String input, ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(ctx, () => sha256.convert(utf8.encode(input)).toString()),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Result<String, AppFailure> sha256Base64(String input, ZfaContext ctx) {
    try {
      return Result.success(
        runGuarded(
          ctx,
          () => base64Encode(sha256.convert(utf8.encode(input)).bytes),
        ),
      );
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
