import 'dart:async';

import 'package:zuraffa_core/zuraffa_core.dart';

/// Cooperative guard checking `ctx.cancellation.isCancelled` and
/// `ctx.deadline.isExpired` before executing [action], and mapping thrown
/// platform/system exceptions into typed [AppFailure] variants (issue #2304).
R runGuarded<R>(ZfaContext ctx, R Function() action) {
  _assertLive(ctx);
  try {
    return action();
  } on AppFailure {
    rethrow;
  } on CancellationTokenException catch (error) {
    throw _mapCancellation(error);
  } on TimeoutException catch (error) {
    throw _mapTimeout(error);
  } on Object catch (error, stackTrace) {
    throw AppFailure.from(error, stackTrace);
  }
}

/// Async variant of [runGuarded] (issue #2304).
Future<R> runGuardedAsync<R>(
  ZfaContext ctx,
  Future<R> Function() action,
) async {
  _assertLive(ctx);
  try {
    return await action();
  } on AppFailure {
    rethrow;
  } on CancellationTokenException catch (error) {
    throw _mapCancellation(error);
  } on TimeoutException catch (error) {
    throw _mapTimeout(error);
  } on Object catch (error, stackTrace) {
    throw AppFailure.from(error, stackTrace);
  }
}

/// Throws when [ctx] is already cancelled or past its deadline. Shared by the
/// sync and async guards so the cooperative pre-check has one source of truth.
void _assertLive(ZfaContext ctx) {
  final cancellation = ctx.cancellation;
  if (cancellation.isCancelled) {
    throw AppFailure.cancelled(
      message: cancellation.reason ?? 'Operation cancelled',
      code: 'CANCELLED',
    );
  }
  final deadline = ctx.deadline;
  if (deadline != null && deadline.isExpired) {
    throw AppFailure.timeout(
      message: 'Operation timed out before completion',
      code: 'TIMEOUT',
      timeout: deadline.remaining.abs(),
    );
  }
}

AppFailure _mapCancellation(CancellationTokenException error) =>
    AppFailure.cancelled(
      message: error.reason ?? 'Operation cancelled',
      code: 'CANCELLED',
    );

AppFailure _mapTimeout(TimeoutException error) => AppFailure.timeout(
  message: error.message ?? 'Operation timed out',
  code: 'TIMEOUT',
);
