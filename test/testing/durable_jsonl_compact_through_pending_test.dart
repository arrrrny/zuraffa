import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// Regression for arrrrny/zuraffa#2679, revised for #2763.
///
/// Contract: `JsonlDurableStorage.compactThrough` is INCLUSIVE through
/// [sequenceNumber] for every record at or below it, PENDING included — the
/// shared contract (zuraffa_core's journal conformance suite, and the SQLite
/// backend which deletes rows without a status filter) drops all of them, and
/// keeping a pending record would diverge the JSONL log from the SQL store on
/// the same contract (see the facade's own compactThrough doc comment).
///
/// This test originally asserted the #2679 retention behavior (a pending record
/// must survive compaction). The re-emit aligned the facade with the shared
/// inclusive-removal contract, so this test is revised to that contract with
/// the rationale recorded here (cross-backend parity with the SQLite backend
/// and the core conformance; the re-emit's filter is intentional). No 생산
/// production compactThrough caller was found (review #5), so the contract
/// change is not inferred from production intent.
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

  test('compactThrough removes every record at/below the boundary, pending included', () async {
    final store = await JsonlDurableStorage.open(segment);
    await store.append(pending(1));
    await store.append(pending(2));
    await store.append(pending(3));
    await store.compactThrough(2);

    final remaining = await store.readAll();
    expect(
      remaining.map((r) => r.sequence),
      [3],
      reason:
          'inclusive removal: pending records at/below the boundary are '
          'removed; only the record above it is retained',
    );
    await store.close();
  });

  test('compactThrough through the max sequence empties the log', () async {
    final store = await JsonlDurableStorage.open(segment);
    await store.append(pending(1));
    await store.append(pending(2));
    await store.compactThrough(2);
    expect(await store.readAll(), isEmpty);
    await store.close();
  });
}
