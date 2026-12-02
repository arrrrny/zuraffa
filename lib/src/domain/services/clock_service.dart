import 'package:zuraffa_core/zuraffa_core.dart';

/// Behavioral contract for reading the current time and elapsed monotonic duration.
abstract interface class ClockService {
  /// Returns the current wall-clock / virtual time.
  Result<DateTime, AppFailure> now(ZfaContext ctx);

  /// Returns the current time as milliseconds since the Unix epoch.
  Result<int, AppFailure> nowMs(ZfaContext ctx);

  /// Returns the monotonic or virtual duration elapsed since creation/epoch.
  Result<Duration, AppFailure> elapsed(ZfaContext ctx);
}
