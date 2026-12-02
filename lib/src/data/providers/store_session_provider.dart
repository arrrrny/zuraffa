import 'dart:async';

import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/domain/services/session_service.dart';
import 'package:zuraffa/src/session/session.dart';
import 'package:zuraffa/src/session/session_container.dart';
import 'package:zuraffa/src/session/session_exception.dart';
import 'package:zuraffa/src/session/session_persistence.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Session-container-backed [SessionService] provider with optional envelope
/// persistence (issue #2304).
///
/// A `null` [persistence] truly disables persistence (no in-memory default):
/// the container then lives only in memory. When persistence is supplied the
/// stored envelope is restored exactly once before the first mutation, and
/// `get`/`create`/`clear` are serialized on the provider so overlapping calls
/// cannot drop a session that another call just wrote.
final class StoreSessionProvider implements SessionService {
  /// Creates a session provider over [container] and optional [persistence].
  StoreSessionProvider({
    SessionContainer? container,
    SessionPersistence? persistence,
  }) : _container = container ?? SessionContainer(),
       _persistence = persistence;

  final SessionContainer _container;
  final SessionPersistence? _persistence;

  /// Serializes container access so a restore can never clobber a concurrent
  /// mutation (and vice versa).
  Future<void> _tail = Future.value();

  /// Whether the persisted envelope has been restored into [_container].
  bool _restored = false;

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
      return await _serialize(() async {
        await _restoreOnce(ctx);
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
          await runGuardedAsync(
            ctx,
            () => persistence.save(_container.toJson()),
          );
        }
        return Result.success(session);
      });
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
      return await _serialize(() async {
        await _restoreOnce(ctx);
        final session = await runGuardedAsync(
          ctx,
          () async => _container.get(type, key, scope: scope),
        );
        return Result.success(session);
      });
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
      return await _serialize(() async {
        await _restoreOnce(ctx);
        final removed = await runGuardedAsync(
          ctx,
          () async => _container.clear(type, key, scope: scope),
        );
        final persistence = _persistence;
        if (persistence != null) {
          await runGuardedAsync(
            ctx,
            () => persistence.save(_container.toJson()),
          );
        }
        return Result.success(removed);
      });
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  /// Runs [action] after every previously queued operation completes, so the
  /// container is only ever touched by one operation at a time. The returned
  /// future carries [action]'s result (or error) to the caller; the internal
  /// tail swallows errors so one failed operation never wedges the queue.
  Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Restores the persisted envelope into the container once, before the first
  /// operation. A `null` envelope leaves the container empty (creation may
  /// proceed); a load/parse failure propagates so a fresh container never
  /// overwrites an envelope it could not restore.
  Future<void> _restoreOnce(ZfaContext ctx) async {
    if (_restored) return;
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
    _restored = true;
  }
}
