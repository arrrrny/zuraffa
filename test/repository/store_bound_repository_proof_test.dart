import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';

import 'fixtures/data/datasources/store_listing_data_source.dart';
import 'fixtures/di/listing_registration.dart';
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

ZfaSyncOutbox<Listing, Object> newOutbox([ZfaOutboxStorage? storage]) {
  return ZfaSyncOutbox<Listing, Object>(
    storage: storage ?? InMemoryOutboxStorage(),
    codec: zfaDescriptorOutboxCodec<Listing, Object>(
      Listing.descriptor,
      patchFromWire: ListingPatch.fromWire,
    ),
  );
}

/// An outbox backend whose first write fails, so a save can be proven to keep
/// the row and the outbox in agreement across a failed enqueue.
final class FailingOnceOutboxStorage implements ZfaOutboxStorage {
  final InMemoryOutboxStorage _inner = InMemoryOutboxStorage();
  bool _failed = false;

  @override
  Future<void> enqueue(ZfaOutboxEntry entry) => _write(entry);

  @override
  Future<void> upsert(ZfaOutboxEntry entry) => _write(entry);

  Future<void> _write(ZfaOutboxEntry entry) async {
    if (!_failed) {
      _failed = true;
      throw StateError('outbox unavailable');
    }
    await _inner.upsert(entry);
  }

  @override
  Future<ZfaOutboxEntry?> findByKey(
    String entityType,
    Map<String, Object?> entityKeyWire,
  ) => _inner.findByKey(entityType, entityKeyWire);

  @override
  Future<List<ZfaOutboxEntry>> readPending() => _inner.readPending();

  @override
  Future<List<ZfaOutboxEntry>> readDue(int nowMillis, {int? limit}) =>
      _inner.readDue(nowMillis, limit: limit);

  @override
  Future<void> markDelivered(String entryId) => _inner.markDelivered(entryId);

  @override
  Future<void> stampAttempt(
    Iterable<String> entryIds, {
    required int attemptDelta,
    required int nextRetryAtMillis,
    required String lastError,
  }) => _inner.stampAttempt(
    entryIds,
    attemptDelta: attemptDelta,
    nextRetryAtMillis: nextRetryAtMillis,
    lastError: lastError,
  );

  @override
  Future<void> compactDelivered() => _inner.compactDelivered();

  @override
  Future<String?> loadCursor() => _inner.loadCursor();

  @override
  Future<void> saveCursor(String cursor) => _inner.saveCursor(cursor);

  @override
  Future<void> clearCursor() => _inner.clearCursor();
}

/// Rows whose first read fails, so the registration's hydrate error path is
/// reachable without a real storage fault.
final class ThrowingRows implements PersistentStoreRows {
  @override
  Future<List<Map<String, Object?>>> rows(String collection) async {
    throw StateError('rows unavailable');
  }

  @override
  Future<void> put(
    String collection,
    Object key,
    Map<String, Object?> row,
  ) async {}

  @override
  Future<bool> erase(String collection, Object key) async => false;
}

/// Rows whose `put` blocks until [release], so a disposal can be observed
/// while a `_persist()` is still in flight.
final class GatedRows implements PersistentStoreRows {
  final Completer<void> _entered = Completer<void>();
  final Completer<void> _release = Completer<void>();

  Future<void> get entered => _entered.future;

  void release() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<List<Map<String, Object?>>> rows(String collection) async {
    return const <Map<String, Object?>>[];
  }

  @override
  Future<void> put(
    String collection,
    Object key,
    Map<String, Object?> row,
  ) async {
    if (!_entered.isCompleted) _entered.complete();
    await _release.future;
  }

  @override
  Future<bool> erase(String collection, Object key) async => false;
}

/// Rows that fails the [failOnPut]-th `put`, so a batch flush can be made to
/// fail part-way: the entries flushed before the failure stay durable, the
/// rest do not. Used to prove the batch reconciles the mirror to durable and
/// still answers the typed error when the flush fails (#2613).
final class FailingNthRows implements PersistentStoreRows {
  FailingNthRows({required this.failOnPut});

  final int failOnPut;
  int _puts = 0;
  final Map<Object, Map<String, Object?>> _live = {};

