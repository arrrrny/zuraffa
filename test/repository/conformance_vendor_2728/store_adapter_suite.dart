import 'dart:async';

import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

part 'store_adapter_suite_entries.dart';
part 'store_adapter_suite_batch.dart';
part 'store_adapter_suite_compare_and_set.dart';
part 'store_adapter_suite_query.dart';
part 'store_adapter_suite_indexes.dart';
part 'store_adapter_suite_watch_query.dart';

/// Shared contract conformance suite for any [ZfaStoreAdapter] implementation
/// (`InMemoryZfaStore`, the generated `<Mechanism><Entity>StoreAdapter`, ...).
///
/// The caller supplies the adapter factory and the entity vocabulary; every
/// expectation is derived from [ZfaStoreAdapter.descriptor], so the suite runs
/// unchanged against every backend and every entity type:
///
///  * [createAdapter] builds a fresh, empty adapter per test case;
///  * [buildEntity] builds an entity for a seed, distinct seeds being distinct
///    entities (distinct principal keys);
///  * [buildPatch] builds a non-empty patch over the entity it receives; for
///    the drift case below to expose a stale index after a patch it should
///    change a field [buildFilter] reads;
///  * [buildFilter] builds a filter matching exactly the entity it receives.
///
/// One contract, six phases of an adapter's life. Each phase registers from its
/// own file so no single source carries more mutant mass than a mutation shard
/// can absorb; this entry point is what callers see, and its name, signature
/// and registration order are unchanged. Two batch-lifecycle cases —
/// commit-success and post-dispose — are registered here alongside the
/// per-phase registrations.
void runStoreAdapterConformanceSuite2728<T extends ZorphyEntityBase<Object?>>({
  required ZfaConformanceHarness harness,
  required ZfaStoreAdapter<T> Function() createAdapter,
  required T Function(int seed) buildEntity,
  required ZorphyPatch<T> Function(T entity) buildPatch,
  required ZorphyFilter<T> Function(T entity) buildFilter,
}) {
  harness.group('ZfaStoreAdapter conformance suite', () {
    _registerStoreAdapterEntryTests<T>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: buildEntity,
      buildPatch: buildPatch,
      buildFilter: buildFilter,
    );
    _registerStoreAdapterBatchTests<T>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: buildEntity,
      buildPatch: buildPatch,
    );
    harness.test('batch applies every staged write and reports the mutation set on success', () async {
      final adapter = _createAdapter(harness, createAdapter);
      final entity = buildEntity(1);
      final patch = buildPatch(entity);
      final result = await adapter.batch((batch) {
        batch.upsert(adapter.descriptor, entity);
        batch.patch(
          adapter.descriptor,
          adapter.descriptor.zfaPrincipalKeyOf(entity),
          patch,
        );
      });
      final mutation = _value(harness, result, 'batch');
      harness.expectEqual(
        mutation.applied,
        2,
        reason:
            'a successful batch applies every staged write (upsert + patch)',
      );
      harness.expectEqual(
        mutation.entries.length,
        2,
        reason: 'the mutation reports both writes',
      );
      // The upsert entry holds the inserted entity; the patch entry holds the
      // patched one — the store's own result of applying each staged write.
      harness.expectEqual(
        mutation.entries[0].entity,
        entity,
        reason: 'the upsert entry holds the inserted entity',
      );
      harness.expectTrue(
        mutation.entries[1].entity != null &&
            mutation.entries[1].entity != entity,
        reason: 'the patch entry holds a patched entity, not the pre-patch one',
      );
      // The store now holds the patched entity under the key.
      final readBack = _value(harness, await adapter.readAll(), 'readAll');
      // WORKAROUND(core-77-conformance-equality): https://github.com/arrrrny/zuraffa_core/issues/918 — .workarounds/core-77-conformance-equality/workaround.md
      // Core .77 suite looks the read-back up with == on a Map principal key (identity -> false, no element).
      // This vendor compares by value (.toString()) until core publishes the fix; then drop the vendor.
      final stored = readBack.singleWhere(
        (e) =>
            adapter.descriptor.zfaPrincipalKeyOf(e).toString() ==
            adapter.descriptor.zfaPrincipalKeyOf(entity).toString(),
      );
      harness.expectEqual(
        stored,
        mutation.entries[1].entity,
        reason: 'the committed batch leaves the patched entity stored',
      );
    });
    harness.test('dispose is idempotent and a later batch answers without hanging', () async {
      final adapter = _createAdapter(harness, createAdapter);
      await adapter.dispose();
      await adapter
          .dispose(); // idempotent: a second dispose is a no-op, must not throw
      // After dispose the adapter must neither hang nor leak a raw async
      // error: it answers a Result (fail-closed, or its documented
      // post-dispose answer) within a bounded time. A hang or a raw throw
      // fails here instead of hanging the suite.
      try {
        await adapter
            .batch((batch) {
              batch.upsert(adapter.descriptor, buildEntity(2));
            })
            .timeout(const Duration(seconds: 10));
      } on Exception catch (error) {
        harness.fail(
          'batch after dispose did not answer cleanly within 10s ($error); '
          'expected a Result',
        );
      }
    });
    _registerStoreAdapterCompareAndSetTests<T>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: buildEntity,
      buildPatch: buildPatch,
    );
    _registerStoreAdapterQueryTests<T>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: buildEntity,
      buildFilter: buildFilter,
    );
    _registerStoreAdapterIndexTests<T>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: buildEntity,
      buildPatch: buildPatch,
      buildFilter: buildFilter,
    );
    _registerStoreAdapterWatchQueryTests<T>(
      harness: harness,
      createAdapter: createAdapter,
      buildEntity: buildEntity,
    );
  });
}

/// Builds the adapter under test and, when the runner offers a teardown hook,
/// disposes it after the case: a backend holding real handles must not leak
/// one per test.
ZfaStoreAdapter<T> _createAdapter<T extends ZorphyEntityBase<Object?>>(
  ZfaConformanceHarness harness,
  ZfaStoreAdapter<T> Function() createAdapter,
) {
  final adapter = createAdapter();
  harness.addTearDown?.call(adapter.dispose);
  return adapter;
}

/// The entities ordered by principal key, so two adapters' answers compare
/// regardless of insertion order.
List<T> _sortedByKey<T extends ZorphyEntityBase<Object?>>(
  ZfaStoreAdapter<T> adapter,
  Iterable<T> entities,
) {
  final out = List<T>.of(entities);
  out.sort(
    (a, b) => adapter.descriptor
        .zfaPrincipalKeyOf(a)
        .toString()
        .compareTo(adapter.descriptor.zfaPrincipalKeyOf(b).toString()),
  );
  return out;
}

/// The value of a successful [result], failing the current test with
/// [operation]'s name when it is an [Err].
V _value<V>(
  ZfaConformanceHarness harness,
  Result<V, AppFailure> result,
  String operation,
) {
  harness.expectEqual(
    result.isOk,
    true,
    reason: '$operation must succeed, got ${result.errorOrNull}',
  );
  return result.valueOrNull as V;
}
