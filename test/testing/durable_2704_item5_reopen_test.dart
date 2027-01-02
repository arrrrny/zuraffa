import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// Regression for arrrrny/zuraffa#2704 item 5: after a committed WAL record
/// with metadata is replaced by a pending upsert with the same id, a retained
/// rewrite must not re-emit the old commit envelope. Reopening must replay the
/// replacement as pending, not committed — before and after compaction.
void main() {
  late Directory temp;
  late File segment;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('durable_2704_item5_');
    segment = File('${temp.path}/durable.jsonl');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  ZfaWalRecord rec(
    int sequence,
    String intentName,
    String id,
    ZfaWalStatus status,
  ) => ZfaWalRecord(
    sequence: sequence,
    intentName: intentName,
    intentDigest: id,
    status: status,
  );

  test(
    'replacement upsert is not replayed as committed after compaction',
    () async {
      final store = await JsonlDurableStorage.open(segment);
      final committed = rec(1, 'intent-a', 'id-X', ZfaWalStatus.pending);
      await store.append(committed);
      await store.markCommitted(committed.recordId, commitMetadata: {'k': 'v'});
      // replacement pending upsert sharing the SAME recordId (same sequence),
      // so this is a true same-ID upsert rather than a new record
      final replacement = rec(1, 'intent-a', 'id-X', ZfaWalStatus.pending);
      expect(replacement.recordId, committed.recordId);
      await store.append(replacement);
      // compact BELOW the shared sequence to force a retained rewrite that
      // must not emit the stale committed envelope for id-X
      await store.compactThrough(0);
      await store.close();

      final reopened = await JsonlDurableStorage.open(segment);
      final uncommitted = await reopened.readUncommitted();
      expect(
        uncommitted.any(
          (r) => r.intentDigest == 'id-X' && r.status == ZfaWalStatus.pending,
        ),
        isTrue,
        reason:
            'after compaction the replacement for id-X must replay as pending, '
            'not committed (the stale commit envelope must not be re-emitted)',
      );
      final all = await reopened.readAll();
      final x = all.where((r) => r.intentDigest == 'id-X').toList();
      expect(x, isNotEmpty);
      expect(
        x.any((r) => r.status == ZfaWalStatus.pending),
        isTrue,
        reason: 'id-X must be present as the pending replacement, not a committed record',
      );
      await reopened.close();
    },
  );

  test(
    'replay then rewrite does not re-emit the stale commit envelope',
    () async {
      // Log written before the fix: commit id-X with metadata, then a pending
      // replacement for the same id. Replaying must clear the stale commit
      // metadata when it replays the replacement upsert; a following rewrite
      // must not re-emit the old commit envelope, or reopening replays id-X as
      // committed (arrrrny/zuraffa#2704 item 5).
      final store = await JsonlDurableStorage.open(segment);
      final committed = rec(1, 'intent-a', 'id-X', ZfaWalStatus.pending);
      await store.append(committed);
      await store.markCommitted(committed.recordId, commitMetadata: {'k': 'v'});
      await store.append(rec(2, 'intent-a', 'id-X', ZfaWalStatus.pending));
      await store.close();

      // Replay the stale log, then force a rewrite.
      final replaying = await JsonlDurableStorage.open(segment);
      expect((await replaying.readAll()), isNotEmpty);
      await replaying.compactThrough(1);
      await replaying.close();

      final reopened = await JsonlDurableStorage.open(segment);
      final uncommitted = await reopened.readUncommitted();
      expect(
        uncommitted.any(
          (r) => r.intentDigest == 'id-X' && r.status == ZfaWalStatus.pending,
        ),
        isTrue,
        reason:
            'after replay+rewrite the replacement for id-X must replay as pending, '
            'not committed (the stale commit envelope must not be re-emitted)',
      );
      await reopened.close();
    },
  );
}
