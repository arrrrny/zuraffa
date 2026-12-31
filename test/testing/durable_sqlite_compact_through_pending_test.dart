import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// Regression for arrrrny/zuraffa#2679 (SQLite counterpart).
///
/// The retention fix ships in both backends, but the JSONL-only test could not
/// catch a revert of the SQLite `compactThrough` pending filter. A pending
/// record must survive SQLite compaction; only committed records at/below the
/// boundary are removed.
void main() {
  late Directory temp;
  late File database;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wal_compact_pending_sqlite_');
    database = File('${temp.path}/durable.db');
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
    'compactThrough retains pending WAL records at/below the boundary (sqlite)',
    () async {
      final store = await SqliteDurableStorage.open(database);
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
  );
}
