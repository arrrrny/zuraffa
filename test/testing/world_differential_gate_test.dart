// Coverage for the Layer 3 WorldDifferentialGate proof harness
// (lib/src/testing/world_differential_gate.dart), the next-tranche testing
// artifact named by issue #2701. These tests drive the real public API; the
// gate itself is generated facade surface and is not edited here — this
// hand-written suite is adapted to the generated gate's current signature,
// which carries each world's outcome as a `ZfaDiffOutcome` (passed flag plus
// payload) rather than a bare payload.
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

/// The canonical worlds a parity verdict is judged over — `isParity` requires
/// exactly this key set, no more and no fewer. Mirrors the generated gate's
/// `WorldDifferentialGate.worlds` (zuraffa_core 8.0.0-dev.77): three worlds,
/// `Hive` no longer part of the canonical set.
const List<String> kWorlds = <String>['InMemory', 'SQLite', 'FileWal'];

/// The same worlds as gate outcomes: each payload wrapped by the gate's own
/// `ZfaDiffOutcome.of`, so the suite feeds `isParity` the shape it now takes.
Map<String, ZfaDiffOutcome> _parity(Object? Function(String world) perWorld) =>
    <String, ZfaDiffOutcome>{
      for (final w in kWorlds) w: ZfaDiffOutcome.of(() => perWorld(w)),
    };

/// Comparable view of an outcomes map: `ZfaDiffOutcome` has no value `==`, so
/// parity comparisons normalize to (world, passed, payload), sorted by world so
/// the comparison itself is order-independent.
List<Object?> _signatures(Map<String, ZfaDiffOutcome> outcomes) =>
    outcomes.entries
        .map((e) => [e.key, e.value.passed, e.value.payload])
        .toList()
      ..sort((a, b) => (a[0] as String).compareTo(b[0] as String));

