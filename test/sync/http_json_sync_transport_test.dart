import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/runtime.dart';

import '../repository/fixtures/domain/entities/workout/workout.dart';

final Uri _base = Uri.parse('https://api.example.com/');

HttpJsonSyncTransport<Workout, String> _transport(
  http.Client client, {
  ZorphyPatch<Workout> Function(Object? json)? decodePatch,
}) {
  return HttpJsonSyncTransport<Workout, String>(
    _base,
    'sync/workout',
    client: client,
    encodeKey: (key) => key,
    encodePatch: (patch) => patch.toWire(),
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

/// A client that records [close], so ownership is observable.
final class _RecordingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(const Stream<List<int>>.empty(), 200);
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  group('HttpJsonSyncTransport pull', () {
    test('GETs the resolved endpoint and decodes every entry', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response(
            jsonEncode(<String, Object?>{
              'cursor': 'v1',
              'entries': <Object?>[
                <String, Object?>{
                  'key': 'w1',
                  'patch': WorkoutPatch().withId('remote').toWire(),
                },
              ],
            }),
            200,
          );
        }),
      );

      final result = await transport.remotePatches();

      expect(seen.method, 'GET');
      expect(seen.url, Uri.parse('https://api.example.com/sync/workout'));
      final patches = (result as Ok<ZfaSyncPull<Workout, String>, AppFailure>)
          .value
          .patches;
      expect(
        patches['w1']!.apply(const Workout.fromTrusted(id: 'x')).id,
        'remote',
      );
    });

    test('a non-2xx status is a retryable network failure', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('nope', 503)),
      );

      final result = await transport.remotePatches();

      final failure =
          (result as Err<ZfaSyncPull<Workout, String>, AppFailure>).failure;
      expect(failure, isA<NetworkFailure>());
      expect((failure as NetworkFailure).statusCode, 503);
      expect(failure.isRetryable, isTrue);
    });

    test(
      'a 204 no-content status passes the status gate but has no body',
      () async {
        final transport = _transport(
          MockClient((request) async => http.Response('', 204)),
        );

        // A real 204 carries no content, so the status check accepts it and
        // the body decode is what fails; this pins the actual behavior.
        final failure =
            (await transport.remotePatches()
                    as Err<ZfaSyncPull<Workout, String>, AppFailure>)
                .failure;
        expect(failure.code, 'sync.pull.body');
      },
    );

    test('invalid JSON is a boundary failure, never a throw', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('{not json', 200)),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.pull.body');
    });

    test('a non-list body is a boundary failure', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('{"a": 1}', 200)),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.pull.body');
      expect(failure.message, 'sync pull answered a non-list entries');
    });

    test('a 1xx status is a failure, not a success', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('', 100)),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure, isA<NetworkFailure>());
      expect((failure as NetworkFailure).statusCode, 100);
      expect(failure.isRetryable, isTrue);
    });

    test('a 410 syncCursorRejected names the lost base', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('gone', 410)),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure, isA<SyncCursorRejectedFailure>());
    });

    test('a non-object entry is a boundary failure', () async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            jsonEncode(<String, Object?>{
              'cursor': 'v1',
              'entries': <Object?>[42],
            }),
            200,
          ),
        ),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.pull.entry');
    });

    test('a key that does not decode to K is a boundary failure', () async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            jsonEncode(<String, Object?>{
              'cursor': 'v1',
              'entries': <Object?>[
                <String, Object?>{'key': 42, 'patch': <String, Object?>{}},
              ],
            }),
            200,
          ),
        ),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.pull.key');
    });

    test('a client that throws is normalized into a failure', () async {
      final transport = _transport(
        MockClient((request) async => throw StateError('socket died')),
      );

      final result = await transport.remotePatches();

      expect(result, isA<Err>());
    });

    test('a throwing patch decoder answers a typed boundary Err', () async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            jsonEncode(<String, Object?>{
              'cursor': 'v1',
              'entries': <Object?>[
                <String, Object?>{'key': 'w1', 'patch': <String, Object?>{}},
              ],
            }),
            200,
          ),
        ),
        decodePatch: (_) => throw StateError('undecodable patch'),
      );

      // A decoder that throws on a corrupt patch is a boundary failure, not an
      // escape: the transport normalizes it so the caller always sees Result
      // (zuraffa_codegen#522).
      final result = await transport.remotePatches();
      expect(result.isErr, isTrue);
      expect(result.errorOrNull?.code, 'sync.pull.patch');
    });
  });

  group('HttpJsonSyncTransport push', () {
    test('POSTs the encoded batch as JSON', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response('', 200);
        }),
      );

      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-1');

      expect(result, isA<Ok<void, AppFailure>>());
      expect(seen.method, 'POST');
      expect(seen.headers['content-type'], startsWith('application/json'));
      final body = jsonDecode(seen.body) as List;
      expect(body, hasLength(1));
      final entry = Map<String, Object?>.from(body.single as Map);
      expect(entry['key'], 'w1');
      expect((entry['patch'] as Map)['id'], 'local');
    });

    test('a non-2xx status is a retryable network failure', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('', 500)),
      );

      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-2');

      final failure = (result as Err<void, AppFailure>).failure;
      expect(failure, isA<NetworkFailure>());
      expect((failure as NetworkFailure).statusCode, 500);
      expect(failure.isRetryable, isTrue);
    });

    test('a client that throws is normalized into a failure', () async {
      final transport = _transport(
        MockClient((request) async => throw StateError('socket died')),
      );

      expect(
        await transport.push(<String, ZorphyPatch<Workout>>{
          'w1': WorkoutPatch().withId('local'),
        }, idempotencyKey: 'batch-3'),
        isA<Err>(),
      );
    });
  });

  group('HttpJsonSyncTransport ownership', () {
    test('close leaves an injected client open', () async {
      final client = _RecordingClient();
      final transport = _transport(client);

      await transport.close();

      expect(client.closed, isFalse);
    });
  });
}
