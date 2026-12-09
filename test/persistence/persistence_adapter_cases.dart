// The shared behaviour contract of the emitted `ZfaStoreAdapter<T>` data
// sources (ZFA-003, issue #2327).
//
// `in_memory_store_datasource.dart` and the three durable adapters
// (`hive_`, `sqlite_`, `file_wal_store_datasource.dart`) are one contract with
// two halves: every adapter answers the `ZfaStoreAdapter` operations through
// the store, and the durable half additionally mirrors every mutation into its
// `PersistentStoreRows` driver and hydrates back through `load`. Each adapter
// has its own `*_test.dart` that runs these cases against its own class, so a
// mutant in any one of the four files has a paired test naming it.

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import 'fixtures/persistence_fixture.dart';

/// The emitted surface every persistence adapter shares: the
/// `ZfaStoreAdapter` operations, the typed query over the same store, the
/// reactive `watch` stream and `dispose`.
///
/// The four adapters are separate final classes with no common supertype beyond
/// `ZfaStoreAdapter`, so the runner is generic over the concrete class and each
/// test file hands in the accessors for the members it declares.
/// Builds the adapter under test over [store], [descriptor] and [rows].
typedef AdapterBuilder<A extends Object> =
    A Function(
      ZfaStore store,
      ZorphyEntityDescriptor<Product> descriptor,
      PersistentStoreRows rows,
    );

