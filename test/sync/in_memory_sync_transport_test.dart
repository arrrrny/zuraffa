import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/runtime.dart';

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
}
