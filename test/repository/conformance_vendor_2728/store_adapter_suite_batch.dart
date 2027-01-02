part of 'store_adapter_suite.dart';

/// Registers the store-adapter suite's BATCH tests: a throwing callback rolls
/// back its staged upsert, and its staged patch, leaving the store exactly as
/// it was.
///
/// Registration only: the assertions live in the tests, so the same callbacks
/// serve any runner. Split from [runStoreAdapterConformanceSuite] so this
/// phase's mutant mass stays inside a mutation shard's ideal slice.
void _registerStoreAdapterBatchTests<T extends ZorphyEntityBase<Object?>>({
  required ZfaConformanceHarness harness,
  required ZfaStoreAdapter<T> Function() createAdapter,
  required T Function(int seed) buildEntity,
  required ZorphyPatch<T> Function(T entity) buildPatch,
}) {
  // One staged write per case, not two in one: a backend that keeps the
  // staged set on a throw is only pinned write-by-write when each case
  // stages exactly the write its assertion is about. With both staged in
  // one case, keeping either one alone is enough to fail it, and the other
  // write's rollback is never observed.
  harness.test(
    'batch rolls back a staged upsert when the callback throws',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final before = _value(harness, await adapter.readAll(), 'readAll');

      final result = await adapter.batch((batch) {
        batch.upsert(adapter.descriptor, buildEntity(1));
        throw StateError('the caller threw inside the batch');
      });

      final failure = result.errorOrNull as AppFailure;
      harness.expectTrue(
        failure.message.contains('the caller threw inside the batch'),
        reason:
            'the callback error is carried into the failure, '
            'got $failure',
      );
      final after = _value(harness, await adapter.readAll(), 'readAll');
      harness.expectEqual(
        _sortedByKey(adapter, after),
        _sortedByKey(adapter, before),
        reason: 'a throwing callback must leave the store exactly as it was',
      );
    },
  );

  harness.test(
    'batch rolls back a staged patch when the callback throws',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final kept = buildEntity(0);
      _value(harness, await adapter.upsert(kept), 'upsert');
      final before = _value(harness, await adapter.readAll(), 'readAll');

      final result = await adapter.batch((batch) {
        batch.patch(
          adapter.descriptor,
          adapter.descriptor.zfaPrincipalKeyOf(kept),
          buildPatch(kept),
        );
        throw StateError('the caller threw inside the batch');
      });

      final failure = result.errorOrNull as AppFailure;
      harness.expectTrue(
        failure.message.contains('the caller threw inside the batch'),
        reason:
            'the callback error is carried into the failure, '
            'got $failure',
      );
      final after = _value(harness, await adapter.readAll(), 'readAll');
      harness.expectEqual(
        _sortedByKey(adapter, after),
        _sortedByKey(adapter, before),
        reason: 'a throwing callback must leave the store exactly as it was',
      );
    },
  );
}
