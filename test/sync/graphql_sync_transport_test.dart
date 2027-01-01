import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/workout/workout.dart';

GraphQLSyncTransport<Workout, String> _transport(
  Future<Map<String, Object?>> Function(
    String document,
    Map<String, Object?> variables,
  )
  execute, {
  String fetchDocument = 'query SyncPull { syncPull }',
  String pushDocument =
      r'mutation SyncPush($batch: JSON) { syncPush(batch: $batch) }',
  Object? Function(String key)? encodeKey,
  Object? Function(ZorphyPatch<Workout> patch)? encodePatch,
  ZorphyPatch<Workout> Function(Object? json)? decodePatch,
}) {
  return GraphQLSyncTransport<Workout, String>(
    execute,
    fetchDocument: fetchDocument,
    pushDocument: pushDocument,
    encodeKey: encodeKey,
    encodePatch: encodePatch ?? (patch) => patch.toWire(),
    decodePatch:
        decodePatch ??
        (json) => _decodePatch(Map<String, Object?>.from(json as Map)),
  );
}

/// The generated patch decoder answers a boundary result; a transport carries
/// the decoded patch, so a test unwraps it (and fails loudly on a bad wire).
ZorphyPatch<Workout> _decodePatch(Map<String, Object?> wire) {
  final decoded = WorkoutPatch.fromWire(wire);
  if (decoded is BoundaryOk<WorkoutPatch>) return decoded.value;
  throw StateError('undecodable WorkoutPatch: $wire');
}

