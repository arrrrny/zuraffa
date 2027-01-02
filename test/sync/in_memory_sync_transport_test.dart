import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/workout/workout.dart';

void main() {
  group('InMemorySyncTransport', () {
    test('answers the seeded remote state', () async {
      final remote = <String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('remote'),
      };
      final transport = InMemorySyncTransport<Workout, String>(remote: remote);

      final result = await transport.remotePatches();

      expect(result, isA<Ok<ZfaSyncPull<Workout, String>, AppFailure>>());
      final patches = (result as Ok<ZfaSyncPull<Workout, String>, AppFailure>)
          .value
          .patches;
      expect(patches.keys, <String>['w1']);
      expect(
        patches['w1']!.apply(const Workout.fromTrusted(id: 'x')).id,
        'remote',
      );
    });

    test(
      'the answered map is unmodifiable, so a caller cannot rewrite it',
      () async {
        final transport = InMemorySyncTransport<Workout, String>(
          remote: <String, ZorphyPatch<Workout>>{
            'w1': WorkoutPatch().withId('remote'),
          },
        );

        final patches =
            ((await transport.remotePatches())
                    as Ok<ZfaSyncPull<Workout, String>, AppFailure>)
                .value
                .patches;

        expect(
          () => patches['w2'] = WorkoutPatch().withId('x'),
          throwsUnsupportedError,
        );
      },
    );

    test('counts every pull', () async {
      final transport = InMemorySyncTransport<Workout, String>();

      await transport.remotePatches();
      await transport.remotePatches();

      expect(transport.pullCount, 2);
    });

    test('records every accepted push in order', () async {
      final transport = InMemorySyncTransport<Workout, String>();

      await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('a'),
      }, idempotencyKey: 'batch-1');
      await transport.push(<String, ZorphyPatch<Workout>>{
        'w2': WorkoutPatch().withId('b'),
      }, idempotencyKey: 'batch-2');

      expect(transport.pushed, hasLength(2));
      expect(transport.pushed[0].keys, <String>['w1']);
      expect(transport.pushed[1].keys, <String>['w2']);
    });

    test('a configured failure is answered by pull and push alike', () async {
      final failure = AppFailure.network(message: 'down', code: 'test.down');
      final transport = InMemorySyncTransport<Workout, String>(
        failWith: failure,
      );

      final pulled = await transport.remotePatches();
      final pushed = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('a'),
      }, idempotencyKey: 'batch-3');

      expect((pulled as Err).failure, same(failure));
      expect((pushed as Err).failure, same(failure));
      expect(transport.pushed, isEmpty);
      expect(transport.pullCount, 1);
    });

    test('seed replaces the remote state', () async {
      final transport = InMemorySyncTransport<Workout, String>(
        remote: <String, ZorphyPatch<Workout>>{
          'old': WorkoutPatch().withId('old'),
        },
      );

      transport.seed(<String, ZorphyPatch<Workout>>{
        'new': WorkoutPatch().withId('new'),
      });

      final patches =
          ((await transport.remotePatches())
                  as Ok<ZfaSyncPull<Workout, String>, AppFailure>)
              .value
              .patches;
      expect(patches.keys, <String>['new']);
    });
  });

  group('InMemorySyncTransport cursor validation and history', () {
    test('an out-of-range or malformed cursor is rejected with the documented message', () async {
      final transport = InMemorySyncTransport<Workout, String>();
      await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('a'),
      }, idempotencyKey: 'b1');

      for (final cursor in <String>['v999', 'v-1', 'vXX']) {
        final result = await transport.remotePatches(cursor: cursor);
        final failure =
            (result as Err<ZfaSyncPull<Workout, String>, AppFailure>).failure;
        expect(
          failure.message,
          'the in-memory remote no longer holds $cursor',
          reason: 'cursor $cursor',
        );
      }
    });

    test(
      'a valid cursor within history returns the delta and is accepted',
      () async {
        final transport = InMemorySyncTransport<Workout, String>();
        await transport.push(<String, ZorphyPatch<Workout>>{
          'w1': WorkoutPatch().withId('a'),
        }, idempotencyKey: 'b1');
        await transport.push(<String, ZorphyPatch<Workout>>{
          'w2': WorkoutPatch().withId('b'),
        }, idempotencyKey: 'b2');

        final ok = (await transport.remotePatches(
          cursor: 'v0',
        )) as Ok<ZfaSyncPull<Workout, String>, AppFailure>;
        expect(ok.value.patches.keys, <String>['w1', 'w2']);
      },
    );

    test('a push lands in the remote so a full pull sees it', () async {
      final transport = InMemorySyncTransport<Workout, String>();
      await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('a'),
      }, idempotencyKey: 'b1');

      final ok =
          (await transport.remotePatches())
              as Ok<ZfaSyncPull<Workout, String>, AppFailure>;
      expect(ok.value.patches.keys, <String>['w1']);
    });

    test('a seed is visible to a full pull and cursors older than the seed base are rejected', () async {
      final transport = InMemorySyncTransport<Workout, String>();
      transport.seed(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('s'),
      });

      // 5.0.0: seed replaces the remote and moves its base cursor, so a full
      // pull sees the seed while the pre-seed cursor 'v0' is correctly rejected.
      final full = await transport.remotePatches();
      expect(full, isA<Ok<ZfaSyncPull<Workout, String>, AppFailure>>());
      expect(
        (full as Ok<ZfaSyncPull<Workout, String>, AppFailure>)
            .value
            .patches
            .keys,
        <String>['w1'],
      );

      final old = await transport.remotePatches(cursor: 'v0');
      expect(old.isErr, isTrue);
    });
  });
}
