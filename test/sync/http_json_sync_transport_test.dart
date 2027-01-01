import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/workout/workout.dart';

final Uri _base = Uri.parse('https://api.example.com/');

HttpJsonSyncTransport<Workout, String> _transport(
  http.Client client, {
  Uri? base,
  String resource = 'sync/workout',
  Map<String, String> headers = const <String, String>{},
  Future<String?> Function()? authorize,
  ClockService? clock,
  Object? Function(String key)? encodeKey,
  Object? Function(ZorphyPatch<Workout> patch)? encodePatch,
  ZorphyPatch<Workout> Function(Object? json)? decodePatch,
}) {
  return HttpJsonSyncTransport<Workout, String>(
    base ?? _base,
    resource,
    client: client,
    headers: headers,
    authorize: authorize,
    clock: clock,
    encodeKey: encodeKey ?? (key) => key,
    encodePatch: encodePatch ?? (patch) => patch.toWire(),
    decodePatch:
        decodePatch ??
        (json) => _decodePatch(Map<String, Object?>.from(json as Map)),
  );
}

/// A clock frozen at [instant], so an HTTP-date `Retry-After` is exact.
final class _FixedClock implements ClockService {
  _FixedClock(this.instant);

  final DateTime instant;

  @override
  DateTime now() => instant;

  @override
  Future<void> sleep(Duration duration) async {}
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

