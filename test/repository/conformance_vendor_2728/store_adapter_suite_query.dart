part of 'store_adapter_suite.dart';

/// Registers the store-adapter suite's bulk-read tests: `load` and `query`
/// agree with `readAll`, and `watch` emits the current list then every
/// mutation, honoring its `where` on each emission.
///
/// Registration only: the assertions live in the tests, so the same callbacks
/// serve any runner. Split from [runStoreAdapterConformanceSuite] so this
/// phase's mutant mass stays inside a mutation shard's ideal slice.
void _registerStoreAdapterQueryTests<T extends ZorphyEntityBase<Object?>>({
  required ZfaConformanceHarness harness,
  required ZfaStoreAdapter<T> Function() createAdapter,
  required T Function(int seed) buildEntity,
  required ZorphyFilter<T> Function(T entity) buildFilter,
}) {
  harness.test('load returns the stored entities', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final first = buildEntity(0);
    final second = buildEntity(1);
    await adapter.upsert(first);
    await adapter.upsert(second);
    final loaded = _value(harness, await adapter.load(), 'load');
    final all = _value(harness, await adapter.readAll(), 'readAll');
    final expected = _sortedByKey(adapter, <T>[first, second]);
    harness.expectEqual(
      <Object?>[_sortedByKey(adapter, loaded), _sortedByKey(adapter, all)],
      <Object?>[expected, expected],
      reason: 'load must return the same entities readAll does',
    );
  });

  harness.test('query returns every entity and honors where', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final first = buildEntity(0);
    final second = buildEntity(1);
    // Inserted in reverse key order: a query that drops the ordering step
    // (or the sort helper's) is then observable.
    await adapter.upsert(second);
    await adapter.upsert(first);
    final all = adapter.query().all();
    final filtered = adapter.query(where: buildFilter(first)).all();
    harness.expectEqual(
      <Object?>[_sortedByKey(adapter, all), filtered],
      <Object?>[
        _sortedByKey(adapter, <T>[first, second]),
        <T>[first],
      ],
      reason: 'query must return every entity and where must filter it',
    );
  });

  harness.test('watch emits the current list then every mutation', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final first = buildEntity(0);
    final second = buildEntity(1);
    await adapter.upsert(first);
    final events = <List<T>>[];
    final subscription = adapter.watch().listen(events.add);
    await adapter.upsert(second);
    await adapter.delete(adapter.descriptor.zfaPrincipalKeyOf(first));
    final _ = await Future<void>.delayed(Duration.zero);
    harness.expectEqual(
      events.map((event) => _sortedByKey(adapter, event)).toList(),
      <List<T>>[
        <T>[first],
        _sortedByKey(adapter, <T>[first, second]),
        <T>[second],
      ],
      reason: 'watch must emit on listen and after every mutation',
    );
    await subscription.cancel();
  });

  harness.test('watch honors where on every emission', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final first = buildEntity(0);
    final second = buildEntity(1);
    await adapter.upsert(first);
    await adapter.upsert(second);
    final events = <List<T>>[];
    final subscription = adapter
        .watch(where: buildFilter(first))
        .listen(events.add);
    await adapter.upsert(first);
    final _ = await Future<void>.delayed(Duration.zero);
    harness.expectEqual(events, <List<T>>[
      <T>[first],
      <T>[first],
    ], reason: 'watch must emit the filtered list on listen and on change');
    await subscription.cancel();
  });
}
