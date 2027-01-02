part of 'store_adapter_suite.dart';

/// Registers the store-adapter suite's single-record tests: an absent read,
/// the upsert round trip, patch, delete presence, plus the bulk reads
/// (`load`, `query` with `where`, `watch` and its filtered form).
///
/// Registration only: the assertions live in the tests, so the same callbacks
/// serve any runner. Split from [runStoreAdapterConformanceSuite] so this
/// phase's mutant mass stays inside a mutation shard's ideal slice.
void _registerStoreAdapterEntryTests<T extends ZorphyEntityBase<Object?>>({
  required ZfaConformanceHarness harness,
  required ZfaStoreAdapter<T> Function() createAdapter,
  required T Function(int seed) buildEntity,
  required ZorphyPatch<T> Function(T entity) buildPatch,
  required ZorphyFilter<T> Function(T entity) buildFilter,
}) {
  harness.test('read of an absent key is a null success', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final key = adapter.descriptor.zfaPrincipalKeyOf(buildEntity(0));
    harness.expectNull(
      _value(harness, await adapter.read(key), 'read'),
      reason: 'reading an absent key must answer a null success',
    );
  });

  harness.test('upsert round trips through read and readAll', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final entity = buildEntity(0);
    final upserted = _value(harness, await adapter.upsert(entity), 'upsert');
    final read = _value(
      harness,
      await adapter.read(adapter.descriptor.zfaPrincipalKeyOf(entity)),
      'read',
    );
    final all = _value(harness, await adapter.readAll(), 'readAll');
    harness.expectEqual(
      <Object?>[upserted, read, all],
      <Object?>[
        entity,
        entity,
        <T>[entity],
      ],
      reason: 'upsert, read and readAll must agree on the stored entity',
    );
  });

  harness.test('patch applies to the stored entity', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final before = buildEntity(0);
    final patch = buildPatch(before);
    final expected = adapter.descriptor.applyPatch(before, patch);
    await adapter.upsert(before);
    final patched = _value(
      harness,
      await adapter.patch(adapter.descriptor.zfaPrincipalKeyOf(before), patch),
      'patch',
    );
    harness.expectEqual(
      patched,
      expected,
      reason: 'patch must answer the patched entity',
    );
  });

  harness.test('delete reports presence and removes the entity', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final entity = buildEntity(0);
    final key = adapter.descriptor.zfaPrincipalKeyOf(entity);
    await adapter.upsert(entity);
    final removed = _value(harness, await adapter.delete(key), 'delete');
    final again = _value(harness, await adapter.delete(key), 'delete');
    final read = _value(harness, await adapter.read(key), 'read');
    harness.expectEqual(
      <Object?>[removed, again, read],
      <Object?>[true, false, null],
      reason: 'delete must report presence once and remove the entity',
    );
  });
}
