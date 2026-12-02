/// The world differential gate (issue #2303): the same command stream must
/// produce identical outcomes against a reference world and a target driver
/// world.
///
/// A [WorldDifferentialGate] executes an identical [WorldCommand] stream
/// against TWO worlds — a reference in-memory world (the model) and a target
/// driver world (a `Hive`, `SQLite` or `SocketZfaLink` binding) — and asserts
/// that every command yields the same `Result<T, AppFailure>` outcome in both.
/// Any divergence (a different success payload, a success on one side and a
/// failure on the other, or two structurally different failures) is reported
/// as a drift row and fails the report.
///
/// The gate is generic over the outcome type [T] and over the world binding
/// ([ZfaWorld]); the in-memory reference ships as [InMemoryZfaWorld], and a
/// driver binding adapts a real backend to [ZfaWorld].
library;

import 'package:zuraffa_core/zuraffa_core.dart';

/// One command in a differential stream.
///
/// A command is world-agnostic: it produces a `Result<T, AppFailure>` and the
/// gate runs the SAME command against each world binding.
typedef WorldCommand<T> = Future<Result<T, AppFailure>> Function();

/// A world that can execute one command of a differential stream.
///
/// The reference world is an in-memory model; a target driver world adapts a
/// real backend (`Hive`, `SQLite`, `SocketZfaLink`) to this interface.
abstract interface class ZfaWorld<T> {
  /// Execute [command] at stream position [index] and return its outcome.
  Future<Result<T, AppFailure>> run(WorldCommand<T> command, int index);
}

/// The reference in-memory world.
///
/// Runs each command directly. An optional [transform] can perturb the outcome
/// at a given stream position — the seam a test uses to model a target driver
/// that drifts from the reference.
class InMemoryZfaWorld<T> implements ZfaWorld<T> {
  /// A world that runs commands unchanged, or applies [transform].
  InMemoryZfaWorld({this.transform});

  /// An optional per-position outcome transform (the drift seam).
  final Result<T, AppFailure> Function(int index, Result<T, AppFailure> result)?
  transform;

  @override
  Future<Result<T, AppFailure>> run(WorldCommand<T> command, int index) async {
    final result = await command();
    final transform = this.transform;
    return transform == null ? result : transform(index, result);
  }
}

/// One command's differential comparison row.
class WorldDiffRow<T> {
  /// A row comparing the reference and target outcomes at [index].
  const WorldDiffRow({
    required this.index,
    required this.reference,
    required this.target,
    required this.matched,
  });

  /// The command's position in the stream.
  final int index;

  /// The reference world's outcome.
  final Result<T, AppFailure> reference;

  /// The target driver world's outcome.
  final Result<T, AppFailure> target;

  /// Whether both worlds produced the same outcome.
  final bool matched;
}

/// The differential report.
class WorldDifferentialResult<T> {
  /// A report over [rows]; [matched] is true only when every row matched.
  const WorldDifferentialResult({required this.matched, required this.rows});

  /// Whether every command produced identical outcomes in both worlds.
  final bool matched;

  /// The per-command comparison rows, in stream order.
  final List<WorldDiffRow<T>> rows;
}

/// The differential gate: reference world vs target driver world over the same
/// command stream (issue #2303).
class WorldDifferentialGate<T> {
  /// A gate over outcome type [T].
  const WorldDifferentialGate();

  /// Run [commands] against [reference] and [target], comparing outcomes.
  ///
  /// Returns a [WorldDifferentialResult] whose [WorldDifferentialResult.matched]
  /// is true only when every command yields the same outcome in both worlds.
  Future<WorldDifferentialResult<T>> compare({
    required ZfaWorld<T> reference,
    required ZfaWorld<T> target,
    required List<WorldCommand<T>> commands,
  }) async {
    final rows = <WorldDiffRow<T>>[];
    for (var index = 0; index < commands.length; index++) {
      final command = commands[index];
      final referenceOutcome = await reference.run(command, index);
      final targetOutcome = await target.run(command, index);
      rows.add(
        WorldDiffRow<T>(
          index: index,
          reference: referenceOutcome,
          target: targetOutcome,
          matched: _outcomesEqual(referenceOutcome, targetOutcome),
        ),
      );
    }
    final matched = rows.every((row) => row.matched);
    return WorldDifferentialResult<T>(matched: matched, rows: rows);
  }

  /// Structural outcome equality: same polarity, then equal success payloads
  /// or an equal failure signature (runtime type, code and message).
  static bool _outcomesEqual<T>(
    Result<T, AppFailure> a,
    Result<T, AppFailure> b,
  ) {
    if (a.isSuccess == b.isSuccess) return false;
    if (a.isSuccess) return a.getOrNull() == b.getOrNull();
    return _failureKey(a.getFailureOrNull()!) ==
        _failureKey(b.getFailureOrNull()!);
  }

  static String _failureKey(AppFailure failure) =>
      '${failure.runtimeType}|${failure.code}|${failure.message}';
}
