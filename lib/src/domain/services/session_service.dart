import 'package:zuraffa/src/session/session.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Pure-Dart behavioral contract for scoped session state management.
abstract interface class SessionService {
  /// Creates and stores a session under `(scope, type, key)`.
  Future<Result<Session, AppFailure>> create(
    String type,
    String key,
    Map<String, dynamic> payload,
    ZfaContext ctx, {
    String scope,
    String? id,
  });

  /// Reads the live session at `(scope, type, key)`, or `null` when absent/expired.
  Future<Result<Session?, AppFailure>> get(
    String type,
    String key,
    ZfaContext ctx, {
    String scope,
  });

  /// Clears the session at `(scope, type, key)`, returning whether one was removed.
  Future<Result<bool, AppFailure>> clear(
    String type,
    String key,
    ZfaContext ctx, {
    String scope,
  });
}