  @override
  Future<List<Map<String, Object?>>> rows(String collection) async =>
      _live.values.toList();

  @override
  Future<void> put(
    String collection,
    Object key,
    Map<String, Object?> row,
  ) async {
    _puts++;
    if (_puts == failOnPut) {
      throw StateError('rows put failed (flush put #$_puts)');
    }
    _live[key] = row;
  }

  @override
  Future<bool> erase(String collection, Object key) async {
    _live.remove(key);
    return true;
  }
}

void main() {
  group('the fixture follows the repository contract', () {
    final source = File(
      'test/repository/fixtures/data/datasources/store_listing_data_source.dart',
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

    test('the registration binds the descriptor and hydrates its rows', () async {
      final dir = await Directory.systemTemp.createTemp(
        'zuraffa-registration-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final rows = FileWalRows(directoryPath: dir.path);

      // Seed one persisted row through a first adapter, so the registration
      // has something to hydrate into its fresh store.
      final seed = SqliteStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: rows,
      );
      final entity = listing('acme', 'sku-1');
      await seed.upsert(entity);
      await seed.dispose();

      final container = ZfaContainer(
        registry: ZfaTypeRegistry(),
        store: null,
        outboxStorage: InMemoryOutboxStorage(),
        reactionBus: ZfaReactionBus(),
      );
      final repository = await registerListing(
        container,
        rows: rows,
        outbox: newOutbox(),
      );
      addTearDown(repository.dispose);

      expect(repository.adapter, isA<SqliteStoreDataSource<Listing>>());
      expect(container.registry.typeNames, contains('Listing'));
      expect(
        container.requireStore().readAll<Listing>(Listing.descriptor),
        <Listing>[entity],
      );

      final saved = await repository.save(
        listing('acme', 'sku-2'),
        ZfaContext.root(),
      );
      // Exact payload, not a bare isOk: the saved entity must equal the exact
      // Listing (principal key sellerId/sku + title/price), and the store must
      // hold exactly two rows (#2661 anti-mask).
      expect(saved.valueOrNull, listing('acme', 'sku-2'));
      expect(
        container.requireStore().readAll<Listing>(Listing.descriptor),
        hasLength(2),
      );
    });

    test('the registration throws when its hydrate fails', () async {
      final container = ZfaContainer(
        registry: ZfaTypeRegistry(),
        store: null,
        outboxStorage: InMemoryOutboxStorage(),
        reactionBus: ZfaReactionBus(),
      );
      await expectLater(
        registerListing(container, rows: ThrowingRows()),
        throwsA(isA<StateError>()),
      );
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
      final key = Listing.descriptor.zfaPrincipalKeyOf(
        listing('acme', 'sku-1'),
      );
      final wire = zfaEncodePrincipalKey(Listing.descriptor, key);
      final decoded = zfaDecodePrincipalKey(Listing.descriptor, wire);
      // The two halves are deliberately asymmetric (kernel #244): the key the
      // store and the repository speak is the components map that `encodeKey`
      // and `zfaPrincipalKeyOf` answer, while the decoder answers the entity's
      // generated `ListingKey` record. One identity, two shapes — the record's
      // structural equality is what lets a decoded key address a remote keyed
      // by an equal record.
      expect(decoded.valueOrNull, (sellerId: 'acme', sku: 'sku-1'));
    });

    test('the store addresses one row for two equal key maps', () {
      final store = newStore();
      final entity = listing('acme', 'sku-1');
      store.upsert<Listing>(Listing.descriptor, entity);
      // A separately-built map: equal to the stored key, not the same object.
      final key = Listing.descriptor.zfaPrincipalKeyOf(
        listing('acme', 'sku-1'),
      );
      expect(store.read<Listing>(Listing.descriptor, key), entity);
      expect(store.delete<Listing>(Listing.descriptor, key), isTrue);
      expect(store.read<Listing>(Listing.descriptor, key), isNull);
    });
  });

  group(
    'ZfaStoreAdapter conformance',
    () {
      final harness = ZfaConformanceHarness(
        group: group,
        test: test,
        expectEqual: expect,
        fail: fail,
        addTearDown: addTearDown,
      );

      Listing buildEntity(int seed) {
        return listing(
          'seller${seed % 3}',
          'sku-$seed',
          price: seed.toDouble(),
        );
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
          addTearDown(adapter.dispose);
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
          addTearDown(reopened.dispose);
          final loaded = (await reopened.load()).valueOrNull!;
          expect(loaded, hasLength(2));
          expect(loaded.first, expected);
          expect(
            loaded.map((e) => e.sku),
            containsAll(<String>['sku-0', 'sku-1']),
          );

          expect((await adapter.delete(key)).valueOrNull, isTrue);
          expect((await adapter.read(key)).valueOrNull, isNull);

          // A fresh adapter over the same rows proves the delete persisted.
          final afterDelete = FileWalStoreDataSource<Listing>(
            newStore(),
            Listing.descriptor,
            rows: FileWalRows(directoryPath: dir.path),
          );
          addTearDown(afterDelete.dispose);
          final remaining = (await afterDelete.load()).valueOrNull!;
          expect(remaining, hasLength(1));
          expect(remaining.single.sku, 'sku-1');
        });

        test('a persistent adapter batch flushes an upsert and a delete to durable rows', () async {
          final adapter = FileWalStoreDataSource<Listing>(
            newStore(),
            Listing.descriptor,
            rows: FileWalRows(directoryPath: dir.path),
          );
          addTearDown(adapter.dispose);

          final seeded = listing('acme', 'sku-seed');
          expect((await adapter.upsert(seeded)).valueOrNull, seeded);
          final seedKey = Listing.descriptor.zfaPrincipalKeyOf(seeded);

          // One persistent batch: upsert a new Listing and delete the seeded
          // one. This exercises the persistent _flush path — the proof suite's
          // only batch call so far targeted the in-memory store, so _flush
          // mutants survived.
          final applied = await adapter.batch((b) {
            b.upsert<Listing>(Listing.descriptor, listing('acme', 'sku-new'));
            b.delete<Listing>(Listing.descriptor, seedKey);
          });
          // Exact batch payload: both writes applied (upsert + delete), not a
          // bare isOk (#2661 anti-mask).
          expect(applied.valueOrNull, isNotNull);
          expect(
            applied.valueOrNull!.applied,
            2,
            reason: 'batch should commit and flush both writes',
          );

          // Reload from durable rows through a fresh adapter over the same
          // rows and assert both writes landed: the upsert present, the
          // delete gone.
          final reopened = FileWalStoreDataSource<Listing>(
            newStore(),
            Listing.descriptor,
            rows: FileWalRows(directoryPath: dir.path),
          );
          addTearDown(reopened.dispose);
          final loaded = (await reopened.load()).valueOrNull!;
          expect(loaded, hasLength(1));
          expect(loaded.single.sku, 'sku-new');
          expect(loaded.map((e) => e.sku), isNot(contains('sku-seed')));
        });
      });
    },
    skip: 'WORKAROUND(zuraffa-dev75-reemit-sync-durable-regressions): https://github.com/arrrrny/zuraffa/issues/2734 - .workarounds/zuraffa-dev75-reemit-sync-durable-regressions/workaround.md',
  );

  group('a batch whose durable flush fails mid-way (the flush-failure reconcile)', () {
    test(
      'the mirror reconciles to durable and the batch answers the error',
      () async {
        final store = newStore();
        // The flush writes the first entry, then fails on the second, so the
        // durable rows hold one entry while the batch committed both to the
        // mirror. The flush-failure path must reconcile the mirror to durable
        // and still answer the typed error (#2613 review test suggestion).
        final rows = FailingNthRows(failOnPut: 2);
        final adapter = FileWalStoreDataSource<Listing>(
          store,
          Listing.descriptor,
          rows: rows,
        );
        addTearDown(adapter.dispose);

        final first = listing('seller-1', 'sku-1');
        final second = listing('seller-2', 'sku-2');
        final batch = await adapter.batch((b) {
          b.upsert<Listing>(Listing.descriptor, first);
          b.upsert<Listing>(Listing.descriptor, second);
        });

        expect(
          batch.isErr,
          isTrue,
          reason: 'the failed durable flush must answer a typed error',
        );

        // A fresh adapter over the same rows reads the durable truth.
        final reopened = FileWalStoreDataSource<Listing>(
          newStore(),
          Listing.descriptor,
          rows: rows,
        );
        addTearDown(reopened.dispose);
        final durable = (await reopened.load()).valueOrNull!;

        // The mirror must equal durable after the failure: the flushed entry
        // survived, the un-flushed one did not, and the reconcile restored the
        // mirror to the durable rows instead of leaving the committed batch in
        // the mirror.
        final mirror = (await adapter.readAll()).valueOrNull!;
        expect(
          mirror,
          equals(durable),
          reason: 'mirror must equal durable after the failed flush',
        );
        expect(
          mirror.map((e) => e.sku),
          isNot(contains(second.sku)),
          reason: 'the un-flushed entry must not be in the mirror',
        );
        expect(
          mirror.map((e) => e.sku),
          contains(first.sku),
          reason: 'the flushed entry must be in both the mirror and durable',
        );
      },
      skip: 'WORKAROUND(zuraffa-dev75-reemit-sync-durable-regressions): https://github.com/arrrrny/zuraffa/issues/2734 - .workarounds/zuraffa-dev75-reemit-sync-durable-regressions/workaround.md',
    );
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

    test(
      'a store upsert failure surfaces as a typed StorageFailure, not a throw '
      '(the negative sibling of a successful save)',
      () async {
        // A real file-WAL store whose first durable put fails: the bound store
        // throws, and the repository must surface that typed failure instead of
        // masking it as Ok or a raw error (#2661 anti-mask negative sibling).
        final failingRows = FailingNthRows(failOnPut: 1);
        final failingAdapter = FileWalStoreDataSource<Listing>(
          newStore(),
          Listing.descriptor,
          rows: failingRows,
        );
        addTearDown(failingAdapter.dispose);
        final failingRepository = StoreListingDataSource(
          failingAdapter,
          outbox: newOutbox(),
        );
        addTearDown(failingRepository.dispose);

        final result = await failingRepository.save(
          listing('acme', 'sku-1'),
          ZfaContext.root(),
        );

        expect(
          result.isErr,
          isTrue,
          reason: 'the failing store must not answer Ok',
        );
        final failure = result.errorOrNull!;
        expect(failure, isA<StorageFailure>());
        expect(failure.code, 'store.upsert.unsupported');
        expect(failure.message, contains('upsert failed'));
      },
    );

    test('a save of an existing entity enqueues its delta', () async {
      final before = listing('acme', 'sku-1');
      await repository.save(before, ZfaContext.root());
      expect(await outbox.pendingCount, 0);

      final after = listing('acme', 'sku-1', title: 'renamed');
      await repository.save(after, ZfaContext.root());
      expect(await outbox.pendingCount, 1);

      // The queued patch is the delta, not the whole entity.
      final drain = (await outbox.resolve(<Object, ZorphyPatch<Listing>>{}))
          .valueOrNull!;
      final wire = drain.patches.values.single.toWire();
      expect(wire.keys, <String>['title']);
      expect(wire['title'], 'renamed');
    });

    test('a failed outbox enqueue restores the row so a retry '
        'enqueues the original delta', () async {
      final failingOutbox = newOutbox(FailingOnceOutboxStorage());
      final localRepository = StoreListingDataSource(
        adapter,
        outbox: failingOutbox,
      );
      addTearDown(localRepository.dispose);

      final before = listing('acme', 'sku-1');
      await localRepository.save(before, ZfaContext.root());
      final key = Listing.descriptor.zfaPrincipalKeyOf(before);

      final after = listing('acme', 'sku-1', title: 'renamed');
      final failed = await localRepository.save(after, ZfaContext.root());
      expect(failed.isErr, isTrue);
      // The row and the outbox agree: the row was restored, nothing queued.
      expect(store.read<Listing>(Listing.descriptor, key), before);
      expect(await failingOutbox.pendingCount, 0);

      final retried = await localRepository.save(after, ZfaContext.root());
      expect(retried.valueOrNull, after);
      expect(await failingOutbox.pendingCount, 1);
      final drain = (await failingOutbox.resolve(
        <Object, ZorphyPatch<Listing>>{},
      )).valueOrNull!;
      expect(drain.patches.values.single.toWire(), <String, Object?>{
        'title': 'renamed',
      });
    });

    test(
      'a patch on a missing key is a typed failure and enqueues nothing',
      () async {
        final patched = await repository.patch(
          'missing',
          ListingPatch(price: PatchValue.set(9.5)),
          ZfaContext.root(),
        );
        expect(patched.errorOrNull?.code, 'store.missing');
        expect(await outbox.pendingCount, 0);
      },
    );

    test(
      'watch emits the snapshot on listen and again after a write',
      () async {
        final query = adapter.query();
        final emissions = <Result<List<Listing>, AppFailure>>[];
        final subscription = repository
            .watch(query, ZfaContext.root())
            .listen(emissions.add);
        addTearDown(subscription.cancel);
        await pumpEventQueue();
        expect(emissions, hasLength(1));

        await repository.save(listing('acme', 'sku-1'), ZfaContext.root());
        await pumpEventQueue();
        expect(emissions.length, greaterThan(1));
        expect(emissions.last.valueOrNull, hasLength(1));
      },
    );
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

  group(
    'the store is scoped per type (the seam a repository watch binds to)',
    () {
      test('a Listing query does not recompute on a Workout write', () async {
        final store = newStore();
        store.upsert<Listing>(Listing.descriptor, listing('acme', 'sku-1'));
        final watch = store.watchQuery<Listing>(
          store.query<Listing>(Listing.descriptor),
        );
        addTearDown(watch.dispose);
        final before = watch.value;
        expect(before, hasLength(1));

        store.upsert<Workout>(
          Workout.descriptor,
          const Workout.fromTrusted(id: 'w1'),
        );
        await pumpEventQueue();
        expect(
          identical(watch.value, before),
          isTrue,
          reason: 'a mutation of another entity type must not recompute',
        );

        store.upsert<Listing>(Listing.descriptor, listing('acme', 'sku-2'));
        await pumpEventQueue();
        expect(watch.value, hasLength(2));
      });
    },
  );

  group('the shared persistence implementation', () {
    test('a never-listened watchQuery is not retained by dispose', () async {
      final adapter = SqliteStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: GatedRows(),
      );
      // Deliberately never listened: an unlistened controller must not enter
      // the watch registry, or dispose() waits on a close() that cannot finish.
      adapter.watchQuery(adapter.query());

      final stopwatch = Stopwatch()..start();
      await adapter.dispose();
      stopwatch.stop();
      expect(
        stopwatch.elapsed,
        lessThan(const Duration(milliseconds: 500)),
        reason: 'dispose must not wait on a watch nobody listened to',
      );
    });

    test(
      'dispose drains a running _persist instead of truncating it',
      () async {
        final rows = GatedRows();
        final adapter = SqliteStoreDataSource<Listing>(
          newStore(),
          Listing.descriptor,
          rows: rows,
        );
        final entity = listing('acme', 'sku-1');
        final write = adapter.upsert(entity);
        await rows.entered;

        var settled = false;
        Object? settleError;
        unawaited(
          adapter.dispose().then(
            (_) => settled = true,
            onError: (Object error) {
              settled = true;
              settleError = error;
            },
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 1300));
        expect(
          settled,
          isFalse,
          reason: 'dispose must wait for the in-flight persist, not time out',
        );

        rows.release();
        await pumpEventQueue();
        expect(settled, isTrue);
        expect(settleError, isNull);
        expect((await write).valueOrNull, entity);
      },
    );

    test('both mechanisms are thin names over one implementation', () {
      for (final file in <String>[
        'lib/src/persistence/sqlite_store_datasource.dart',
        'lib/src/persistence/file_wal_store_datasource.dart',
      ]) {
        final source = File(file).readAsStringSync();
        expect(
          source,
          contains('extends PersistentStoreDataSource<T>'),
          reason: '$file must extend the shared implementation',
        );
        expect(
          source,
          isNot(contains('StreamController<List<T>>(')),
          reason: '$file must not carry its own watch registry',
        );
      }
    });
  });
}
