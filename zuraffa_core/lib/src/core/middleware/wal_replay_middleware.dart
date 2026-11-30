import 'dart:async';

import '../failure.dart';
import '../result.dart';
import '../supervisor/zfa_wal_journal.dart';
import 'telemetry_cost_middleware.dart'
    show zfaIntentDigest, zfaIntentName, zfaIntentReplaySafe, zfaIntentToWire;
import 'zfa_middleware.dart';

/// Built-in middleware that journals an intent to the run's write-ahead log
/// before it executes (ZFA-015).
///
/// On the way in it writes a `intent` record — the intent's digest
/// ([zfaIntentDigest], falling back to its name), its replay-safety
/// ([zfaIntentReplaySafe]) and its wire form ([zfaIntentToWire]) — and flushes
/// it to disk **before** calling `next`, so a crash mid-execution leaves a
/// durable, replayable record. When `next` returns a successful [Result] the
/// middleware writes a `committed` record; a failed `next` leaves the intent
/// uncommitted, which is exactly what [ZfaSupervisor] reconciles on restart.
///
/// Pair it with a [ZfaSupervisor] over the same [journal] to get
/// pre-execution journaling plus bounded crash-restart recovery.
class WalReplayMiddleware<I, O> implements ZfaMiddleware<I, O> {
  /// Creates a WAL middleware writing to [journal].
  const WalReplayMiddleware({required this.journal});

  /// The run's write-ahead journal.
  final ZfaWalJournal journal;

  @override
  Future<Result<O, AppFailure>> intercept(
    I intent,
    ZfaMiddlewareContext ctx,
    NextUseCase<I, O> next,
  ) async {
    final metadata = intent as Object;
    final digest = zfaIntentDigest(metadata) ?? zfaIntentName(metadata);
    await journal.appendIntent(
      intentDigest: digest,
      replaySafe: zfaIntentReplaySafe(metadata),
      wire: zfaIntentToWire(metadata),
    );

    final result = await next(intent, ctx);
    if (result.isSuccess) {
      await journal.appendCommitted(intentDigest: digest);
    }
    return result;
  }
}