void main() {
  final gate = WorldDifferentialGate();

  group('WorldDifferentialGate.run', () {
    test(
      'runs every binding and answers each world payload keyed by world',
      () {
        final outcomes = gate.run({'InMemory': () => 1, 'SQLite': () => 2});
        expect(outcomes['InMemory']!.passed, isTrue);
        expect(outcomes['InMemory']!.payload, 1);
        expect(outcomes['SQLite']!.passed, isTrue);
        expect(outcomes['SQLite']!.payload, 2);
      },
    );

    test(
      'a world that throws is contained as its error payload, not rethrown',
      () {
        final outcomes = gate.run({
          'InMemory': () => 1,
          'SQLite': () => throw StateError('boom'),
        });
        // The broken world never crashes the gate; it is contained as its error
        // payload and is distinguishable from the healthy world.
        expect(outcomes['InMemory']!.passed, isTrue);
        expect(outcomes['InMemory']!.payload, 1);
        expect(outcomes.containsKey('SQLite'), isTrue);
        expect(outcomes['SQLite']!.passed, isFalse);
        expect(outcomes['SQLite']!.payload, isA<StateError>());
      },
    );

    test('is order-independent over the bindings map', () {
      final a = gate.run({
        'InMemory': () => 'a',
        'Hive': () => 'b',
        'SQLite': () => 'c',
        'FileWal': () => 'd',
      });
      final b = gate.run({
        'FileWal': () => 'd',
        'SQLite': () => 'c',
        'Hive': () => 'b',
        'InMemory': () => 'a',
      });
      expect(_signatures(a), _signatures(b));
    });
  });

  group('WorldDifferentialGate.isParity', () {
    test('true when every canonical world payload is deep-equal', () {
      expect(
        gate.isParity(
          _parity(
            (w) => <String, Object?>{
              'v': [1, 2, 3],
            },
          ),
        ),
        isTrue,
      );
    });

    test('false when any two canonical payloads differ', () {
      expect(gate.isParity(_parity((w) => w == 'SQLite' ? 2 : 1)), isFalse);
    });

    test('false when a canonical world is missing', () {
      final two = <String, ZfaDiffOutcome>{
        'InMemory': ZfaDiffOutcome.of(() => 1),
        'SQLite': ZfaDiffOutcome.of(() => 1),
      }; // no FileWal
      expect(gate.isParity(two), isFalse);
    });

    test(
      'false when the key set has an extra world beyond the canonical four',
      () {
        expect(
          gate.isParity({
            'InMemory': ZfaDiffOutcome.of(() => 1),
            'SQLite': ZfaDiffOutcome.of(() => 1),
            'FileWal': ZfaDiffOutcome.of(() => 1),
            'Hive2': ZfaDiffOutcome.of(() => 1), // extra world beyond canonical
          }),
          isFalse,
        );
        expect(gate.isParity(<String, ZfaDiffOutcome>{}), isFalse);
      },
    );

    test('compares nested collections structurally, not by identity', () {
      // Two distinct but structurally-equal nested collections must read as
      // parity; `==` on a List/Map is identity, so this exercises the recursive
      // deep-equality across all four canonical worlds.
      expect(
        gate.isParity(
          _parity(
            (w) => <String, Object?>{
              'tags': [1, 2, 3],
              'nested': {
                'a': [1, 2],
              },
            },
          ),
        ),
        isTrue,
      );
      expect(
        gate.isParity(
          _parity(
            (w) => w == 'SQLite'
                ? <String, Object?>{
                    'tags': [1, 2, 3],
                    'nested': {
                      'a': [1, 2, 3],
                    },
                  }
                : <String, Object?>{
                    'tags': [1, 2, 3],
                    'nested': {
                      'a': [1, 2],
                    },
                  },
          ),
        ),
        isFalse,
      );
    });

    test('treats identical primitive payloads as parity across all worlds', () {
      expect(gate.isParity(_parity((w) => 'same')), isTrue);
    });
  });

  group('WorldDifferentialGate.runDurable', () {
    test('true with no task worlds (nothing to compare)', () async {
      expect(
        await gate.runDurable(
          tasks: <String, ZfaTaskStorage>{},
          outboxes: <String, ZfaOutboxStorage>{},
          program: (world, tasks, outboxes) async {},
        ),
        isTrue,
      );
    });

    test('false when a world has no outbox binding (not comparable)', () async {
      final tasks = <String, ZfaTaskStorage>{'InMemory': InMemoryTaskStorage()};
      expect(
        await gate.runDurable(
          tasks: tasks,
          outboxes: <String, ZfaOutboxStorage>{},
          program: (world, tasks, outboxes) async {},
        ),
        isFalse,
      );
    });

    test(
      'runs the program once per world with the matching storages',
      () async {
        final expectedTasks = <String, ZfaTaskStorage>{
          'InMemory': InMemoryTaskStorage(),
          'SQLite': InMemoryTaskStorage(),
        };
        final expectedOutboxes = <String, ZfaOutboxStorage>{
          'InMemory': InMemoryOutboxStorage(),
          'SQLite': InMemoryOutboxStorage(),
        };
        final calls = <String>[];
        final verdict = await gate.runDurable(
          tasks: expectedTasks,
          outboxes: expectedOutboxes,
          program: (world, tasks, outboxes) async {
            calls.add(world);
            expect(tasks, same(expectedTasks[world]));
            expect(outboxes, same(expectedOutboxes[world]));
          },
        );
        expect(calls, hasLength(2)); // exactly one invocation per world
        expect(calls, containsAll(<String>['InMemory', 'SQLite']));
        expect(verdict, isTrue); // equal, empty stores → parity
      },
    );
  });

  group('WorldDifferentialGate.snapshots', () {
    test('taskSnapshot of an empty store is an empty sorted list', () async {
      expect(await gate.taskSnapshot(InMemoryTaskStorage()), isEmpty);
    });

    test(
      'outboxSnapshot of an empty storage is an empty sorted list',
      () async {
        expect(await gate.outboxSnapshot(InMemoryOutboxStorage()), isEmpty);
      },
    );
  });
}
