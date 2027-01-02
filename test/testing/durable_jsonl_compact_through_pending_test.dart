import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// Compaction contract for `JsonlDurableStorage.compactThrough` — matches
/// `zuraffa_core`'s journal conformance suite and the SQLite backend:
/// compaction is inclusive through `sequenceNumber` for every record at or
/// below it (pending included), so JSONL and SQLite never diverge.
void main() {
  late Directory temp;
  late File segment;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wal_compact_pending_');
    segment = File('${temp.path}/durable.jsonl');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ZfaWalRecord pending(int sequence) => ZfaWalRecord(
    sequence: sequence,
    intentName: 'intent-$sequence',
    intentDigest: 'digest-$sequence',
    status: ZfaWalStatus.pending,
  );

  test('compactThrough drops WAL records inclusively through the boundary', () async {
    final store = await JsonlDurableStorage.open(segment);
    await store.append(pending(1));
    await store.append(pending(2));
    await store.append(pending(3));
    await store.compactThrough(2);

    final remaining = await store.readAll();
    expect(
      remaining.map((r) => r.sequence).toList(),
      <int>[3],
      reason:
          'records at or below the compaction boundary are dropped inclusively',
    );
    await store.close();
  });
}