      expect(result, isA<Err<Object?, AppFailure>>());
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
        isA<Err<Object?, AppFailure>>(),
      );
    });
  });

  group('HttpJsonSyncTransport cleartext policy', () {
    test('benign headers are allowed over cleartext http', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response('{"cursor":null,"entries":[]}', 200);
        }),
        base: Uri.parse('http://127.0.0.1:8080/'),
        headers: const <String, String>{'accept': 'application/json'},
      );

      final result = await transport.remotePatches();

      expect(result, isA<Ok<ZfaSyncPull<Workout, String>, AppFailure>>());
      expect(seen.headers['accept'], 'application/json');
    });

    test('a credential header is refused over cleartext http', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('', 200)),
        base: Uri.parse('http://127.0.0.1:8080/'),
        headers: const <String, String>{'authorization': 'Bearer token'},
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.transport.cleartext');
    });

    test(
      'an authorize-resolved bearer is refused over cleartext http',
      () async {
        final transport = _transport(
          MockClient((request) async => http.Response('', 200)),
          base: Uri.parse('http://127.0.0.1:8080/'),
          authorize: () async => 'token',
        );

        final failure =
            (await transport.remotePatches()
                    as Err<ZfaSyncPull<Workout, String>, AppFailure>)
                .failure;
        expect(failure.code, 'sync.transport.cleartext');
      },
    );

    test('an unlisted header name is treated as a credential', () async {
      // `x-api-token` is a real auth scheme a denylist would miss; the
      // allowlist policy refuses it over cleartext like `authorization`.
      final transport = _transport(
        MockClient((request) async => http.Response('', 200)),
        base: Uri.parse('http://127.0.0.1:8080/'),
        headers: const <String, String>{'x-api-token': 'secret'},
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.transport.cleartext');
    });

    test('cleartext userInfo is refused with no headers at all', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('', 200)),
        base: Uri.parse('http://user:pass@127.0.0.1:8080/'),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.transport.cleartext');
    });

    test('a benign header keeps redirects on over https', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response('{"cursor":null,"entries":[]}', 200);
        }),
        headers: const <String, String>{'accept': 'application/json'},
      );

      await transport.remotePatches();

      expect(seen.followRedirects, isTrue);
    });

    test(
      'an authorize-resolved bearer disables redirects over https',
      () async {
        late http.Request seen;
        final transport = _transport(
          MockClient((request) async {
            seen = request;
            return http.Response('{"cursor":null,"entries":[]}', 200);
          }),
          authorize: () async => 'token',
        );

        await transport.remotePatches();

        expect(seen.headers['authorization'], 'Bearer token');
        expect(seen.followRedirects, isFalse);
      },
    );

    test('a credential header disables redirects over https', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response('{"cursor":null,"entries":[]}', 200);
        }),
        headers: const <String, String>{'authorization': 'Bearer token'},
      );

      await transport.remotePatches();

      expect(seen.followRedirects, isFalse);
    });

    test('userInfo disables redirects over https', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response('{"cursor":null,"entries":[]}', 200);
        }),
        base: Uri.parse('https://user:pass@api.example.com/'),
      );

      await transport.remotePatches();

      expect(seen.followRedirects, isFalse);
    });
  });

  group('HttpJsonSyncTransport push encoders', () {
    test('a throwing key encoder answers a typed boundary Err', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('', 200)),
        encodeKey: (_) => throw StateError('bad key'),
      );

      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-4');

      expect(result, isA<Err<void, AppFailure>>());
      expect(result.errorOrNull, isA<BoundaryViolationFailure>());
      expect(result.errorOrNull?.code, 'sync.push.key');
    });

    test('a throwing patch encoder answers a typed boundary Err', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('', 200)),
        encodePatch: (_) => throw StateError('bad patch'),
      );

      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-5');

      expect(result, isA<Err<void, AppFailure>>());
      expect(result.errorOrNull, isA<BoundaryViolationFailure>());
      expect(result.errorOrNull?.code, 'sync.push.patch');
    });
  });

  group('HttpJsonSyncTransport duplicate pull keys', () {
    test('a repeated key in one batch is a boundary failure', () async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            jsonEncode(<String, Object?>{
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
            }),
            200,
          ),
        ),
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure, isA<BoundaryViolationFailure>());
      expect(failure.code, 'sync.pull.duplicate');
    });
  });

  group('HttpJsonSyncTransport retry-after', () {
    Future<RateLimitFailure> rateLimited(
      String retryAfter, {
      ClockService? clock,
    }) async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            '',
            429,
            headers: <String, String>{'retry-after': retryAfter},
          ),
        ),
        clock: clock,
      );

      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      return failure as RateLimitFailure;
    }

    test('an impossible calendar date is ignored', () async {
      final failure = await rateLimited('Wed, 31 Feb 2026 07:28:00 GMT');

      expect(failure.retryAfter, isNull);
    });

    test('an out-of-range time is ignored', () async {
      final failure = await rateLimited('Wed, 21 Oct 2015 25:28:00 GMT');

      expect(failure.retryAfter, isNull);
    });

    test('a leap second is accepted at 23:59:60', () async {
      final failure = await rateLimited(
        'Sat, 31 Dec 2016 23:59:60 GMT',
        clock: _FixedClock(DateTime.utc(2016, 12, 31, 23, 59, 59)),
      );

      expect(failure.retryAfter, const Duration(seconds: 1));
    });

    test('a leap second outside 23:59 is ignored', () async {
      final failure = await rateLimited('Wed, 21 Oct 2015 12:30:60 GMT');

      expect(failure.retryAfter, isNull);
    });

    test('a valid HTTP-date is measured from the clock', () async {
      final failure = await rateLimited(
        'Wed, 21 Oct 2015 07:28:00 GMT',
        clock: _FixedClock(DateTime.utc(2015, 10, 21, 7)),
      );

      expect(failure.retryAfter, const Duration(minutes: 28));
    });
  });

  group('HttpJsonSyncTransport query parameters', () {
    test('adding the cursor preserves repeated parameters', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response('{"cursor":null,"entries":[]}', 200);
        }),
        resource: 'sync/workout?tag=a&tag=b',
      );

      await transport.remotePatches(cursor: 'v1');

      expect(seen.url.queryParametersAll['tag'], <String>['a', 'b']);
      expect(seen.url.queryParameters['cursor'], 'v1');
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

  group('HttpJsonSyncTransport mutation-kill coverage', () {
    test('every benign header name is allowed over cleartext http', () async {
      const benign = <String>[
        'accept',
        'accept-encoding',
        'accept-language',
        'cache-control',
        'content-language',
        'content-type',
        'idempotency-key',
        'if-match',
        'if-modified-since',
        'if-none-match',
        'pragma',
        'traceparent',
        'tracestate',
        'user-agent',
        'x-correlation-id',
        'x-request-id',
      ];
      for (final name in benign) {
        final transport = _transport(
          MockClient(
            (request) async =>
                http.Response('{"cursor":null,"entries":[]}', 200),
          ),
          base: Uri.parse('http://127.0.0.1:8080/'),
          headers: <String, String>{name: 'v'},
        );
        final result = await transport.remotePatches();
        expect(
          result,
          isA<Ok<ZfaSyncPull<Workout, String>, AppFailure>>(),
          reason: 'benign header $name should be allowed over cleartext',
        );
      }
    });

    test('a non-object JSON body names the non-object body', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('"just a string"', 200)),
      );
      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.pull.body');
      expect(failure.message, 'sync pull answered a non-object body');
    });

    test('sends the idempotency key header on push', () async {
      late http.Request seen;
      final transport = _transport(
        MockClient((request) async {
          seen = request;
          return http.Response('', 200);
        }),
      );
      final result = await transport.push(<String, ZorphyPatch<Workout>>{
        'w1': WorkoutPatch().withId('local'),
      }, idempotencyKey: 'batch-k');
      expect(result, isA<Ok<void, AppFailure>>());
      expect(seen.headers['idempotency-key'], 'batch-k');
    });

    test('retries once on 401 when an authorize callback is present', () async {
      var calls = 0;
      final transport = _transport(
        MockClient((request) async {
          calls++;
          return calls == 1
              ? http.Response('unauthorized', 401)
              : http.Response('{"cursor":null,"entries":[]}', 200);
        }),
        authorize: () async => 'token',
      );
      final result = await transport.remotePatches();
      expect(result, isA<Ok<ZfaSyncPull<Workout, String>, AppFailure>>());
      expect(calls, 2);
    });

    test('does not retry a 401 without an authorize callback and maps it to unauthenticated', () async {
      var calls = 0;
      final transport = _transport(
        MockClient((request) async {
          calls++;
          return http.Response('unauthorized', 401);
        }),
      );
      final result = await transport.remotePatches();
      expect(result, isA<Err<ZfaSyncPull<Workout, String>, AppFailure>>());
      expect(calls, 1);
      final failure =
          (result as Err<ZfaSyncPull<Workout, String>, AppFailure>).failure;
      expect(failure.message, 'sync endpoint rejected the credentials');
    });

    test(
      'does not retry a non-401 when an authorize callback is present',
      () async {
        var calls = 0;
        final transport = _transport(
          MockClient((request) async {
            calls++;
            return http.Response('{"cursor":null,"entries":[]}', 200);
          }),
          authorize: () async => 'token',
        );
        final result = await transport.remotePatches();
        expect(result, isA<Ok<ZfaSyncPull<Workout, String>, AppFailure>>());
        expect(calls, 1);
      },
    );

    test('403 is a policy denial', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('denied', 403)),
      );
      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.code, 'sync.transport.forbidden');
    });

    test('408 is a timeout', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('slow', 408)),
      );
      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.message, 'sync endpoint timed out the request');
    });

    test('400 and 404 are client failures', () async {
      for (final status in <int>[400, 404]) {
        final transport = _transport(
          MockClient((request) async => http.Response('nope', status)),
        );
        final failure =
            (await transport.remotePatches()
                    as Err<ZfaSyncPull<Workout, String>, AppFailure>)
                .failure;
        expect(failure.code, 'sync.transport.client', reason: 'status $status');
      }
    });

    test('a 429 rate-limit names the rate-limited message', () async {
      final transport = _transport(
        MockClient((request) async => http.Response('', 429)),
      );
      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(failure.message, 'sync endpoint rate-limited the request');
    });

    test('a capitalized Retry-After header is honored', () async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            '',
            429,
            headers: <String, String>{'Retry-After': '60'},
          ),
        ),
      );
      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(
        (failure as RateLimitFailure).retryAfter,
        const Duration(seconds: 60),
      );
    });

    test('a November HTTP-date is measured from the clock', () async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            '',
            429,
            headers: <String, String>{
              'retry-after': 'Wed, 21 Nov 2018 07:28:00 GMT',
            },
          ),
        ),
        clock: _FixedClock(DateTime.utc(2018, 11, 21, 7, 0)),
      );
      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      expect(
        (failure as RateLimitFailure).retryAfter,
        const Duration(minutes: 28),
      );
    });

    test('a 12:59:00 timestamp is a valid time, not a leap second', () async {
      final transport = _transport(
        MockClient(
          (request) async => http.Response(
            '',
            429,
            headers: <String, String>{
              'retry-after': 'Wed, 21 Oct 2015 12:59:00 GMT',
            },
          ),
        ),
        clock: _FixedClock(DateTime.utc(2015, 10, 21, 12, 58, 0)),
      );
      final failure =
          (await transport.remotePatches()
                  as Err<ZfaSyncPull<Workout, String>, AppFailure>)
              .failure;
      // Exact 60s (not just non-null): the leap-second `||` mutant would read
      // minute==59 as a leap second and shift the date to 12:59:59 (119s).
      expect(
        (failure as RateLimitFailure).retryAfter,
        const Duration(seconds: 60),
      );
    });

    test('a single-component invalid calendar date is ignored', () async {
      for (final date in <String>[
        'Wed, 31 Apr 2026 07:28:00 GMT',
        'Wed, 21 Oct 2015 25:00:00 GMT',
      ]) {
        final transport = _transport(
          MockClient(
            (request) async => http.Response(
              '',
              429,
              headers: <String, String>{'retry-after': date},
            ),
          ),
        );
        final failure =
            (await transport.remotePatches()
                    as Err<ZfaSyncPull<Workout, String>, AppFailure>)
                .failure;
        expect(
          (failure as RateLimitFailure).retryAfter,
          isNull,
          reason: 'date $date should be ignored',
        );
      }
    });

    test(
      'the default timeout permits a slow-but-under-timeout response',
      () async {
        final transport = _transport(
          MockClient((request) async {
            await Future<void>.delayed(const Duration(milliseconds: 300));
            return http.Response('{"cursor":null,"entries":[]}', 200);
          }),
        );
        final result = await transport.remotePatches();
        expect(result, isA<Ok<ZfaSyncPull<Workout, String>, AppFailure>>());
      },
    );
  });
}