/// Runs the adapter contract for one emitted data source.
///
/// [durable] selects the rows-mirroring half: a durable adapter persists every
/// upsert/patch, erases on delete and hydrates through `load`; the in-memory
/// adapter owns no rows driver and none of that applies.
void runAdapterContract<A extends Object>({
  required AdapterBuilder<A> build,
  required ZfaStoreAdapter<Product> Function(A adapter) calls,
  required ZfaQuery<Product> Function(A adapter, {ZorphyFilter<Product>? where})
  query,
  required Stream<List<Product>> Function(
    A adapter, {
    ZorphyFilter<Product>? where,
  })
  watch,
  required Future<void> Function(A adapter) dispose,
  required bool durable,
  Future<Result<List<Product>, AppFailure>> Function(A adapter)? load,
}) {
  late ZfaStore store;
  late FakePersistentRows rows;
  late A built;
  late ZfaStoreAdapter<Product> adapter;

  /// Disposes [value] when the test ends, even if an assertion fails first.
  void track(A value) {
    addTearDown(() => dispose(value));
  }

  setUp(() {
    store = newStore();
    rows = FakePersistentRows();
    built = build(store, Product.descriptor, rows);
    adapter = calls(built);
    track(built);
  });

  group('descriptor', () {
    test('is the injected descriptor', () {
      expect(identical(adapter.descriptor, Product.descriptor), isTrue);
      expect(adapter.descriptor.typeName, 'Product');
      expect(adapter.descriptor.schemaVersion, 2);
    });
  });

  group('read', () {
    test('answers Ok(null) for an empty store', () async {
      final result = await adapter.read('nope');
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, isNull);
    });

    test('answers the stored entity', () async {
      final entity = product('p1', name: 'widget', price: 3.25);
      await adapter.upsert(entity);

      final result = await adapter.read('p1');
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, entity);
    });
  });

  group('readAll', () {
    test('answers an empty list for an empty store', () async {
      final result = await adapter.readAll();
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, isEmpty);
    });

    test('answers an unmodifiable snapshot of every entity', () async {
      await adapter.upsert(product('p1'));
      await adapter.upsert(product('p2'));

      final result = await adapter.readAll();
      expect(
        result.valueOrNull!.map((entity) => entity.id).toList()..sort(),
        <String>['p1', 'p2'],
      );
      expect(
        () => result.valueOrNull!.add(product('p3')),
        throwsUnsupportedError,
      );
    });
  });

  group('decode', () {
    test('decodes a current-version wire map', () async {
      final result = await adapter.decode(currentWire('p1', name: 'fresh'));
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, product('p1', name: 'fresh', price: 9.99));
    });

    test('upcasts a v1 payload through migrateWire before fromWire', () async {
      final descriptor = FaultyProductDescriptor.recording();
      final decoding = calls(build(store, descriptor, rows));

      final result = await decoding.decode(
        v1Wire('p1', title: 'legacy widget', priceCents: 250),
      );

      expect(result.isOk, isTrue);
      expect(result.valueOrNull!.id, 'p1');
      expect(result.valueOrNull!.name, 'legacy widget');
      expect(result.valueOrNull!.price, 2.5);
      // fromWire receives the already-migrated, version-stamped map, so this
      // pins ZfaStore.decode's migration rather than Product.fromWire's own.
      final seen = descriptor.fromWireInputs.single;
      expect(seen['schemaVersion'], 2);
      expect(seen['name'], 'legacy widget');
      expect(seen['price'], 2.5);
      expect(seen.containsKey('title'), isFalse);
      expect(seen.containsKey('priceCents'), isFalse);
    });

    test('strict wire mode accepts a migrated payload and rejects an extra '
        'key', () {
      final legacy = v1Wire('p1', title: 'legacy widget', priceCents: 250);

      expect(
        Product.fromWire(legacy, mode: ZorphyWireMode.strict).isOk,
        isTrue,
      );
      expect(
        Product.fromWire(<String, Object?>{
          ...legacy,
          'legacyExtra': 'x',
        }, mode: ZorphyWireMode.strict).isOk,
        isFalse,
      );
      // The adapter path stays tolerant until the generated descriptor selects
      // strict mode (arrrrny/zuraffa#2386).
    });

    test('answers a typed boundary failure for a malformed payload', () async {
      final result = await adapter.decode(<String, Object?>{
        'schemaVersion': 2,
        'id': 'p1',
        'price': 'not-a-number',
      });

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.message, 'decode failed for Product');
    });

    test(
      'answers a typed boundary failure for an unsupported version',
      () async {
        final result = await adapter.decode(<String, Object?>{
          'schemaVersion': 99,
          'id': 'p1',
          'name': 'from-the-future',
          'price': 1.0,
        });

        expect(result.isErr, isTrue);
        expect(result.errorOrNull!.message, 'decode failed for Product');
      },
    );
  });

  group('upsert', () {
    test('stores the entity and answers it', () async {
      final entity = product('p1');

      final result = await adapter.upsert(entity);
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, entity);
      expect((await adapter.readAll()).valueOrNull, <Product>[entity]);
    });

    test('replaces an entity stored under the same key', () async {
      await adapter.upsert(product('p1', name: 'before'));
      await adapter.upsert(product('p1', name: 'after'));

      final all = (await adapter.readAll()).valueOrNull!;
      expect(all.length, 1);
      expect(all.single.name, 'after');
    });

    test('answers a typed storage failure when the store rejects it', () async {
      final faulty = build(
        store,
        FaultyProductDescriptor.principalKeyOf(StateError('no key')),
        rows,
      );

      final result = await calls(faulty).upsert(product('p1'));
      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'store.upsert.unsupported');
      expect(result.errorOrNull!.message, 'upsert failed: Bad state: no key');
    });

    if (durable) {
      test('persists the wire map under the principal key', () async {
        final entity = product('p1', name: 'persisted', price: 4.5);
        await adapter.upsert(entity);

        expect(rows.puts.length, 1);
        final (collection, key, row) = rows.puts.single;
        expect(collection, 'Product');
        expect(key, 'p1');
        expect(row, entity.toWire());
      });

      test('answers a storage failure and keeps the store write when the '
          'driver rejects the row', () async {
        rows.throwOnPut = StateError('disk full');

        final result = await adapter.upsert(product('p1'));
        expect(result.isErr, isTrue);
        expect(result.errorOrNull!.code, 'store.upsert.unsupported');
        expect(
          result.errorOrNull!.message,
          'upsert failed: Bad state: disk full',
        );
        expect((await adapter.read('p1')).valueOrNull, isNotNull);
      });
    } else {
      test('owns no rows driver', () {
        expect(rows.puts, isEmpty);
      });
    }
  });

  group('patch', () {
    test('applies the patch and answers the patched entity', () async {
      final before = product('p1', name: 'before', price: 1);
      await adapter.upsert(before);

      final patch = ProductPatch.diff(
        before,
        product('p1', name: 'after', price: 2),
      );
      final result = await adapter.patch('p1', patch);

      expect(result.isOk, isTrue);
      expect(result.valueOrNull!.name, 'after');
      expect((await adapter.read('p1')).valueOrNull!.price, 2);
    });

    test('answers store.missing for a key the store does not hold', () async {
      final patch = ProductPatch.diff(product('p1'), product('p1'));

      final result = await adapter.patch('absent', patch);
      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'store.missing');
      expect(
        result.errorOrNull!.message,
        'No Product is stored under "absent"',
      );
    });

    test('answers a typed storage failure when the patch is refused', () async {
      final faulty = build(
        store,
        FaultyProductDescriptor.applyPatch(StateError('bad patch')),
        rows,
      );
      await calls(faulty).upsert(product('p1'));

      final result = await calls(faulty).patch(
        'p1',
        ProductPatch.diff(product('p1'), product('p1', name: 'next')),
      );
      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'store.patch.invalid');
      expect(result.errorOrNull!.message, 'patch failed: Bad state: bad patch');
    });

    if (durable) {
      test('persists the patched wire map', () async {
        final before = product('p1', name: 'before');
        await adapter.upsert(before);
        await adapter.patch(
          'p1',
          ProductPatch.diff(before, product('p1', name: 'after')),
        );

        expect(rows.puts.length, 2);
        expect(rows.puts.last.$2, 'p1');
        expect(rows.puts.last.$3['name'], 'after');
      });

      test('answers a storage failure when the driver rejects the patch '
          'write', () async {
        final before = product('p1', name: 'before');
        await adapter.upsert(before);
        rows.throwOnPut = StateError('read only');

        final result = await adapter.patch(
          'p1',
          ProductPatch.diff(before, product('p1', name: 'after')),
        );

        expect(result.isErr, isTrue);
        expect(result.errorOrNull!.code, 'store.patch.failed');
        expect(
          result.errorOrNull!.message,
          'patch failed: Bad state: read only',
        );
      });
    }
  });

  group('delete', () {
    test('removes the entity and answers true', () async {
      await adapter.upsert(product('p1'));

      final result = await adapter.delete('p1');
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, isTrue);
      expect((await adapter.readAll()).valueOrNull, isEmpty);
    });

    test('answers false for a key that is not stored', () async {
      final result = await adapter.delete('absent');
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, isFalse);
    });

    test('answers a typed storage failure when the store rejects the '
        'delete', () async {
      final faulty = build(store, FaultyProductDescriptor.typeName(), rows);

      final result = await calls(faulty).delete('p1');
      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'store.delete.failed');
      expect(
        result.errorOrNull!.message,
        'delete failed: Bad state: faulty descriptor',
      );
    });

    if (durable) {
      test('erases the persisted row by principal key', () async {
        await adapter.upsert(product('p1'));
        await adapter.delete('p1');

        expect(rows.erases, <(String, Object)>[('Product', 'p1')]);
        expect(rows.row('Product', 'p1'), isNull);
      });

      test(
        'answers a storage failure when the driver rejects the erase',
        () async {
          await adapter.upsert(product('p1'));
          rows.throwOnErase = StateError('locked');

          final result = await adapter.delete('p1');
          expect(result.isErr, isTrue);
          expect(result.errorOrNull!.code, 'store.delete.failed');
          expect(
            result.errorOrNull!.message,
            'delete failed: Bad state: locked',
          );
        },
      );
    }
  });

  group('query', () {
    test('answers every entity when no predicate is given', () async {
      await adapter.upsert(product('p1'));
      await adapter.upsert(product('p2'));

      expect(
        query(built).all().map((entity) => entity.id).toList()..sort(),
        <String>['p1', 'p2'],
      );
    });

    test(
      'translates the predicate through the generated field descriptors',
      () async {
        await adapter.upsert(product('p1', name: 'alpha'));
        await adapter.upsert(product('p2', name: 'beta'));

        final matched = query(
          built,
          where: ProductFields.name.equals('beta'),
        ).all();
        expect(matched.map((entity) => entity.id), <String>['p2']);
      },
    );

    test('answers nothing when the predicate matches nothing', () async {
      await adapter.upsert(product('p1', price: 10));

      expect(
        query(built, where: ProductFields.price.lessThan(5)).all(),
        isEmpty,
      );
    });
  });

  group('watch', () {
    test('emits the current snapshot on listen', () async {
      await adapter.upsert(product('p1'));

      final emissions = await watch(built).take(1).toList();
      expect(emissions.single.map((entity) => entity.id), <String>['p1']);
    });

    test('re-emits the snapshot after every mutation', () async {
      final emissions = <List<Product>>[];
      final subscription = watch(built).listen(emissions.add);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      expect(emissions.single, isEmpty);

      await adapter.upsert(product('p1'));
      await Future<void>.delayed(Duration.zero);
      expect(emissions.last.map((entity) => entity.id), <String>['p1']);

      await adapter.upsert(product('p2'));
      await Future<void>.delayed(Duration.zero);
      expect(
        emissions.last.map((entity) => entity.id).toList()..sort(),
        <String>['p1', 'p2'],
      );

      final p1 = (await adapter.read('p1')).valueOrNull!;
      await adapter.patch(
        'p1',
        ProductPatch.diff(p1, product('p1', name: 'patched')),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        emissions.last.firstWhere((entity) => entity.id == 'p1').name,
        'patched',
      );

      await adapter.delete('p1');
      await Future<void>.delayed(Duration.zero);
      expect(emissions.last.map((entity) => entity.id), <String>['p2']);

      await subscription.cancel();
    });

    test('honours the predicate on every emission', () async {
      await adapter.upsert(product('p0', name: 'dropped'));

      final emissions = <List<Product>>[];
      final subscription = watch(
        built,
        where: ProductFields.name.equals('kept'),
      ).listen(emissions.add);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      // The initial snapshot is filtered too, not only post-mutation emissions.
      expect(emissions.single, isEmpty);

      await adapter.upsert(product('p1', name: 'kept'));
      await Future<void>.delayed(Duration.zero);
      expect(emissions.last.map((entity) => entity.id), <String>['p1']);

      await adapter.upsert(product('p2', name: 'dropped'));
      await Future<void>.delayed(Duration.zero);
      expect(emissions.last.map((entity) => entity.id), <String>['p1']);
      await subscription.cancel();
    });

    test('stops emitting once the subscription is cancelled', () async {
      final emissions = <List<Product>>[];
      final subscription = watch(built).listen(emissions.add);
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);
      await subscription.cancel();
      final delivered = emissions.length;

      await adapter.upsert(product('p1'));
      await Future<void>.delayed(Duration.zero);

      expect(emissions.length, delivered);
    });
  });

  group('dispose', () {
    test('closes the mutation stream of an open watcher', () async {
      var closed = false;
      final subscription = watch(built).listen(
        (_) {},
        onDone: () {
          closed = true;
        },
      );
      addTearDown(subscription.cancel);
      await Future<void>.delayed(Duration.zero);

      await dispose(built);
      await Future<void>.delayed(Duration.zero);

      expect(closed, isTrue);
      await subscription.cancel();
    });

    test('leaves a disposed adapter writable but unwatched', () async {
      await dispose(built);

      final result = await adapter.upsert(product('p1'));
      expect(result.isOk, isTrue);
      expect((await adapter.read('p1')).valueOrNull, product('p1'));
    });
  });

  if (durable) {
    group('load', () {
      test('hydrates the store from the persisted rows', () async {
        rows = FakePersistentRows(
          seed: <String, Map<String, Map<String, Object?>>>{
            'Product': <String, Map<String, Object?>>{
              'p1': product('p1', name: 'hydrated', price: 7).toWire(),
              'p2': product('p2').toWire(),
            },
          },
        );
        built = build(store, Product.descriptor, rows);
        adapter = calls(built);
        track(built);

        final result = await load!(built);

        expect(result.isOk, isTrue);
        expect(
          result.valueOrNull!.map((entity) => entity.id).toList()..sort(),
          <String>['p1', 'p2'],
        );
        expect(rows.reads, <String>['Product']);
        expect((await adapter.read('p1')).valueOrNull!.name, 'hydrated');
        expect(
          query(built).all().map((entity) => entity.id).toList()..sort(),
          <String>['p1', 'p2'],
        );
      });

      test('drops store rows the persisted rows no longer hold', () async {
        rows = FakePersistentRows(
          seed: <String, Map<String, Map<String, Object?>>>{
            'Product': <String, Map<String, Object?>>{
              'kept': product('kept').toWire(),
            },
          },
        );
        built = build(store, Product.descriptor, rows);
        adapter = calls(built);
        track(built);
        // Seeded straight into the store: an adapter upsert would also persist
        // the row, and then it would be loaded back.
        store.upsert(Product.descriptor, product('stale'));
        expect((await adapter.read('stale')).valueOrNull, isNotNull);

        final result = await load!(built);
        expect(result.isOk, isTrue);
        expect((await adapter.read('stale')).valueOrNull, isNull);
        expect((await adapter.read('kept')).valueOrNull, isNotNull);
      });

      test('answers an empty list when nothing is persisted', () async {
        store.upsert(Product.descriptor, product('stale'));

        final result = await load!(built);
        expect(result.isOk, isTrue);
        expect(result.valueOrNull, isEmpty);
        expect((await adapter.readAll()).valueOrNull, isEmpty);
      });

      test(
        'answers a typed storage failure when the driver cannot be read',
        () async {
          rows.throwOnRows = StateError('segment unreadable');

          final result = await load!(built);
          expect(result.isErr, isTrue);
          expect(result.errorOrNull!.code, 'store.load.failed');
          expect(
            result.errorOrNull!.message,
            'load failed: Bad state: segment unreadable',
          );
        },
      );

      test('answers the decode failure of the first unreadable row', () async {
        store.upsert(Product.descriptor, product('kept'));
        rows = FakePersistentRows(
          seed: <String, Map<String, Map<String, Object?>>>{
            'Product': <String, Map<String, Object?>>{
              // A decodable row AHEAD of the broken one, so a load that
              // mirrored each row as it decoded would persist it before
              // failing.
              'ok': product('ok').toWire(),
              'broken': <String, Object?>{'schemaVersion': 2, 'id': 'broken'},
            },
          },
        );
        built = build(store, Product.descriptor, rows);
        adapter = calls(built);
        track(built);

        final before = <String, Map<String, Object?>>{
          for (final entity in (await adapter.readAll()).valueOrNull!)
            entity.id: entity.toWire(),
        };

        final result = await load!(built);
        expect(result.isErr, isTrue);
        expect(result.errorOrNull!.message, 'decode failed for Product');
        // load() decodes every row before mirroring any, so a corrupt segment
        // must leave the store byte-identical: no partial hydration of the
        // valid row ahead of it, and no eviction of what was already stored.
        final after = <String, Map<String, Object?>>{
          for (final entity in (await adapter.readAll()).valueOrNull!)
            entity.id: entity.toWire(),
        };
        expect(after, before);
        expect(after.keys, contains('kept'));
      });

      test('re-emits through the watcher once the rows are hydrated', () async {
        rows = FakePersistentRows(
          seed: <String, Map<String, Map<String, Object?>>>{
            'Product': <String, Map<String, Object?>>{
              'p1': product('p1').toWire(),
            },
          },
        );
        built = build(store, Product.descriptor, rows);
        adapter = calls(built);
        track(built);
        final emissions = <List<Product>>[];
        final subscription = watch(built).listen(emissions.add);
        addTearDown(subscription.cancel);
        await Future<void>.delayed(Duration.zero);

        await load!(built);
        await Future<void>.delayed(Duration.zero);

        expect(emissions.last.map((entity) => entity.id), <String>['p1']);
        await subscription.cancel();
      });
    });
  }
}
