import 'dart:async';

import '../failure.dart';
import '../result.dart';
import 'zfa_wal_journal.dart';

/// Re-executes one uncommitted intent during recovery (ZFA-015).
///
/// The supervisor calls this for every uncommitted `replaySafe: true` intent it
/// finds on (re)start. A successful replay commits the intent in the WAL; a
/// failed replay stops recovery and its failure is returned.
typedef ZfaReplayHandler<O> =
    Future<Result<O, AppFailure>> Function(ZfaWalRecord intent);

/// A crash-restart supervisor bounded by [restartLimit] (ZFA-015).
///
/// [supervise] runs [body] and, when [body] throws (a simulated process crash),
/// restarts it up to [restartLimit] times — never an unbounded loop. Before the
/// first attempt and after every crash it reconciles the [journal]:
///
/// - an uncommitted `replaySafe: true` intent is auto-replayed through [replay]
///   and committed on success;
/// - an uncommitted `replaySafe: false` intent (or a replay-safe intent with no
///   [replay] handler) surfaces [AppFailure.interrupted] and stops recovery —
///   a non-idempotent side effect must never be replayed blindly.
///
/// [crashCount] counts the crashes since the last verified commit and resets to
/// `0` only after [body] returns a successful [Result] — the verified receipt
/// that the [WalReplayMiddleware] writes as a `committed` record.
class ZfaSupervisor<O> {
  /// Creates a supervisor over [journal] with the given [restartLimit].
  ZfaSupervisor({this.restartLimit = 5, required this.journal, this.replay});

  /// The maximum number of restarts after the first attempt.
  final int restartLimit;

  /// The run's write-ahead journal, reconciled on every (re)start.
  final ZfaWalJournal journal;

  /// Replays an uncommitted replay-safe intent, when one is configured.
  final ZfaReplayHandler<O>? replay;

  int _crashCount = 0;

  /// The number of crashes since the last verified commit.
  int get crashCount => _crashCount;

  /// Runs [body] under crash-restart supervision.
  ///
  /// Returns [body]'s successful [Result] (resetting [crashCount]), its
  /// non-crash failure [Result] unchanged, an [AppFailure.interrupted] when an
  /// uncommitted non-replay-safe intent blocks recovery (or when a torn /
  /// unreadable WAL makes reconciliation fail), or an
  /// [AppFailure.interrupted] naming the restart limit once it is exceeded.
  Future<Result<O, AppFailure>> supervise(
    Future<Result<O, AppFailure>> Function() body,
  ) async {
    final recovered = await _safeReconcile();
    if (recovered case final blocked?) return blocked;

    while (true) {
      final Result<O, AppFailure> result;
      try {
        result = await body();
      } on Object catch (error) {
        _crashCount++;
        if (_crashCount > restartLimit) {
          return Result.failure(
            AppFailure.interrupted(
              message:
                  'Supervisor exceeded restartLimit ($restartLimit) after '
                  'repeated crashes: $error',
              code: 'wal_restart_limit',
            ),
          );
        }
        final blocked = await _safeReconcile();
        if (blocked case final b?) return b;
        continue;
      }

      if (result.isSuccess) {
        // A verified receipt committed — the crash budget is fresh again.
        _crashCount = 0;
      }
      return result;
    }
  }

  /// Wraps [_reconcile] so a torn or unreadable WAL becomes a blocking
  /// [AppFailure.interrupted] instead of an unhandled throw — the crash-recovery
  /// path must return a [Result] exactly when a crash left a bad log.
  Future<Result<O, AppFailure>?> _safeReconcile() async {
    try {
      return await _reconcile();
    } on Object catch (error) {
      return Result.failure(
        AppFailure.interrupted(
          message: 'WAL reconcile failed: $error',
          code: 'wal_replay_failed',
        ),
      );
    }
  }

  /// Reconciles the WAL, returning a blocking failure when recovery cannot
  /// proceed, or `null` when the journal is clean (or fully replayed).
  Future<Result<O, AppFailure>?> _reconcile() async {
    final uncommitted = await journal.uncommittedIntents();
    for (final record in uncommitted) {
      final handler = replay;
      if (!record.replaySafe || handler == null) {
        return Result.failure(
          AppFailure.interrupted(
            message:
                'Uncommitted non-replay-safe intent "${record.intentDigest}" '
                'survived a crash and cannot be auto-replayed',
            intentDigest: record.intentDigest,
          ),
        );
      }
      final replayResult = await handler(record);
      if (replayResult.isFailure) return replayResult;
      await journal.appendCommitted(intentDigest: record.intentDigest);
    }
    return null;
  }
}
