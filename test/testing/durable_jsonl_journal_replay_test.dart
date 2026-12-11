import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';

/// The crash-replay contract of the file-WAL durable store (arrrrny/zuraffa#2373).
///
/// A crash mid-append leaves a partial JSON line at the tail of the segment.
/// Reopening must drop that torn tail and replay the committed prefix
/// exactly; a malformed record that is *not* the tail is corruption and must
/// surface as a typed `AppFailure.storage` naming the record.
void main() {
  late Directory temp;
  late File segment;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('durable_jsonl_replay_');
    segment = File('${temp.path}/durable.jsonl');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ZfaWalRecord record(int sequence) => ZfaWalRecord(
    sequence: sequence,
    intentName: 'intent-$sequence',
    intentDigest: 'digest-$sequence',
    status: ZfaWalStatus.pending,
  );

  test('a torn tail is discarded and the committed prefix replays', () async {
    final store = await JsonlDurableStorage.open(segment);
    await store.append(record(1));
    await store.append(record(2));
    await store.close();

    final before = segment.readAsStringSync();
    expect(before.trim().split('\n'), hasLength(2));

    // The crash: half an envelope appended, never flushed to completion.
    segment.writeAsStringSync(
      '{"kind":"wal","op":"upsert","id":"wal-3-x","wire"',
      mode: FileMode.append,
      flush: true,
    );

    final reopened = await JsonlDurableStorage.open(segment);
    final replayed = await reopened.readAll();
    expect(replayed.map((r) => r.sequence), <int>[1, 2]);
    await reopened.close();

    expect(
      segment.readAsStringSync().contains('wal-3-x'),
      isFalse,
      reason: 'the torn tail must leave the file, not just memory',
    );
  });

  test(
    'a corrupt interior record is a typed storage failure with its id',
    () async {
      final store = await JsonlDurableStorage.open(segment);
      await store.append(record(1));
      await store.close();

      segment.writeAsStringSync(
        '{"kind":"wal","op":"upsert","id":"wal-2-bad","wire":"nope"}\n'
        '${jsonEnvelopeFor(record(3))}\n',
        mode: FileMode.append,
        flush: true,
      );

      await expectLater(
        JsonlDurableStorage.open(segment),
        throwsA(
          isA<AppFailure>()
              .having((f) => f.code, 'code', 'storage.corrupt_record')
              .having((f) => f.message, 'message', contains('wal-2-bad')),
        ),
      );
    },
  );
}

/// A valid stored envelope for [record], matching the segment's wire shape.
String jsonEnvelopeFor(ZfaWalRecord record) =>
    '{"kind":"wal","op":"upsert","id":"${record.recordId}",'
    '"wire":${_json(record.toWire())}}\n';

String _json(Object? value) {
  if (value is String) return '"${value.replaceAll('"', r'\"')}"';
  if (value is Map) {
    return '{${value.entries.map((e) => '${_json(e.key as String)}:${_json(e.value)}').join(',')}}';
  }
  if (value is List) return '[${value.map(_json).join(',')}]';
  if (value == null) return 'null';
  return '$value';
}
