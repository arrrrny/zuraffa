part of 'store_adapter_suite.dart';

/// Registers the store-adapter suite's INDEX tests: a query answered from a
/// maintained index agrees with a plain scan after patch and delete, and the
/// last watch emission agrees with the current scan.
///
/// Registration only: the assertions live in the tests, so the same callbacks
/// serve any runner. Split from [runStoreAdapterConformanceSuite] so this
/// phase's mutant mass stays inside a mutation shard's ideal slice.
void _registerStoreAdapterIndexTests<T extends ZorphyEntityBase<Object?>>({
  required ZfaConformanceHarness harness,
  required ZfaStoreAdapter<T> Function() createAdapter,
  required T Function(int seed) buildEntity,
  required ZorphyPatch<T> Function(T entity) buildPatch,
  required ZorphyFilter<T> Function(T entity) buildFilter,
}) {
  // Index cases (ZFC-A2, #236): a query that is answered from an index the
  // adapter maintains must agree with a plain scan of the same rows, at every
  // mutation. A stale index (a patch that moved a tuple but did not update
  // it, a delete that left its key behind) shows up here as a disagreement,
  // for the in-memory store and for any persisted adapter alike.
  harness.test('query agrees with a scan after patch and delete', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final first = buildEntity(0);
    final second = buildEntity(1);

    Future<void> assertAgrees(ZorphyFilter<T> filter, String stage) async {
      final all = _value(harness, await adapter.readAll(), 'readAll');
      harness.expectEqual(
        _sortedByKey(adapter, adapter.query(where: filter).all()),
        _sortedByKey(adapter, all.where(filter.matches)),
        reason: 'the query must agree with a scan at $stage',
      );
    }

    await adapter.upsert(first);
    await adapter.upsert(second);
    await assertAgrees(buildFilter(first), 'seed');

    final key = adapter.descriptor.zfaPrincipalKeyOf(first);
    await adapter.patch(key, buildPatch(first));
    // Re-read the patched entity and query by ITS filter too: a filter built
    // from the pre-patch entity can read a field the patch did not touch, and
    // then the patch stage could never expose a stale index tuple.
    final patched = _value(harness, await adapter.read(key), 'read');
    // `patched!` is the assertion: a backend answering null here throws, and
    // the index cases below then run against a patched entity that exists.
    final patchedEntity = patched!;
    await assertAgrees(buildFilter(first), 'patch');
    await assertAgrees(buildFilter(patchedEntity), 'patch (patched entity)');

    await adapter.delete(key);
    await assertAgrees(buildFilter(first), 'delete');
    await assertAgrees(buildFilter(patchedEntity), 'delete (patched entity)');
  });

  harness.test('watch agrees with a scan across mutations', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final first = buildEntity(0);
    final second = buildEntity(1);
    final filter = buildFilter(first);
    await adapter.upsert(first);
    await adapter.upsert(second);

    final events = <List<T>>[];
    final subscription = adapter.watch(where: filter).listen(events.add);
    await adapter.patch(
      adapter.descriptor.zfaPrincipalKeyOf(second),
      buildPatch(second),
    );
    await adapter.delete(adapter.descriptor.zfaPrincipalKeyOf(first));
    final _ = await Future<void>.delayed(Duration.zero);

    final all = _value(harness, await adapter.readAll(), 'readAll');
    harness.expectEqual(
      _sortedByKey(adapter, events.last),
      _sortedByKey(adapter, all.where(filter.matches)),
      reason: 'the last watch emission must agree with the current scan',
    );
    await subscription.cancel();
  });
}
