part of 'store_adapter_suite.dart';

/// Registers the store-adapter suite's COMPARE-AND-SET tests: insert and
/// replace, refusal without building, throwing predicate/builder folded into
/// an Err, a foreign-keyed next value, an unaddressable key, and exactly one
/// winner among racing writers.
///
/// Registration only: the assertions live in the tests, so the same callbacks
/// serve any runner. Split from [runStoreAdapterConformanceSuite] so this
/// phase's mutant mass stays inside a mutation shard's ideal slice.
void
_registerStoreAdapterCompareAndSetTests<T extends ZorphyEntityBase<Object?>>({
  required ZfaConformanceHarness harness,
  required ZfaStoreAdapter<T> Function() createAdapter,
  required T Function(int seed) buildEntity,
  required ZorphyPatch<T> Function(T entity) buildPatch,
}) {
  harness.test(
    'compareAndSet inserts when the predicate accepts an absent key',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final entity = buildEntity(0);
      final key = adapter.descriptor.zfaPrincipalKeyOf(entity);
      T? predicateSaw;
      T? nextSaw;

      final stored = _value(
        harness,
        await adapter.compareAndSet(
          key,
          (current) {
            predicateSaw = current;
            return current == null;
          },
          (current) {
            nextSaw = current;
            return entity;
          },
        ),
        'compareAndSet',
      );

      harness.expectEqual(
        stored,
        entity,
        reason: 'a compareAndSet the predicate accepts stores its next value',
      );
      harness.expectNull(
        predicateSaw,
        reason: 'the predicate must see the absent current value',
      );
      harness.expectNull(
        nextSaw,
        reason: 'next must see the same current value the predicate did',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        entity,
        reason: 'the accepted swap must be readable under its key',
      );
    },
  );

  harness.test(
    'compareAndSet replaces the entity the predicate accepts',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final before = buildEntity(0);
      final patch = buildPatch(before);
      final after = adapter.descriptor.applyPatch(before, patch);
      _value(harness, await adapter.upsert(before), 'upsert');
      final key = adapter.descriptor.zfaPrincipalKeyOf(before);

      final stored = _value(
        harness,
        await adapter.compareAndSet(
          key,
          (current) => current == before,
          (current) => adapter.descriptor.applyPatch(current!, patch),
        ),
        'compareAndSet',
      );

      harness.expectEqual(
        stored,
        after,
        reason: 'the swap must answer the entity it stored',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        after,
        reason: 'the swapped entity must replace the stored one',
      );
    },
  );

  harness.test(
    'compareAndSet refuses without writing and without building a next '
    'value',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final entity = buildEntity(0);
      _value(harness, await adapter.upsert(entity), 'upsert');
      final key = adapter.descriptor.zfaPrincipalKeyOf(entity);
      var built = false;

      final refused = _value(
        harness,
        await adapter.compareAndSet(key, (current) => false, (current) {
          built = true;
          return current!;
        }),
        'compareAndSet',
      );

      harness.expectNull(
        refused,
        reason: 'a refusal answers null, never a value',
      );
      harness.expectFalse(
        built,
        reason: 'next must not run when the predicate refuses',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        entity,
        reason: 'a refusal must not write',
      );
    },
  );

  harness.test(
    'compareAndSet folds a throwing predicate into an Err and writes '
    'nothing',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final entity = buildEntity(0);
      _value(harness, await adapter.upsert(entity), 'upsert');
      final key = adapter.descriptor.zfaPrincipalKeyOf(entity);

      final result = await adapter.compareAndSet(
        key,
        (current) => throw StateError('the predicate threw'),
        (current) => current!,
      );

      harness.expectEqual(
        result.isErr,
        true,
        reason: 'a throwing predicate must answer an Err, got $result',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        entity,
        reason: 'a failed compare must not write',
      );
    },
  );

  harness.test(
    'compareAndSet folds a throwing next builder into an Err and writes '
    'nothing',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final entity = buildEntity(0);
      _value(harness, await adapter.upsert(entity), 'upsert');
      final key = adapter.descriptor.zfaPrincipalKeyOf(entity);

      final result = await adapter.compareAndSet(
        key,
        (current) => true,
        (current) => throw StateError('the builder threw'),
      );

      harness.expectEqual(
        result.isErr,
        true,
        reason: 'a throwing next must answer an Err, got $result',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        entity,
        reason: 'a failed swap must not write',
      );
    },
  );

  harness.test(
    'compareAndSet refuses a next value keyed elsewhere and writes nothing',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final entity = buildEntity(0);
      final other = buildEntity(1);
      _value(harness, await adapter.upsert(entity), 'upsert');
      final key = adapter.descriptor.zfaPrincipalKeyOf(entity);
      final otherKey = adapter.descriptor.zfaPrincipalKeyOf(other);

      final result = await adapter.compareAndSet(
        key,
        (current) => true,
        (current) => other,
      );

      harness.expectEqual(
        result.errorOrNull?.code,
        'store.cas.key',
        reason: 'a next keyed elsewhere must be refused with store.cas.key',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        entity,
        reason: 'the refused swap must leave the row under key untouched',
      );
      harness.expectNull(
        _value(harness, await adapter.read(otherKey), 'read'),
        reason: 'the refused swap must not write the replacement key',
      );
    },
  );

  harness.test(
    'compareAndSet answers an Err, never a throw, for an unaddressable key',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      // A throw fails this test with the thrown error; the contract is an
      // Err, so there is no separate failure branch to keep covered.
      final result = await adapter.compareAndSet(
        Uri.parse('https://example.com/unaddressable'),
        (current) => true,
        (current) => buildEntity(0),
      );
      harness.expectEqual(
        result.isErr,
        true,
        reason: 'an unaddressable key must answer an Err, got $result',
      );
    },
  );

  harness.test(
    'compareAndSet lets exactly one of many racing inserts win',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final entity = buildEntity(0);
      final key = adapter.descriptor.zfaPrincipalKeyOf(entity);

      final results = await Future.wait(<Future<Result<T?, AppFailure>>>[
        for (var attempt = 0; attempt < 8; attempt++)
          adapter.compareAndSet(
            key,
            (current) => current == null,
            (current) => entity,
          ),
      ]);

      final winners = results
          .where((result) => result.isOk && result.valueOrNull != null)
          .length;
      harness.expectEqual(
        winners,
        1,
        reason:
            'an atomic compareAndSet must let exactly one racing insert '
            'win',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        entity,
        reason: 'the winner is the one value stored',
      );
    },
  );

  harness.test(
    'compareAndSet lets exactly one of many racing replaces win',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      final before = buildEntity(0);
      final patch = buildPatch(before);
      final after = adapter.descriptor.applyPatch(before, patch);
      _value(harness, await adapter.upsert(before), 'upsert');
      final key = adapter.descriptor.zfaPrincipalKeyOf(before);

      final results = await Future.wait(<Future<Result<T?, AppFailure>>>[
        for (var attempt = 0; attempt < 8; attempt++)
          adapter.compareAndSet(
            key,
            (current) => current == before,
            (current) => after,
          ),
      ]);

      final winners = results
          .where((result) => result.isOk && result.valueOrNull != null)
          .length;
      harness.expectEqual(
        winners,
        1,
        reason:
            'an atomic compareAndSet must let exactly one racing replace '
            'win',
      );
      harness.expectEqual(
        _value(harness, await adapter.read(key), 'read'),
        after,
        reason: 'the winner is the one value stored',
      );
    },
  );
}
