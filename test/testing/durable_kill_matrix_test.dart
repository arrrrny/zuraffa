import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

import 'support/durable_worlds.dart';

/// The kill-before-a-phase matrix (arrrrny/zuraffa#2373): for each durable
/// world, a process that dies before a phase commits must resume to the same
/// final world as a clean run, without re-running an already committed phase.
void main() {
  for (final world in DurableWorld.values) {
    for (final killAt in <String>['reserve', 'commit']) {
      test(
        '${world.name}: kill before $killAt resumes to the clean world',
        () async {
          final temp = await Directory.systemTemp.createTemp('kill_matrix_');
          addTearDown(() {
            if (temp.existsSync()) temp.deleteSync(recursive: true);
          });

          final clean = await _runWorld(
            world: world,
            file: File('${temp.path}/clean.db'),
            killAt: null,
          );
          final faulted = await _runWorld(
            world: world,
            file: File('${temp.path}/faulted.db'),
            killAt: killAt,
          );

          expect(faulted.executed, <String>[
            'reserve',
            'commit',
          ], reason: 'each phase runs exactly once across the kill');
          expect(
            faulted.compensated,
            isEmpty,
            reason: 'a killed phase is resumed, never compensated',
          );
          expect(
            faulted.snapshot,
            clean.snapshot,
            reason: 'the resumed world must converge on the clean one',
          );
          expect(
            (faulted.snapshot['outbox']! as List<String>),
            hasLength(2),
            reason: 'both phases enqueued their outbox entry',
          );
        },
      );
    }
  }
}

Future<_WorldResult> _runWorld({
  required DurableWorld world,
  required File file,
  required String? killAt,
}) async {
  final clock = ZfaVirtualClock(0);
  final executed = <String>[];
  final compensated = <String>[];

  // Process one: runs until a phase commits (or dies before [killAt]).
  final first = await openDurableWorld(world, file);
  final firstOutbox = first as ZfaOutboxStorage;
  final firstStorage = killAt == null
      ? first
      : KillBeforeStorage(first, phase: killAt);
  try {
    final runner = ZfaTaskRunner(
      storage: firstStorage,
      registry: _registry(firstOutbox, executed, compensated),
      ownerId: 'owner-a',
    );
    final task = _task(firstOutbox, executed, compensated);
    final context = ZfaContext.root(clock: clock);
    if (killAt == null) {
      final result = await runner.runOrResume(task, context);
      expect(result.isOk, isTrue, reason: 'the clean run completes');
    } else {
      await expectLater(
        runner.runOrResume(task, context),
        throwsA(
          isA<StateError>().having(
            (error) => '$error',
            'message',
            contains('simulated process kill'),
          ),
        ),
      );
    }
  } finally {
    await closeDurableWorld(world, first);
  }

  // Process two: waits out the dead owner's lease and recovers the record.
  clock.advance(const Duration(minutes: 1));
  final second = await openDurableWorld(world, file);
  final secondOutbox = second as ZfaOutboxStorage;
  final outcomes = await ZfaTaskRunner(
    storage: second,
    registry: _registry(secondOutbox, executed, compensated),
    ownerId: 'owner-b',
  ).resumeAll(ZfaContext.root(clock: clock));
  if (killAt == null) {
    expect(outcomes, isEmpty, reason: 'the clean run leaves nothing to resume');
  } else {
    expect(outcomes, hasLength(1), reason: 'one dead task is recovered');
    expect(outcomes.single.status, ZfaTaskStatus.completed);
    expect(
      outcomes.single.result.isOk,
      isTrue,
      reason: 'the recovery sweep completes the task',
    );
  }

  final gate = WorldDifferentialGate();
  final snapshot = <String, Object?>{
    'tasks': await gate.taskSnapshot(second),
    'outbox': await gate.outboxSnapshot(secondOutbox),
  };
  await closeDurableWorld(world, second);
  return _WorldResult(
    snapshot: snapshot,
    executed: executed,
    compensated: compensated,
  );
}

ZfaTaskRegistry _registry(
  ZfaOutboxStorage outbox,
  List<String> executed,
  List<String> compensated,
) => ZfaTaskRegistry()
  ..register<Object?, Object?>(
    taskName: 'matrix_task',
    decodeInitialInput: (wire) => wire['n'],
    buildTask: (input) => _task(outbox, executed, compensated),
  );

ZfaOutboxEntry _entry(String phase, int id) => ZfaOutboxEntry(
  entryId: 'entry-$phase',
  entityType: 'Listing',
  entityKeyWire: <String, Object?>{'id': id},
  requestId: 'request-$phase',
  patchWire: const <String, Object?>{},
  createdAtMillis: 0,
);

ZfaTask<Object?, Object?> _task(
  ZfaOutboxStorage outbox,
  List<String> executed,
  List<String> compensated,
) {
  ZfaTaskPhase<Object?, Object?> phase(
    String name, {
    required int id,
    required int Function(int input) body,
    bool compensates = false,
  }) => ZfaTaskPhase<Object?, Object?>(
    name: name,
    decodeInput: (wire) => wire['n'],
    encodeInput: (value) => <String, Object?>{'n': value},
    decodeOutput: (wire) => wire['n'],
    encodeOutput: (value) => <String, Object?>{'n': value},
    execute: (value, runtime) async {
      executed.add(name);
      await outbox.enqueue(_entry(name, id));
      return Result<Object?, AppFailure>.ok(body(value! as int));
    },
    compensate: compensates
        ? (value, runtime) async {
            compensated.add(name);
            return const Result<void, AppFailure>.ok(null);
          }
        : null,
  );

  return ZfaTask<Object?, Object?>(
    name: 'matrix_task',
    version: 1,
    input: 3,
    extractIdentity: (value) => <String, Object?>{'n': value},
    encodeInitialInput: (value) => <String, Object?>{'n': value},
    decodeFinalOutput: (wire) => wire['n'],
    phases: <ZfaTaskPhase<Object?, Object?>>[
      phase('reserve', id: 1, body: (input) => input + 1, compensates: true),
      phase('commit', id: 2, body: (input) => input * 2),
    ],
  );
}

final class _WorldResult {
  _WorldResult({
    required this.snapshot,
    required this.executed,
    required this.compensated,
  });

  final Map<String, Object?> snapshot;
  final List<String> executed;
  final List<String> compensated;
}
