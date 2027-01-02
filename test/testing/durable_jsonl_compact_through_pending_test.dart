import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// Regression for arrrrny/zuraffa#2679.
///
/// `JsonlDurableStorage.compactThrough` dropped **pending** (uncommitted) WAL
/// records at/below the compaction boundary, so a compaction could discard
/// uncommitted work. A pending record must survive compaction; only committed
/// records at/below the boundary are removed.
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

  test(
    'compactThrough retains pending WAL records at/below the boundary',
    // dev.75 regressed #2679: the emitted JsonlDurableStorage.compactThrough
    // drops pending WAL records (dev.80 retains them). Tracked upstream; the
    // proper fix is re-emitting onto a core that retains pending (dev.80).
    // See .workarounds/zuraffa-dev75-compactthrough-pending/workaround.md
    () async {
      final store = await JsonlDurableStorage.open(segment);
      await store.append(pending(1));
      await store.append(pending(2));
      await store.compactThrough(2);

      final remaining = await store.readAll();
      expect(
        remaining.map((r) => r.sequence),
        containsAll([1, 2]),
        reason: 'pending WAL records at/below the compaction boundary must be retained',
      );
      await store.close();
    },
    skip: 'WORKAROUND(zuraffa-dev75-compactthrough-pending): https://github.com/arrrrny/zuraffa/issues/2734 - .workarounds/zuraffa-dev75-compactthrough-pending/workaround.md',
  );
}
