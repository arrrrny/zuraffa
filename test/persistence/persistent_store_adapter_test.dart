// Mirrored unit tests for `lib/src/persistence/persistent_store_adapter.dart`
// (arrrrny/zuraffa#2655, TDD1 pillar: pairing).
//
// The adapter is mechanism-neutral: every test drives the real
// [FileWalStoreDataSource] over a real [FileWalRows] log on a temp directory,
// so the tests exercise the emitted rows-backed write path, its serialization
// and its reopen recovery — not a stand-in.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/listing/listing.dart';

ZfaStore newStore() {
  final registry = ZfaTypeRegistry()..register(Listing.descriptor);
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

void main() {
  group('PersistentStoreDataSource over FileWalRows', () {
    test('upsert, get, delete, and watch emit ordered snapshots and survive reopen', () async {
      final dir = await Directory.systemTemp.createTemp('pst_adapter_watch_');
      addTearDown(() => dir.delete(recursive: true));

      final adapter = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(adapter.dispose);

      final snapshots = <List<String>>[];
      final subscription = adapter.watch().listen(
        (entities) => snapshots.add(entities.map((e) => e.sku).toList()),
      );
      addTearDown(subscription.cancel);
      await pumpEventQueue(); // the initial empty snapshot
      expect(snapshots, <List<String>>[<String>[]]);

      final a = listing('seller-1', 'sku-a', title: 'a', price: 10);
      final b = listing('seller-1', 'sku-b', title: 'b', price: 20);

      // upsert, then get (read by principal key + readAll)
      expect((await adapter.upsert(a)).valueOrNull, a);
      await pumpEventQueue();
      expect(
        (await adapter.read(Listing.descriptor.zfaPrincipalKeyOf(a)))
            .valueOrNull,
        a,
      );
      expect((await adapter.readAll()).valueOrNull, hasLength(1));

      expect((await adapter.upsert(b)).valueOrNull, b);
      await pumpEventQueue();

      // the watch emits the ordered windows: [] -> [a] -> [a, b]
      expect(snapshots, <List<String>>[
        <String>[],
        <String>['sku-a'],
        <String>['sku-a', 'sku-b'],
      ]);

      // delete, and the watch emits the reduced window
      expect(
        (await adapter.delete(Listing.descriptor.zfaPrincipalKeyOf(a)))
            .valueOrNull,
        isTrue,
      );
      await pumpEventQueue();
      expect(
        (await adapter.read(Listing.descriptor.zfaPrincipalKeyOf(a)))
            .valueOrNull,
        isNull,
      );
      expect(snapshots.last, <String>['sku-b']);

      // survive reopen: a fresh adapter over the same rows directory hydrates
      // exactly what the log holds (the deleted row is gone, b survived).
      final reopened = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(reopened.dispose);
      await reopened
          .load(); // a new adapter hydrates from the log before reading
      expect(
        (await reopened.read(Listing.descriptor.zfaPrincipalKeyOf(b)))
            .valueOrNull,
        b,
      );
      expect(
        (await reopened.read(Listing.descriptor.zfaPrincipalKeyOf(a)))
            .valueOrNull,
        isNull,
      );
      expect((await reopened.load()).valueOrNull, hasLength(1));
      expect((await reopened.load()).valueOrNull!.single.sku, 'sku-b');
    });

    test('corrupt payload returns typed BoundaryViolationFailure instead of throwing uncaught FormatException', () async {
      final dir = await Directory.systemTemp.createTemp('pst_adapter_corrupt_');
      addTearDown(() => dir.delete(recursive: true));

      final adapter = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(adapter.dispose);

      final good = listing('seller-1', 'sku-a', title: 'good', price: 1);
      expect((await adapter.upsert(good)).isOk, isTrue);

      // Append a second record for the same key whose row carries a wrong-typed
      // field (price as a String): valid JSON, invalid for the schema — the
      // shape a torn/partial write leaves behind.
      final segment = File('${dir.path}/${Listing.descriptor.typeName}.wal');
      final lines = (await segment.readAsString()).trim().split('\n');
      final record = Map<String, Object?>.from(jsonDecode(lines.last) as Map);
      final row = Map<String, Object?>.from(record['row']! as Map);
      row['price'] = 'not-a-number';
      record['row'] = row;
      await segment.writeAsString(
        '${jsonEncode(record)}\n',
        mode: FileMode.append,
      );

      // The strict decode turns the corrupt row into a typed boundary
      // violation (the explicit schema error) — the await returns a Result,
      // it does not throw a raw FormatException out of the adapter.
      // BoundaryViolationFailure is a sibling of StorageFailure under the
      // sealed AppFailure union (both extend AppFailure directly), so the
      // strict-decode seam yields the boundary violation itself here.
      final loaded = await adapter.load();
      expect(
        loaded.isErr,
        isTrue,
        reason: 'a corrupt row must surface as a typed failure',
      );
      expect(loaded.errorOrNull, isA<BoundaryViolationFailure>());
      expect(loaded.errorOrNull, isNot(isA<FormatException>()));
    });

    test('concurrent writes serialize without lost updates', () async {
      final dir = await Directory.systemTemp.createTemp(
        'pst_adapter_concurrent_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final adapter = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(adapter.dispose);

      // Concurrent read-modify-write increments on one key: each must apply, or an
      // update is lost. This is the serialized read-compute-write the guard
      // protects — last-write-wins upserts would settle identically either way,
      // so they cannot detect the guard; CAS increments can.
      const increments = 20;
      final seed = listing('counter', 'c', title: 't0', price: 0);
      expect((await adapter.upsert(seed)).isOk, isTrue);
      final key = Listing.descriptor.zfaPrincipalKeyOf(seed);

      final results = await Future.wait([
        for (var i = 0; i < increments; i++)
          adapter.compareAndSet(
            key,
            (current) => current != null,
            (current) => Listing.descriptor.applyPatch(
              current!,
              ListingPatch(title: PatchValue.set('${current.title}!')),
            ),
          ),
      ]);
      expect(
        results.where((r) => r.isErr),
        isEmpty,
        reason: 'every concurrent CAS succeeds',
      );

      final final_ = (await adapter.read(key)).valueOrNull!;
      expect(
        final_.title,
        't0${'!' * increments}',
        reason: 'no increment was lost',
      );

      // The durable row agrees with the mirror.
      final reopened = FileWalStoreDataSource<Listing>(
        newStore(),
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(reopened.dispose);
      await reopened.load();
      expect((await reopened.read(key)).valueOrNull, final_);
    });
  });
}
