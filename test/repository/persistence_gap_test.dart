// Coverage for the next-tranche persistence surface named by issue #2701:
// the emitted `PersistentStoreDataSource` adapter (sqlite/file_wal, driven here
// through `FileWalStoreDataSource`) and `InMemoryStoreDataSource` — the
// compareAndSet edges, reactive watch/watchQuery streams (initial emission,
// re-emission after an affecting write, unchanged-window dedupe) and dispose
// with an active watch. Generated facade surface; tests live in test/ and never
// edit lib/.
import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';

import 'fixtures/domain/entities/listing/listing.dart';
import 'fixtures/domain/entities/workout/workout.dart';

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
}) => Listing.fromTrusted(
  sellerId: sellerId,
  sku: sku,
  title: title,
  price: price,
);

ZorphyFilter<Listing> acme() => ListingFields.sellerId.equals('acme');

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('InMemoryStoreDataSource: compareAndSet edges', () {
    late InMemoryStoreDataSource<Listing> adapter;
    late Listing entity;

    setUp(() {
      adapter = InMemoryStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
      );
      entity = listing('acme', 'sku-1');
    });

    test('applies the swap when the predicate holds and persists it', () async {
      expect((await adapter.upsert(entity)).isOk, isTrue);
      final key = Listing.descriptor.zfaPrincipalKeyOf(entity);
      final replacement = listing('acme', 'sku-1', title: 'changed');
      final result = await adapter.compareAndSet(
        key,
        (current) => current != null,
        (current) => replacement,
      );
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, replacement);
      expect((await adapter.read(key)).valueOrNull, replacement);
    });

    test(
      'answers ok(null) when the predicate refuses and leaves the row',
      () async {
        expect((await adapter.upsert(entity)).isOk, isTrue);
        final key = Listing.descriptor.zfaPrincipalKeyOf(entity);
        final result = await adapter.compareAndSet(
          key,
          (current) => false, // refuses
          (current) => listing('acme', 'sku-1', title: 'nope'),
        );
        expect(result.isOk, isTrue);
        expect(result.valueOrNull, isNull);
        expect((await adapter.read(key)).valueOrNull, entity); // unchanged
      },
    );

    test('answers a typed store.cas.key failure when next rekeys', () async {
      expect((await adapter.upsert(entity)).isOk, isTrue);
      final key = Listing.descriptor.zfaPrincipalKeyOf(entity);
      final rekeyed = listing('acme', 'sku-2'); // different principal key
      final result = await adapter.compareAndSet(
        key,
        (current) => current != null,
        (current) => rekeyed,
      );
      expect(result.isOk, isFalse);
      expect(result.errorOrNull?.code, 'store.cas.key');
      expect((await adapter.read(key)).valueOrNull, entity); // untouched
    });
  });

  group('FileWalStoreDataSource (adapter): compareAndSet edges', () {
    late Directory dir;
    late FileWalStoreDataSource<Listing> adapter;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('zuraffa-cas-gap-');
      adapter = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(adapter.dispose);
      addTearDown(() => dir.delete(recursive: true));
    });

    test('applies the swap and persists it durably', () async {
      final entity = listing('acme', 'sku-1');
      expect((await adapter.upsert(entity)).isOk, isTrue);
      final key = Listing.descriptor.zfaPrincipalKeyOf(entity);
      final replacement = listing('acme', 'sku-1', title: 'changed');
      final result = await adapter.compareAndSet(
        key,
        (current) => current != null,
        (current) => replacement,
      );
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, replacement);
      // A fresh adapter over the same rows sees the durable swap.
      final reopened = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(reopened.dispose);
      await reopened.load(); // hydrate the fresh adapter from the durable rows
      expect((await reopened.read(key)).valueOrNull, replacement);
    });

    test('answers ok(null) when the predicate refuses', () async {
      final entity = listing('acme', 'sku-1');
      expect((await adapter.upsert(entity)).isOk, isTrue);
      final key = Listing.descriptor.zfaPrincipalKeyOf(entity);
      final result = await adapter.compareAndSet(
        key,
        (current) => false,
        (current) => listing('acme', 'sku-1', title: 'nope'),
      );
      expect(result.isOk, isTrue);
      expect(result.valueOrNull, isNull);
      expect((await adapter.read(key)).valueOrNull, entity);
    });

    test('answers a typed store.cas.key failure when next rekeys', () async {
      final entity = listing('acme', 'sku-1');
      expect((await adapter.upsert(entity)).isOk, isTrue);
      final key = Listing.descriptor.zfaPrincipalKeyOf(entity);
      final result = await adapter.compareAndSet(
        key,
        (current) => current != null,
        (current) => listing('acme', 'sku-2'),
      );
      expect(result.isOk, isFalse);
      expect(result.errorOrNull?.code, 'store.cas.key');
    });
  });

  group('reactive watch / watchQuery', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('zuraffa-watch-gap-');
      addTearDown(() => dir.delete(recursive: true));
    });

    test(
      'InMemoryStoreDataSource.watch emits the snapshot then re-emits on write',
      () async {
        final adapter = InMemoryStoreDataSource<Listing>(
          newStore(),
          Listing.descriptor,
        );
        addTearDown(adapter.dispose);
        final emissions = <List<Listing>>[];
        final sub = adapter.watch().listen(emissions.add);
        addTearDown(sub.cancel);
        await settle();
        expect(emissions, isNotEmpty); // initial snapshot on listen
        expect(emissions.last, isEmpty);

        expect((await adapter.upsert(listing('acme', 'sku-1'))).isOk, isTrue);
        await settle();
        expect(emissions.last, hasLength(1));
        expect(emissions.last.single.sku, 'sku-1');
      },
    );

    test(
      'FileWalStoreDataSource.watch emits the snapshot then re-emits on write',
      () async {
        final adapter = FileWalStoreDataSource<Listing>(
          newStore(),
          Listing.descriptor,
          rows: FileWalRows(directoryPath: dir.path),
        );
        addTearDown(adapter.dispose);
        final emissions = <List<Listing>>[];
        final sub = adapter.watch().listen(emissions.add);
        addTearDown(sub.cancel);
        await settle();
        expect(emissions.last, isEmpty);

        expect((await adapter.upsert(listing('acme', 'sku-1'))).isOk, isTrue);
        await settle();
        expect(emissions.last, hasLength(1));
      },
    );

    test(
      'InMemoryStoreDataSource.watchQuery re-emits on an affecting write and '
      'suppresses an unchanged window',
      () async {
        final adapter = InMemoryStoreDataSource<Listing>(
          newStore(),
          Listing.descriptor,
        );
        addTearDown(adapter.dispose);
        final emissions = <List<Listing>>[];
        final sub = adapter
            .watchQuery(adapter.query(where: acme()))
            .listen(emissions.add);
        addTearDown(sub.cancel);
        await settle();
        expect(emissions.last, isEmpty); // initial

        expect((await adapter.upsert(listing('acme', 'sku-1'))).isOk, isTrue);
        await settle();
        expect(emissions.last, hasLength(1)); // affecting write re-emits

        // A write outside the filter leaves the window unchanged: dedupe.
        final emissionsBefore = emissions.length;
        expect((await adapter.upsert(listing('other', 'sku-9'))).isOk, isTrue);
        await settle();
        expect(
          emissions.length,
          emissionsBefore,
        ); // no duplicate snapshot emitted
        expect(emissions.last, hasLength(1)); // window content unchanged
      },
    );

    test('FileWalStoreDataSource.watchQuery re-emits on an affecting write and '
        'suppresses an unchanged window', () async {
      final adapter = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(adapter.dispose);
      final emissions = <List<Listing>>[];
      final sub = adapter
          .watchQuery(adapter.query(where: acme()))
          .listen(emissions.add);
      addTearDown(sub.cancel);
      await settle();
      expect(emissions.last, isEmpty);

      expect((await adapter.upsert(listing('acme', 'sku-1'))).isOk, isTrue);
      await settle();
      expect(emissions.last, hasLength(1));

      final emissionsBefore = emissions.length;
      expect((await adapter.upsert(listing('other', 'sku-9'))).isOk, isTrue);
      await settle();
      expect(
        emissions.length,
        emissionsBefore,
      ); // dedupe: no duplicate snapshot emitted
      expect(emissions.last, hasLength(1)); // window content unchanged
    });
  });

  group('dispose with an active watchQuery', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('zuraffa-disp-');
      addTearDown(() => dir.delete(recursive: true));
    });

    test('InMemoryStoreDataSource.dispose closes live watch streams and serves '
        'no new watchers', () async {
      final adapter = InMemoryStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
      );
      final emissions = <List<Listing>>[];
      final done = Completer<void>();
      final sub = adapter
          .watchQuery(adapter.query())
          .listen(emissions.add, onDone: () => done.complete());
      await settle();
      expect(emissions, isNotEmpty); // initial snapshot before dispose
      expect(done.isCompleted, isFalse);

      await adapter.dispose();
      await done.future.timeout(const Duration(seconds: 2)); // stream closed
      expect(emissions.length, 1); // only the initial snapshot

      // A watchQuery opened after dispose closes immediately, delivering nothing.
      final after = <List<Listing>>[];
      final afterDone = Completer<void>();
      final sub2 = adapter
          .watchQuery(adapter.query())
          .listen(after.add, onDone: () => afterDone.complete());
      await afterDone.future.timeout(const Duration(seconds: 2));
      expect(after, isEmpty);
      await sub.cancel();
      await sub2.cancel();
    });

    test('FileWalStoreDataSource.dispose completes and a new watchQuery stays '
        'closed', () async {
      final adapter = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      final emissions = <List<Listing>>[];
      final sub = adapter.watchQuery(adapter.query()).listen(emissions.add);
      await settle();
      expect(emissions, isNotEmpty); // initial before dispose

      await adapter.dispose(); // completes
      await sub.cancel();

      // A watchQuery opened after dispose must not deliver anything.
      final after = <List<Listing>>[];
      final done = Completer<void>();
      final sub2 = adapter
          .watchQuery(adapter.query())
          .listen(after.add, onDone: () => done.complete());
      await done.future.timeout(const Duration(seconds: 2));
      expect(after, isEmpty);
      await sub2.cancel();
    });
  });
}
