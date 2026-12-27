import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:zuraffa/zuraffa.dart';

import 'example_harness.dart';
import 'task_item/task_item.dart';

TaskItemPatch _decodeTaskPatch(Object? json) {
  if (json is! Map) {
    throw const FormatException('Expected patch object');
  }
  final result = TaskItemPatch.fromWire(Map<String, Object?>.from(json));
  if (result is BoundaryOk<TaskItemPatch>) {
    return result.value;
  }
  throw FormatException('Invalid TaskItemPatch: $json');
}

ZfaSyncOutbox<TaskItem, String> _newOutbox({
  ZfaOutboxStorage? storage,
  ZfaConflictStrategy conflictStrategy = ZfaConflictStrategy.remoteWins,
}) => ZfaSyncOutbox<TaskItem, String>(
  storage: storage ?? InMemoryOutboxStorage(),
  codec: zfaDescriptorOutboxCodec<TaskItem, String>(
    TaskItem.descriptor,
    patchFromWire: TaskItemPatch.fromWire,
  ),
  conflictStrategy: conflictStrategy,
  createdAtMillis: () => 1700000000000,
);

ZfaSyncRegistration<TaskItem, String> _newRegistration(
  ZfaSyncOutbox<TaskItem, String> outbox,
  ZfaSyncTransport<TaskItem, String> transport,
) => ZfaSyncRegistration<TaskItem, String>(
  outbox: outbox,
  worker: ZfaSyncWorker<TaskItem, String>(
    outbox: outbox,
    clock: const VirtualClockProvider(1700000000000),
    transport: transport,
    policy: const ZfaSyncDrainPolicy.manual(),
  ),
);

