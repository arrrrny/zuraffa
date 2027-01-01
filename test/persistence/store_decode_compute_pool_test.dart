import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/listing/listing.dart';

/// A store whose registry knows [Listing], so its wire rows decode.
ZfaStore newStore() =>
    ZfaStore(registry: ZfaTypeRegistry()..register(Listing.descriptor));

Listing listingEntity() => Listing.fromTrusted(
  sellerId: 'acme',
  sku: 'sku-1',
  title: 'widget',
  price: 1.5,
);

/// Attaches a non-sendable listener — a closure capturing a [StreamController]
/// — to [store] the way a live watch would, and returns it for teardown. The
/// store now holds a closure that cannot cross an isolate boundary.
({void Function() remove, StreamController<void> pulses}) attachListener(
  ZfaStore store,
) {
  // The controller is caller-owned and closed in the test teardown
  // (addTearDown), not in this helper.
  // Broadcast so the teardown close completes with no subscriber: a
  // non-broadcast controller's close future never completes unlistened.
  // ignore: close_sinks
  final pulses = StreamController<void>.broadcast();
  final remove = store.onChange(() => pulses.add(null));
  return (remove: remove, pulses: pulses);
}

void main() {
  group(
    'decode(computePool: IsolateComputePool) with a non-sendable listener',
    () {
      late IsolateComputePool pool;

      setUp(() {
        pool = IsolateComputePool(maxConcurrency: 1);
        addTearDown(pool.close);
      });

      test('InMemoryStoreDataSource.decode returns Ok with computePool while a '
          'listener is attached', () async {
        final store = newStore();
        final listener = attachListener(store);
        addTearDown(() async {
          listener.remove();
          await listener.pulses.close();
        });

        final adapter = InMemoryStoreDataSource<Listing>(
          store,
          Listing.descriptor,
        );
        addTearDown(adapter.dispose);

        final result = await adapter.decode(
          listingEntity().toWire(),
          computePool: pool,
        );

        expect(
          result.isOk,
          isTrue,
          reason:
              'decode with computePool must succeed while a non-sendable '
              'listener is attached to the store',
        );
        expect(result.valueOrNull, listingEntity());
      });

      test('FileWalStoreDataSource.decode returns Ok with computePool while a '
          'listener is attached', () async {
        final store = newStore();
        final listener = attachListener(store);
        addTearDown(() async {
          listener.remove();
          await listener.pulses.close();
        });

        final dir = await Directory.systemTemp.createTemp(
          'zuraffa-decode-pool-',
        );
        addTearDown(() => dir.delete(recursive: true));

        final adapter = FileWalStoreDataSource<Listing>(
          store,
          Listing.descriptor,
          rows: FileWalRows(directoryPath: dir.path),
        );
        addTearDown(adapter.dispose);

        final result = await adapter.decode(
          listingEntity().toWire(),
          computePool: pool,
        );

        expect(
          result.isOk,
          isTrue,
          reason:
              'decode with computePool must succeed while a non-sendable '
              'listener is attached to the store',
        );
        expect(result.valueOrNull, listingEntity());
      });

      test('an unknown extra wire key returns Err under computePool (strict '
          'preserved)', () async {
        final store = newStore();
        final listener = attachListener(store);
        addTearDown(() async {
          listener.remove();
          await listener.pulses.close();
        });

        final adapter = InMemoryStoreDataSource<Listing>(
          store,
          Listing.descriptor,
        );
        addTearDown(adapter.dispose);

        final wire = {...listingEntity().toWire(), 'unexpected': 1};
        final result = await adapter.decode(wire, computePool: pool);

        expect(
          result.isErr,
          isTrue,
          reason:
              'strict mode must reject an undeclared wire key under '
              'computePool',
        );
      });
    },
  );
}
