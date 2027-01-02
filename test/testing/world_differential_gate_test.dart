// Coverage for the Layer 3 WorldDifferentialGate proof harness
// (lib/src/testing/world_differential_gate.dart), the next-tranche testing
// artifact named by issue #2701. These tests drive the real public API; the
// file is generated facade surface and is not edited here.
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

/// The canonical worlds a parity verdict is judged over — `isParity` requires
/// exactly this key set, no more and no fewer.
const List<String> kWorlds = <String>['InMemory', 'SQLite', 'FileWal'];

Map<String, ZfaDiffOutcome> _parity(Object? Function(String world) perWorld) =>
    <String, ZfaDiffOutcome>{
      for (final w in kWorlds) w: ZfaDiffOutcome.of(() => perWorld(w)),
    };

void main() {
  final gate = WorldDifferentialGate();

  group('WorldDifferentialGate.run', () {
    test(
      'runs every binding and answers each world payload keyed by world',
      () {
        final outcomes = gate.run({'InMemory': () => 1, 'SQLite': () => 2});
        expect(
          {
            for (final e in outcomes.entries)
              e.key: (e.value.passed, e.value.payload),
          },
          {'InMemory': (true, 1), 'SQLite': (true, 2)},
        );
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
        'SQLite': () => 'c',
        'FileWal': () => 'd',
      });
      final b = gate.run({
        'FileWal': () => 'd',
        'SQLite': () => 'c',
        'InMemory': () => 'a',
      });
      expect(
        {for (final e in a.entries) e.key: (e.value.passed, e.value.payload)},
        {for (final e in b.entries) e.key: (e.value.passed, e.value.payload)},
      );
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
      final missing = <String, ZfaDiffOutcome>{
        'InMemory': ZfaDiffOutcome.of(() => 1),
        'SQLite': ZfaDiffOutcome.of(() => 1),
      }; // no FileWal
      expect(gate.isParity(missing), isFalse);
    });

    test(
      'false when the key set has an extra world beyond the canonical three',
      () {
        expect(
          gate.isParity({
            'InMemory': ZfaDiffOutcome.of(() => 1),
            'SQLite': ZfaDiffOutcome.of(() => 1),
            'FileWal': ZfaDiffOutcome.of(() => 1),
            'Extra': ZfaDiffOutcome.of(() => 1), // extra key beyond canonical
          }),
          isFalse,
        );
        expect(gate.isParity(<String, ZfaDiffOutcome>{}), isFalse);
      },
    );

    test('compares nested collections structurally, not by identity', () {
      // Two distinct but structurally-equal nested collections must read as
      // parity; `==` on a List/Map is identity, so this exercises the recursive
      // deep-equality across all three canonical worlds.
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
