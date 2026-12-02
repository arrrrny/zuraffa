import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/session_service.dart';
import 'package:zuraffa/src/session/session.dart';
import 'package:zuraffa/src/session/session_container.dart';
import 'package:zuraffa/src/session/session_exception.dart';
import 'package:zuraffa/src/session/session_persistence.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Session-container-backed [SessionService] provider with optional envelope
/// persistence (issue #2304).
final class StoreSessionProvider implements SessionService {
  /// Creates a session provider over [container] and optional [persistence].
  StoreSessionProvider({
    SessionContainer? container,
    SessionPersistence? persistence,
  }) : _container = container ?? SessionContainer(),
       _persistence = persistence ?? InMemorySessionPersistence();

  final SessionContainer _container;
  final SessionPersistence? _persistence;

  @override
  Future<Result<Session, AppFailure>> create(
    String type,
    String key,
    Map<String, dynamic> payload,
    ZfaContext ctx, {
    String scope = 'default',
    String? id,
  }) async {
    try {
      final session = await runGuardedAsync(ctx, () async {
        try {
          return _container.create(type, key, payload, scope: scope, id: id);
        } on ZuraffaSessionException catch (error) {
          throw AppFailure.policyDenied(
            message: error.message,
            code: error.code,
            reason: 'session_policy',
          );
        }
      });
      final persistence = _persistence;
      if (persistence != null) {
        await runGuardedAsync(ctx, () => persistence.save(_container.toJson()));
      }
      return Result.success(session);
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Future<Result<Session?, AppFailure>> get(
    String type,
    String key,
    ZfaContext ctx, {
    String scope = 'default',
  }) async {
    try {
      final persistence = _persistence;
      if (persistence != null) {
        final envelope = await runGuardedAsync(ctx, persistence.load);
        if (envelope != null) {
          await runGuardedAsync(ctx, () async {
            try {
              _container.loadFromEnvelope(envelope);
            } on ZuraffaSessionException catch (error) {
              throw AppFailure.policyDenied(
                message: error.message,
                code: error.code,
                reason: 'session_policy',
              );
            }
          });
        }
      }
      final session = await runGuardedAsync(
        ctx,
        () async => _container.get(type, key, scope: scope),
      );
      return Result.success(session);
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Future<Result<bool, AppFailure>> clear(
    String type,
    String key,
    ZfaContext ctx, {
    String scope = 'default',
  }) async {
    try {
      final removed = await runGuardedAsync(
        ctx,
        () async => _container.clear(type, key, scope: scope),
      );
      final persistence = _persistence;
      if (persistence != null) {
        await runGuardedAsync(ctx, () => persistence.save(_container.toJson()));
      }
      return Result.success(removed);
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