/// REQ-08: Sync transports & coordinator (`InMemorySyncTransport`,
/// `HttpJsonSyncTransport`, `GraphQLSyncTransport`, `ZfaSyncRegistration`,
/// `ZfaSyncCoordinator`, `ZfaSyncOutcome`, `ZfaSyncEntityReport`,
/// `ZfaSyncReport`).
Future<void> checkReq08SyncTransportsAndCoordinator() async {
  // 1. InMemorySyncTransport + ZfaSyncCoordinator.
  final memOutbox = _newOutbox();
  await memOutbox.enqueue(
    't1',
    TaskItemPatch().withTitle('Local Mem'),
    requestId: 'req-mem-1',
  );
  final memTransport = InMemorySyncTransport<TaskItem, String>(
    remote: <String, ZorphyPatch<TaskItem>>{
      't0': TaskItemPatch().withTitle('Seeded Remote'),
    },
  );
  final memCoord = ZfaSyncCoordinator(
    <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
      'TaskItem': _newRegistration(memOutbox, memTransport),
    },
  );
  final ZfaSyncReport memReport = await memCoord.tick();
  final ZfaSyncEntityReport memEntity = memReport.entries['TaskItem']!;
  check(memReport.ok, 'InMemorySyncTransport report.ok');
  checkEquals(memEntity.outcome, ZfaSyncOutcome.flushed, 'InMemory flushed');
  checkEquals(memEntity.delivered, 1, 'InMemory delivered count');
  checkEquals(
    (await memOutbox.pendingKeys).length,
    0,
    'InMemory outbox drained',
  );
  await memCoord.close();

  // 2. Loopback HTTP server driving HttpJsonSyncTransport & GraphQLSyncTransport.
  var restMode = 'ok';
  var gqlMode = 'ok';
  final restPushed = <Object?>[];
  final gqlPushed = <Object?>[];

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final serverSub = server.listen((request) async {
    final path = request.uri.path;
    final body = await utf8.decoder.bind(request).join();
    if (path == '/tasks') {
      if (restMode == '500') {
        request.response
          ..statusCode = 500
          ..write('internal error');
      } else if (restMode == 'bad-json') {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write('{not-json');
      } else if (request.method == 'GET') {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(<String, Object?>{
              'cursor': 'r1',
              'entries': <Map<String, Object?>>[
                <String, Object?>{
                  'key': 't-remote',
                  'patch': TaskItemPatch().withTitle('From REST').toWire(),
                },
              ],
            }),
          );
      } else {
        restPushed.addAll(jsonDecode(body) as List<Object?>);
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write('{}');
      }
      await request.response.close();
      return;
    }

    if (path == '/graphql') {
      if (gqlMode == '500') {
        request.response
          ..statusCode = 500
          ..write('graphql down');
      } else if (gqlMode == 'bad-json') {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write('{not-json');
      } else {
        final decoded = jsonDecode(body) as Map<String, Object?>;
        final query = decoded['query'] as String;
        final variables = decoded['variables'] as Map<String, Object?>;
        if (query.contains('syncPull')) {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'data': <String, Object?>{
                  'syncCursorRejected': false,
                  'syncPull': <String, Object?>{
                    'cursor': 'g1',
                    'entries': <Map<String, Object?>>[
                      <String, Object?>{
                        'key': 'g-remote',
                        'patch': TaskItemPatch().withTitle('From GQL').toWire(),
                      },
                    ],
                  },
                },
              }),
            );
        } else {
          gqlPushed.addAll(variables['batch'] as List<Object?>);
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'data': <String, Object?>{'syncPush': true},
              }),
            );
        }
      }
      await request.response.close();
      return;
    }

    request.response.statusCode = 404;
    await request.response.close();
  });

  final baseUri = Uri.http('127.0.0.1:${server.port}', '/');
  final httpClient = http.Client();
  final httpTransport = HttpJsonSyncTransport<TaskItem, String>(
    baseUri,
    'tasks',
    encodeKey: (key) => key,
    encodePatch: (patch) => patch.toWire(),
    decodePatch: _decodeTaskPatch,
  );
  final gqlTransport = GraphQLSyncTransport<TaskItem, String>(
    (document, variables) async {
      final response = await httpClient.post(
        baseUri.resolve('graphql'),
        headers: const <String, String>{'content-type': 'application/json'},
        body: jsonEncode(<String, Object?>{
          'query': document,
          'variables': variables,
        }),
      );
      if (response.statusCode != 200) {
        throw AppFailure.network(
          message: 'GraphQL HTTP ${response.statusCode}',
          statusCode: response.statusCode,
        );
      }
      final envelope = jsonDecode(response.body) as Map<String, Object?>;
      return envelope['data']! as Map<String, Object?>;
    },
    encodePatch: (patch) => patch.toWire(),
    decodePatch: _decodeTaskPatch,
  );

  try {
    // Happy path over both loopback transports in one coordinator tick.
    final httpOutbox = _newOutbox();
    final gqlOutbox = _newOutbox();
    await httpOutbox.enqueue(
      'h1',
      TaskItemPatch().withTitle('REST Local'),
      requestId: 'req-http-1',
    );
    await gqlOutbox.enqueue(
      'g1',
      TaskItemPatch().withTitle('GQL Local'),
      requestId: 'req-gql-1',
    );

    final coordinator = ZfaSyncCoordinator(
      <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
        'RestTask': _newRegistration(httpOutbox, httpTransport),
        'GqlTask': _newRegistration(gqlOutbox, gqlTransport),
      },
    );
    final okReport = await coordinator.tick();
    check(okReport.ok, 'Loopback coordinator report.ok');
    checkEquals(okReport.delivered, 2, 'Loopback coordinator delivered total');
    checkEquals(
      okReport.entries['RestTask']?.outcome,
      ZfaSyncOutcome.flushed,
      'REST flushed',
    );
    checkEquals(
      okReport.entries['GqlTask']?.outcome,
      ZfaSyncOutcome.flushed,
      'GraphQL flushed',
    );
    checkEquals(restPushed.length, 1, 'REST server received 1 patch');
    checkEquals(gqlPushed.length, 1, 'GraphQL server received 1 patch');
    checkEquals(
      (await httpOutbox.pendingKeys).length,
      0,
      'REST outbox drained',
    );
    checkEquals(
      (await gqlOutbox.pendingKeys).length,
      0,
      'GraphQL outbox drained',
    );

    // Error probes: HTTP 500 and malformed JSON yield typed AppFailure in report.
    restMode = '500';
    gqlMode = '500';
    await httpOutbox.enqueue(
      'h2',
      TaskItemPatch().withTitle('Retry REST'),
      requestId: 'req-http-2',
    );
    await gqlOutbox.enqueue(
      'g2',
      TaskItemPatch().withTitle('Retry GQL'),
      requestId: 'req-gql-2',
    );
    final fail500 = await coordinator.tick();
    check(!fail500.ok, '500 report is not ok');
    checkEquals(
      fail500.entries['RestTask']?.outcome,
      ZfaSyncOutcome.deferred,
      'REST 500 deferred',
    );
    check(
      fail500.entries['RestTask']?.failure is AppFailure,
      'REST 500 carries typed AppFailure',
    );
    checkEquals(
      fail500.entries['GqlTask']?.outcome,
      ZfaSyncOutcome.deferred,
      'GraphQL 500 deferred',
    );
    check(
      fail500.entries['GqlTask']?.failure is AppFailure,
      'GraphQL 500 carries typed AppFailure',
    );

    restMode = 'bad-json';
    gqlMode = 'bad-json';
    final badJsonOutbox = _newOutbox();
    final badGqlOutbox = _newOutbox();
    await badJsonOutbox.enqueue(
      'h3',
      TaskItemPatch().withTitle('Bad JSON'),
      requestId: 'req-http-3',
    );
    await badGqlOutbox.enqueue(
      'g3',
      TaskItemPatch().withTitle('Bad GQL JSON'),
      requestId: 'req-gql-3',
    );
    final badJsonCoord = ZfaSyncCoordinator(
      <String, ZfaSyncRegistration<ZorphyEntityBase<Object?>, Object?>>{
        'RestBadJson': _newRegistration(badJsonOutbox, httpTransport),
        'GqlBadJson': _newRegistration(badGqlOutbox, gqlTransport),
      },
    );
    final badJsonReport = await badJsonCoord.tick();
    checkEquals(
      badJsonReport.entries['RestBadJson']?.outcome,
      ZfaSyncOutcome.deferred,
      'REST malformed JSON deferred',
    );
    checkEquals(
      badJsonReport.entries['RestBadJson']?.failure?.code,
      'sync.pull.body',
      'REST malformed JSON reports typed boundaryViolation',
    );
    checkEquals(
      badJsonReport.entries['GqlBadJson']?.outcome,
      ZfaSyncOutcome.deferred,
      'GraphQL malformed JSON deferred',
    );
    check(
      badJsonReport.entries['GqlBadJson']?.failure is AppFailure,
      'GraphQL malformed JSON wraps FormatException in typed AppFailure',
    );

    await badJsonCoord.close();
    await coordinator.close();
  } finally {
    await httpTransport.close();
    await gqlTransport.close();
    httpClient.close();
    await serverSub.cancel();
    await server.close();
  }
}
