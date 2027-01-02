import 'dart:async';
import 'dart:io';
import 'dart:isolate';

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

/// Attaches a listener to [store] whose closure captures a [ReceivePort] — an
/// object the Dart isolate send contract REJECTS (unlike a [StreamController],
/// which is sendable across same-code isolates) — so [store] holds a closure
/// that cannot cross an isolate boundary. Returns a teardown that removes the
/// listener and closes the port.
({Future<void> Function() close}) attachNonSendableListener(ZfaStore store) {
  final port = ReceivePort();
  final remove = store.onChange(() {
    // Touch the non-sendable port so the capture is live: the store now holds
    // a closure the isolate send contract cannot carry. The port is never
    // listened to; it only has to be referenced for the store to be
    // non-sendable.
    port.sendPort.send(null);
  });
  return (
    close: () async {
      remove();
      port.close();
    },
  );
}

/// Sends [store] into a fresh worker isolate and reports whether the send was
/// accepted. A clean [ZfaStore] is sendable; one holding a non-sendable
/// listener is not, so the send is rejected.
Future<bool> _sendStoreToWorker(ZfaStore store) async {
  final ready = ReceivePort(); // worker sends its inbox sendPort here
  final ack = ReceivePort(); // worker sends the result here
  final worker = await Isolate.spawn((List<SendPort> ports) {
    final inbox = ReceivePort();
    ports[0].send(inbox.sendPort); // hand the parent the inbox
    inbox.listen(
      (_) => ports[1].send(true),
      onError: (_) => ports[1].send(false),
      onDone: () => ports[1].send(false),
    );
  }, [ready.sendPort, ack.sendPort]);
  var ok = false;
  try {
    final workerInbox =
        await ready.first.timeout(const Duration(seconds: 10)) as SendPort;
    workerInbox.send(store); // throws when the store is not sendable
    ok = (await ack.first.timeout(const Duration(seconds: 10))) as bool;
  } catch (_) {
    ok = false;
  } finally {
    worker.kill();
    ready.close();
    ack.close();
  }
  return ok;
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

      test('control: a clean store is sendable to a worker isolate', () async {
        final store = newStore(); // no non-sendable listener
        expect(
          await _sendStoreToWorker(store),
          isTrue,
          reason: 'a clean ZfaStore must be sendable to a worker isolate',
        );
      });

      test(
        'control: a store holding a non-sendable listener is not sendable to '
        'a worker isolate',
        () async {
          final store = newStore();
          final listener = attachNonSendableListener(store);
          addTearDown(listener.close);
          expect(
            await _sendStoreToWorker(store),
            isFalse,
            reason:
                'a store holding a non-sendable listener must not cross an '
                'isolate boundary',
          );
        },
      );

      test('InMemoryStoreDataSource.decode returns Ok with computePool while a '
          'non-sendable listener is attached', () async {
        final store = newStore();
        final listener = attachNonSendableListener(store);
        addTearDown(listener.close);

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
          'non-sendable listener is attached', () async {
        final store = newStore();
        final listener = attachNonSendableListener(store);
        addTearDown(listener.close);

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
        final listener = attachNonSendableListener(store);
        addTearDown(listener.close);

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

  group('schemaVersion fail-closed guard (#2706, ca3fffd7 emit)', () {
    late IsolateComputePool pool;

    setUp(() {
      pool = IsolateComputePool(maxConcurrency: 1);
      addTearDown(pool.close);
    });

    test('non-int schemaVersion fails closed with invalid_schema_version under computePool', () async {
      final store = newStore();
      final adapter = InMemoryStoreDataSource<Listing>(
        store,
        Listing.descriptor,
      );
      addTearDown(adapter.dispose);

      final wire = {...listingEntity().toWire(), 'schemaVersion': 'not-an-int'};
      final result = await adapter.decode(wire, computePool: pool);

      expect(
        result.isErr,
        isTrue,
        reason: 'a non-int schemaVersion must fail closed instead of coercing to v1',
      );
      final failure = result.errorOrNull;
      expect(failure, isNotNull);
      expect(failure!.message, contains('/schemaVersion must be an int'));
      final violation = (failure as BoundaryViolationFailure).violations
          .where((v) => v.code == 'invalid_schema_version')
          .first;
      expect(violation.path, '/schemaVersion');
    });

    test('FileWalStoreDataSource.decode rejects a non-int schemaVersion with '
        'invalid_schema_version (file-backed #703 guard, #2706)', () async {
      final store = newStore();
      final dir = await Directory.systemTemp.createTemp(
        'zuraffa-decode-schema-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final adapter = FileWalStoreDataSource<Listing>(
        store,
        Listing.descriptor,
        rows: FileWalRows(directoryPath: dir.path),
      );
      addTearDown(adapter.dispose);

      final wire = {...listingEntity().toWire(), 'schemaVersion': 'not-an-int'};
      final result = await adapter.decode(wire, computePool: pool);

      expect(
        result.isErr,
        isTrue,
        reason: 'the file-backed adapter must fail closed on a non-int schemaVersion',
      );
      final failure = result.errorOrNull;
      expect(failure, isNotNull);
      expect(failure!.message, contains('/schemaVersion must be an int'));
      final violation = (failure as BoundaryViolationFailure).violations
          .where((v) => v.code == 'invalid_schema_version')
          .first;
      expect(violation.path, '/schemaVersion');
    });
  });
}