void main() {
  group('GraphQLSyncTransport pull', () {
    test('runs the fetch document and decodes syncPull', () async {
      String? seenDocument;
      Map<String, Object?>? seenVariables;
      final transport = _transport((document, variables) async {
        seenDocument = document;
        seenVariables = variables;
        return <String, Object?>{
          'syncPull': <String, Object?>{
            'cursor': 'v1',
            'entries': <Object?>[
              <String, Object?>{
                'key': 'w1',
                'patch': WorkoutPatch().withId('remote').toWire(),
              },
            ],
          },
        };
      });

      final result = await transport.remotePatches();

      expect(seenDocument, 'query SyncPull { syncPull }');
      expect(seenVariables, <String, Object?>{'cursor': null});
      final patches = (result as Ok<ZfaSyncPull<Workout, String>, AppFailure>)
          .value
          .patches;
      expect(
        patches['w1']!.apply(const Workout.fromTrusted(id: 'x')).id,
        'remote',
      );
    });

    test('honours a caller-supplied fetch document', () async {
      String? seenDocument;
      final transport = _transport((document, variables) async {
        seenDocument = document;
        return <String, Object?>{
          'syncPull': <String, Object?>{'entries': <Object?>[]},
        };
      }, fetchDocument: 'query Mine { mine }');

      await transport.remotePatches();

      expect(seenDocument, 'query Mine { mine }');
    });

    test('an executor that throws is normalized into a failure', () async {
      final transport = _transport(
        (document, variables) async => throw StateError('socket died'),
      );

      expect(await transport.remotePatches(), isA<Err<Object?, AppFailure>>());
    });

    test('a non-list syncPull is a boundary failure', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{'syncPull': 42},
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.graphql.pull');
      expect(failure.message, 'syncPull answered a non-object payload');
    });

    test('a non-object entry is a boundary failure', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{
          'syncPull': <String, Object?>{
            'entries': <Object?>[42],
          },
        },
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.graphql.entry');
    });

    test('a key that does not decode to K is a boundary failure', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{
          'syncPull': <String, Object?>{
            'entries': <Object?>[
              <String, Object?>{'key': 42, 'patch': <String, Object?>{}},
            ],
          },
        },
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.graphql.key');
    });

    test('a throwing patch decoder answers a typed boundary Err', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{
          'syncPull': <String, Object?>{
            'entries': <Object?>[
              <String, Object?>{'key': 'w1', 'patch': <String, Object?>{}},
            ],
          },
        },
        decodePatch: (_) => throw StateError('undecodable patch'),
      );

      // A decoder that throws on a corrupt patch is a boundary failure, not an
      // escape: the transport normalizes it so the caller always sees Result
      // (zuraffa_codegen#522).
      final result = await transport.remotePatches();
      expect(result.isErr, isTrue);
      expect(result.errorOrNull?.code, 'sync.graphql.patch');
    });
  });

  group('GraphQLSyncTransport push', () {
    test('runs the push document with the encoded batch', () async {
      String? seenDocument;
      Map<String, Object?>? seenVariables;
      final transport = _transport((document, variables) async {
        seenDocument = document;
        seenVariables = variables;
        return <String, Object?>{'syncPush': true};
      });

      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-1');

      expect(result, isA<Ok<void, AppFailure>>());
      expect(seenDocument, contains('syncPush'));
      expect(seenVariables!['idempotencyKey'], 'batch-1');
      final batch = seenVariables!['batch']! as List;
      final entry = Map<String, Object?>.from(batch.single as Map);
      expect(entry['key'], 'w1');
      expect((entry['patch'] as Map)['id'], 'local');
    });

    test('honours a caller-supplied push document', () async {
      String? seenDocument;
      final transport = _transport((document, variables) async {
        seenDocument = document;
        return <String, Object?>{'syncPush': true};
      }, pushDocument: 'mutation Mine { mine }');

      await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-2');

      expect(seenDocument, 'mutation Mine { mine }');
    });

    test('an executor that throws is normalized into a failure', () async {
      final transport = _transport(
        (document, variables) async => throw StateError('socket died'),
      );

      expect(
        await transport.push(<String, ZorphyPatch<Workout>>{
          'w1': WorkoutPatch().withId('local'),
        }, idempotencyKey: 'batch-3'),
        isA<Err<Object?, AppFailure>>(),
      );
    });
  });

  group('GraphQLSyncTransport push encoders', () {
    test('a throwing key encoder answers a typed boundary Err', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{'syncPush': true},
        encodeKey: (_) => throw StateError('bad key'),
      );

      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-4');

      expect(result, isA<Err<void, AppFailure>>());
      expect(result.errorOrNull, isA<BoundaryViolationFailure>());
      expect(result.errorOrNull?.code, 'sync.graphql.key');
    });

    test('a throwing patch encoder answers a typed boundary Err', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{'syncPush': true},
        encodePatch: (_) => throw StateError('bad patch'),
      );

      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-5');

      expect(result, isA<Err<void, AppFailure>>());
      expect(result.errorOrNull, isA<BoundaryViolationFailure>());
      expect(result.errorOrNull?.code, 'sync.graphql.patch');
    });
  });

  group('GraphQLSyncTransport duplicate pull keys', () {
    test('a repeated key in one batch is a boundary failure', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{
          'syncPull': <String, Object?>{
            'cursor': 'v1',
            'entries': <Object?>[
              <String, Object?>{
                'key': 'w1',
                'patch': WorkoutPatch().withId('a').toWire(),
              },
              <String, Object?>{
                'key': 'w1',
                'patch': WorkoutPatch().withId('b').toWire(),
              },
            ],
          },
        },
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure, isA<BoundaryViolationFailure>());
      expect(failure.code, 'sync.graphql.duplicate');
    });
  });

  group('GraphQLSyncTransport ownership', () {
    test('close completes: the injected executor owns its transport', () async {
      final transport = _transport(
        (document, variables) async => <String, Object?>{},
      );

      await expectLater(transport.close(), completes);
    });
  });

  group('GraphQLSyncTransport non-list entries', () {
    test(
      'a non-list entries value is a boundary failure naming non-list entries',
      () async {
        final transport = _transport(
          (document, variables) async => <String, Object?>{
            'syncPull': <String, Object?>{'entries': 42},
          },
        );

        final failure =
            (await transport.remotePatches()
                    as Err<ZfaSyncPull<Workout, String>, AppFailure>)
                .failure;
        expect(failure.code, 'sync.graphql.pull');
        expect(failure.message, 'syncPull answered a non-list entries');
      },
    );
  });
}
