import 'dart:io';

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/testing.dart';

import 'fixtures/data/datasources/store_listing_data_source.dart';
import 'fixtures/domain/entities/listing/listing.dart';
import 'fixtures/domain/entities/workout/workout.dart';

/// A store whose registry knows both fixture entity types, so a mutation of
/// one type can be observed from a watch scoped to the other.
ZfaStore newStore() {
  final registry = ZfaTypeRegistry()
    ..register(Listing.descriptor)
    ..register(Workout.descriptor);
  return ZfaStore(registry: registry);
}

Listing listing(
  String sellerId,
  String sku, {
  String title = 'title',
  double price = 1,
}) {
  return Listing.fromTrusted(
    sellerId: sellerId,
    sku: sku,
    title: title,
    price: price,
  );
}

ZfaSyncOutbox<Listing, Object> newOutbox() {
  return ZfaSyncOutbox<Listing, Object>(
    storage: InMemoryOutboxStorage(),
    codec: zfaDescriptorOutboxCodec<Listing, Object>(
      Listing.descriptor,
      patchFromWire: ListingPatch.fromWire,
      keyFromWire: (wire) => zfaDecodePrincipalKey(Listing.descriptor, wire),
    ),
  );
}

void main() {
  group('the emitted store-bound repository is generated output', () {
    final source = File(
      'test/repository/fixtures/data/datasources/store_listing_data_source.dart',
    ).readAsStringSync();
    final registration = File(
      'test/repository/fixtures/di/listing_registration.dart',
    ).readAsStringSync();

    test('it is a repository over the adapter contract, not a datasource', () {
      expect(source, contains('implements ListingRepository'));
      expect(source, contains('final ZfaStoreAdapter<Listing> adapter;'));
    });

    test('every read and write goes through the adapter by name', () {
      for (final probe in <String>[
        'adapter.read(',
        'adapter.upsert(',
        'adapter.patch(',
        'adapter.delete(',
      ]) {
        expect(source, contains(probe), reason: '$probe must be emitted');
      }
    });

    test('the registration binds the descriptor, the adapter and hydration', () {
      expect(
        registration,
        contains('container.registry.register(Listing.descriptor)'),
      );
      expect(registration, contains('SqliteStoreDataSource<Listing>('));
      expect(registration, contains('adapter.load()'));
    });
  });

  group('a composite principal key', () {
    test('is both declared fields, in declaration order', () {
      expect(
        Listing.descriptor.principalKeyFields.map((field) => field.name),
        <String>['sellerId', 'sku'],
      );
    });

    test('distinguishes the same seller with another sku and vice versa', () {
      final keys = <Object>{
        Listing.descriptor.zfaPrincipalKeyOf(listing('acme', 'a')),
        Listing.descriptor.zfaPrincipalKeyOf(listing('acme', 'b')),
        Listing.descriptor.zfaPrincipalKeyOf(listing('other', 'a')),
      };
      expect(keys, hasLength(3));
    });

    test('the wire form round-trips through the kernel decoder', () {
      final key = Listing.descriptor.zfaPrincipalKeyOf(listing('acme', 'sku-1'));
      final wire = zfaEncodePrincipalKey(Listing.descriptor, key);
      final decoded = zfaDecodePrincipalKey(Listing.descriptor, wire);
      expect(decoded.valueOrNull, key);
    });

    test('the store addresses one row for two equal key maps', () {
      final store = newStore();
      final entity = listing('acme', 'sku-1');
      store.upsert<Listing>(Listing.descriptor, entity);
      // A separately-built map: equal to the stored key, not the same object.
      final key = Listing.descriptor.zfaPrincipalKeyOf(listing('acme', 'sku-1'));
      expect(store.read<Listing>(Listing.descriptor, key), entity);
      expect(store.delete<Listing>(Listing.descriptor, key), isTrue);
      expect(store.read<Listing>(Listing.descriptor, key), isNull);
    });
  });

  group('ZfaStoreAdapter conformance', () {
    final harness = ZfaConformanceHarness(
      group: group,
      test: test,
      expectEqual: expect,
      fail: fail,
      addTearDown: addTearDown,
    );

    Listing buildEntity(int seed) {
      return listing('seller${seed % 3}', 'sku-$seed', price: seed.toDouble());
    }

    ZorphyPatch<Listing> buildPatch(Listing entity) {
      return ListingPatch(title: PatchValue.set('${entity.title}-patched'));
    }

    ZorphyFilter<Listing> buildFilter(Listing entity) {
      return ListingFields.sellerId.equals(entity.sellerId);
    }

    runStoreAdapterConformanceSuite<Listing>(
      harness: harness,
      createAdapter: () =>
          InMemoryStoreDataSource<Listing>(newStore(), Listing.descriptor),
      buildEntity: buildEntity,
      buildPatch: buildPatch,
      buildFilter: buildFilter,
    );

    group('FileWalStoreDataSource', () {
      late Directory dir;

      setUp(() async {
        dir = await Directory.systemTemp.createTemp('zuraffa-store-proof-');
      });

      tearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });

      test('persists every mutation and hydrates from its rows', () async {
        final store = newStore();
        final adapter = FileWalStoreDataSource<Listing>(
          store,
          Listing.descriptor,
          rows: FileWalRows(directoryPath: dir.path),
        );
        final first = buildEntity(0);
        final second = buildEntity(1);
        final key = Listing.descriptor.zfaPrincipalKeyOf(first);

        expect((await adapter.upsert(first)).valueOrNull, first);
        expect((await adapter.upsert(second)).valueOrNull, second);
        expect((await adapter.read(key)).valueOrNull, first);
        expect((await adapter.readAll()).valueOrNull, hasLength(2));

        final patch = buildPatch(first);
        final expected = Listing.descriptor.applyPatch(first, patch);
        expect((await adapter.patch(key, patch)).valueOrNull, expected);

        // A second adapter over the same rows hydrates the persisted state.
        final reopened = FileWalStoreDataSource<Listing>(
          newStore(),
          Listing.descriptor,
          rows: FileWalRows(directoryPath: dir.path),
        );
        final loaded = (await reopened.load()).valueOrNull!;
        expect(loaded, hasLength(2));
        expect(loaded.map((e) => e.sku), containsAll(<String>['sku-0', 'sku-1']));

        expect((await adapter.delete(key)).valueOrNull, isTrue);
        expect((await adapter.read(key)).valueOrNull, isNull);
        await adapter.dispose();
        await reopened.dispose();
      });
    });
  });

  group('the store-bound repository', () {
    late ZfaStore store;
    late InMemoryStoreDataSource<Listing> adapter;
    late ZfaSyncOutbox<Listing, Object> outbox;
    late StoreListingDataSource repository;

    setUp(() {
      store = newStore();
      adapter = InMemoryStoreDataSource<Listing>(store, Listing.descriptor);
      outbox = newOutbox();
      repository = StoreListingDataSource(adapter, outbox: outbox);
    });

    tearDown(() async {
      await repository.dispose();
      await adapter.dispose();
    });

    test('a missing key is a typed notFound, not a throw', () async {
      final result = await repository.getById('nobody', ZfaContext.root());
      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'store.missing');
    });

    test('a save lands in the store', () async {
      final entity = listing('acme', 'sku-1');
      final saved = await repository.save(entity, ZfaContext.root());
      expect(saved.valueOrNull, entity);
      expect(
        store.read<Listing>(
          Listing.descriptor,
          Listing.descriptor.zfaPrincipalKeyOf(entity),
        ),
        entity,
      );
    });

    test('a save of an existing entity enqueues its delta', () async {
      final before = listing('acme', 'sku-1');
      await repository.save(before, ZfaContext.root());
      expect(await outbox.pendingCount, 0);

      final after = listing('acme', 'sku-1', title: 'renamed');
      await repository.save(after, ZfaContext.root());
      expect(await outbox.pendingCount, 1);
    });

    test('a patch on a missing key is a typed failure and enqueues nothing', () async {
      final patched = await repository.patch(
        'missing',
        ListingPatch(price: PatchValue.set(9.5)),
        ZfaContext.root(),
      );
      expect(patched.errorOrNull?.code, 'store.missing');
      expect(await outbox.pendingCount, 0);
    });

    test('watch emits the snapshot on listen and again after a write', () async {
      final query = adapter.query();
      final emissions = <Result<List<Listing>, AppFailure>>[];
      final subscription = repository
          .watch(query, ZfaContext.root())
          .listen(emissions.add);
      await pumpEventQueue();
      expect(emissions, hasLength(1));

      await repository.save(listing('acme', 'sku-1'), ZfaContext.root());
      await pumpEventQueue();
      expect(emissions.length, greaterThan(1));
      expect(emissions.last.valueOrNull, hasLength(1));

      await subscription.cancel();
    });
  });

  group('a store batch is one notification (the applyRefreshBatch seam)', () {
    test('500 upserts bump the revision once and dispatch once', () {
      final store = newStore();
      var notified = 0;
      final remove = store.onChange(() => notified++);
      final before = store.revision;

      final mutation = store.batch((batch) {
        for (var i = 0; i < 500; i++) {
          batch.upsert<Listing>(
            Listing.descriptor,
            listing('acme', 'sku-$i', price: i.toDouble()),
          );
        }
      });

      expect(mutation.applied, 500);
      expect(store.revision, before + 1);
      expect(notified, 1, reason: 'one dispatch for the whole batch');
      expect(store.readAll<Listing>(Listing.descriptor), hasLength(500));
      remove();
    });
  });

  group('the store is scoped per type (the seam a repository watch binds to)', () {
    test('a Listing query does not recompute on an Offer write', () async {
      final store = newStore();
      store.upsert<Listing>(Listing.descriptor, listing('acme', 'sku-1'));
      final watch = store.watchQuery<Listing>(
        store.query<Listing>(Listing.descriptor),
      );
      final before = watch.value;
      expect(before, hasLength(1));

      store.upsert<Workout>(Workout.descriptor, const Workout.fromTrusted(id: 'w1'));
      await pumpEventQueue();
      expect(
        identical(watch.value, before),
        isTrue,
        reason: 'a mutation of another entity type must not recompute',
      );

      store.upsert<Listing>(Listing.descriptor, listing('acme', 'sku-2'));
      await pumpEventQueue();
      expect(watch.value, hasLength(2));
      watch.dispose();
    });
  });
}
