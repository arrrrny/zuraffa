import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// ZFA-009 — cross-process [ZfaLink] transports.
///
/// A [ZfaLink] synchronizes [ZfaDocument] snapshots and [ZorphyPatch] streams
/// between two [ZfaStore]s across a process boundary. The store operates purely
/// on a [ZorphyEntityDescriptor<T>], so these tests supply a hand-written
/// `@ZorphyEntity`-shaped fixture (the same shape the ZFA-008 store tests use)
/// rather than a code-generation round-trip.
class _Product implements ZorphyEntityBase<String> {
  const _Product({required this.id, required this.name, required this.price});

  final String id;
  final String name;
  final double price;

  _Product copyWith({String? id, String? name, double? price}) => _Product(
    id: id ?? this.id,
    name: name ?? this.name,
    price: price ?? this.price,
  );

  Map<String, Object?> toWire() => {'id': id, 'name': name, 'price': price};

  static ZorphyBoundaryResult<_Product> fromWire(Map<String, Object?> raw) {
    final id = raw['id'];
    final name = raw['name'];
    final price = raw['price'];
    if (id is! String || name is! String || price is! double) {
      return BoundaryErr<_Product>(
        targetType: '_Product',
        violations: const [],
      );
    }
    return BoundaryOk<_Product>(_Product(id: id, name: name, price: price));
  }

  static const ZorphyEntityDescriptor<_Product> descriptor =
      _ProductDescriptor();
}

final class _ProductDescriptor implements ZorphyEntityDescriptor<_Product> {
  const _ProductDescriptor();

  @override
  String get typeName => '_Product';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire => null;

  @override
  Field<_Product, Object?> get principalKeyField => Field<_Product, Object?>(
    'id',
    (p) => p.id,
    (p, v) => p.copyWith(id: v! as String),
  );

  @override
  List<Field<_Product, Object?>> get fields => [
    Field<_Product, Object?>(
      'id',
      (p) => p.id,
      (p, v) => p.copyWith(id: v! as String),
    ),
    Field<_Product, Object?>(
      'name',
      (p) => p.name,
      (p, v) => p.copyWith(name: v! as String),
    ),
    Field<_Product, Object?>(
      'price',
      (p) => p.price,
      (p, v) => p.copyWith(price: v! as double),
    ),
  ];

  @override
  ZorphyPatch<_Product> diff(_Product previous, _Product next) =>
      _ProductPatch.diff(previous, next);

  @override
  _Product applyPatch(_Product entity, ZorphyPatch<_Product> patch) =>
      patch.apply(entity);

  @override
  Map<String, Object?> toWire(_Product entity) => entity.toWire();

  @override
  ZorphyBoundaryResult<_Product> fromWire(Map<String, Object?> raw) =>
      _Product.fromWire(raw);

  @override
  Object principalKeyOf(_Product entity) => entity.id;

  @override
  Field<_Product, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  @override
  Set<String> conflictingPaths(
    ZorphyPatch<_Product> a,
    ZorphyPatch<_Product> b,
  ) => a.conflictingPaths(b);

  @override
  ZorphyPatch<_Product> composePatches(
    ZorphyPatch<_Product> base,
    ZorphyPatch<_Product> next,
  ) => base.compose(next);
}

final class _ProductPatch implements ZorphyPatch<_Product> {
  const _ProductPatch({
    this.name = const PatchUnchanged<String>(),
    this.price = const PatchUnchanged<double>(),
  });

  final PatchValue<String> name;
  final PatchValue<double> price;

  static _ProductPatch diff(_Product previous, _Product next) => _ProductPatch(
    name: previous.name == next.name
        ? const PatchUnchanged<String>()
        : PatchSet<String>(next.name),
    price: previous.price == next.price
        ? const PatchUnchanged<double>()
        : PatchSet<double>(next.price),
  );

  @override
  bool get isEmpty => name.isUnchanged && price.isUnchanged;

  @override
  bool get isNotEmpty => !isEmpty;

  @override
  _Product apply(_Product target) {
    if (isEmpty) return target;
    var result = target;
    name.fold(() {}, (v) => result = result.copyWith(name: v));
    price.fold(() {}, (v) => result = result.copyWith(price: v));
    return result;
  }

  @override
  ZorphyPatch<_Product> compose(covariant ZorphyPatch<_Product> next) {
    if (next is! _ProductPatch) return next;
    if (next.isEmpty) return this;
    if (isEmpty) return next;
    return _ProductPatch(
      name: next.name.isSet ? next.name : name,
      price: next.price.isSet ? next.price : price,
    );
  }

  @override
  ZorphyPatch<_Product> invert(_Product before) => _ProductPatch(
    name: name.isSet ? PatchSet<String>(before.name) : const PatchUnchanged(),
    price: price.isSet
        ? PatchSet<double>(before.price)
        : const PatchUnchanged(),
  );

  @override
  Map<String, Object?> toWire() => {
    if (name case PatchSet<String>(:final value)) 'name': value,
    if (price case PatchSet<double>(:final value)) 'price': value,
  };
}

/// Pumps the event queue a bounded number of turns so a [SendPort] delivery or
/// a socket frame settles without a wall-clock sleep — the deterministic way to
/// assert "within one event-loop turn".
Future<void> _pump([int turns = 12]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Waits until [condition] holds, pumping the event loop with short real
/// delays, bounded by [timeout]. A real socket's delivery is an I/O event that
/// a fixed turn count cannot deterministically await under host load, so the
/// socket round-trip asserts against this instead of a turn count.
Future<void> _pumpUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

ZfaTypeRegistry _registry() =>
    ZfaTypeRegistry()..register<_Product>(_Product.descriptor);

void main() {
  group('ZfaRevisionTracker', () {
    test('flags a gap when a revision skips a number', () {
      final tracker = ZfaRevisionTracker();
      expect(tracker.observe('sku-1', 1), isTrue); // first envelope
      expect(tracker.observe('sku-1', 2), isTrue); // contiguous
      expect(tracker.observe('sku-1', 4), isFalse); // gap: 3 was missed
      expect(tracker.lastApplied('sku-1'), 4);
    });

    test('treats a duplicate/regressive revision as non-contiguous and never '
        'rewinds the frontier', () {
      final tracker = ZfaRevisionTracker();
      expect(tracker.observe('sku-1', 1), isTrue); // first envelope
      expect(tracker.observe('sku-1', 5), isFalse); // gap: 2-4 missed
      expect(tracker.lastApplied('sku-1'), 5);
      // A redelivery of an at-or-below revision is non-contiguous and must not
      // rewind the frontier (which would make the 2-4 gap read as healed).
      expect(tracker.observe('sku-1', 2), isFalse); // regressive
      expect(tracker.lastApplied('sku-1'), 5);
      expect(tracker.observe('sku-1', 5), isFalse); // duplicate
      expect(tracker.lastApplied('sku-1'), 5);
      // The next genuinely contiguous revision is 6, not 3.
      expect(tracker.observe('sku-1', 6), isTrue);
      expect(tracker.lastApplied('sku-1'), 6);
    });
  });

  group('IsolateZfaLink', () {
    test('propagates a ZorphyPatch from a background store to the main store '
        'within one event-loop turn', () async {
      final registry = _registry();
      final mainStore = ZfaStore(registry: registry);
      mainStore.upsert(
        const _Product(id: 'sku-1', name: 'Widget', price: 9.99),
      );

      // Two connected SendPort/ReceivePort pairs are the isolate transport:
      // in production each end belongs to a real isolate, here both ends are
      // wired loopback so the delivery is deterministic.
      final mainToBackground = ReceivePort();
      final backgroundToMain = ReceivePort();
      final mainLink = IsolateZfaLink(
        receive: backgroundToMain,
        send: mainToBackground.sendPort,
      );
      final backgroundLink = IsolateZfaLink(
        receive: mainToBackground,
        send: backgroundToMain.sendPort,
      );

      final mainBinding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: mainStore,
      )..start();

      final backgroundRegistry = _registry();
      final backgroundStore = ZfaStore(registry: backgroundRegistry);
      backgroundStore.upsert(
        const _Product(id: 'sku-1', name: 'Widget', price: 9.99),
      );
      final backgroundBinding = ZfaLinkBinding<_Product>(
        link: backgroundLink,
        registry: backgroundRegistry,
        store: backgroundStore,
      )..start();

      // A mutation in the background store, sent as a live typed patch.
      final before = backgroundStore.get<_Product>('sku-1')!.value;
      backgroundStore.applyPatch<_Product>(
        'sku-1',
        const _ProductPatch(price: PatchSet<double>(19.99)),
      );
      final after = backgroundStore.get<_Product>('sku-1')!.value;
      backgroundBinding.sendPatch(
        'sku-1',
        _Product.descriptor.diff(before, after),
        revision: 1,
      );

      // The isolate fast path is the zero-serialization path: delivery must
      // settle within ONE event-loop turn, so assert exactly one turn here
      // rather than _pump()'s lenient twelve-turn default.
      await _pump(1);

      expect(mainStore.get<_Product>('sku-1')!.value.price, 19.99);
      expect(mainBinding.tracker.lastApplied('sku-1'), 1);

      await mainBinding.close();
      await backgroundBinding.close();
      mainToBackground.close();
      backgroundToMain.close();
    });

    test('start() re-subscribes after close() on the single-subscription '
        'receive port', () async {
      final registry = _registry();
      final store = ZfaStore(registry: registry);

      final mainToBackground = ReceivePort();
      final backgroundToMain = ReceivePort();
      final mainLink = IsolateZfaLink(
        receive: backgroundToMain,
        send: mainToBackground.sendPort,
      );
      final backgroundLink = IsolateZfaLink(
        receive: mainToBackground,
        send: backgroundToMain.sendPort,
      );

      final binding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: store,
      )..start();

      // Cancel then restart: a ReceivePort is single-subscription, so close()
      // must leave the link re-listenable for the second start() to work.
      await binding.close();
      binding.start();

      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      backgroundLink.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-1',
          revision: 1,
          snapshotWire: patched.toWire(),
        ),
      );
      await _pumpUntil(() => store.get<_Product>('sku-1') != null);

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);

      await binding.close();
      await mainLink.close();
      await backgroundLink.close();
      mainToBackground.close();
      backgroundToMain.close();
    });
  });

  group('SocketZfaLink', () {
    test('round-trips a snapshot envelope over NDJSON and validates it via '
        'fromWire at the trust boundary', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final client = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final serverSide = await accepted;

      final sender = SocketZfaLink(socket: client);
      final receiver = SocketZfaLink(socket: serverSide);

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final binding = ZfaLinkBinding<_Product>(
        link: receiver,
        registry: registry,
        store: store,
      )..start();

      // A valid snapshot applies.
      sender.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-1',
          revision: 1,
          snapshotWire: const _Product(
            id: 'sku-1',
            name: 'Widget',
            price: 9.99,
          ).toWire(),
        ),
      );
      await _pumpUntil(() => store.get<_Product>('sku-1') != null);
      expect(store.get<_Product>('sku-1')?.value.price, 9.99);

      // A malformed snapshot is rejected at the boundary, never applied and
      // never leaking a raw TypeError.
      sender.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'bad',
          revision: 2,
          snapshotWire: const {'id': 'bad', 'name': 123, 'price': 'free'},
        ),
      );
      await _pumpUntil(() => binding.rejected >= 1);
      expect(store.get<_Product>('bad'), isNull);
      expect(binding.rejected, 1);

      // A snapshot whose principal key disagrees with envelope.id is rejected:
      // the tracker must not record progress under the frame id while the store
      // keys the entity under its own.
      sender.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-A',
          revision: 3,
          snapshotWire: const _Product(
            id: 'sku-B',
            name: 'Widget',
            price: 5.0,
          ).toWire(),
        ),
      );
      await _pumpUntil(() => binding.rejected >= 2);
      expect(store.get<_Product>('sku-B'), isNull);
      expect(binding.rejected, 2);

      await binding.close();
      await sender.close();
      await receiver.close();
      await server.close();
    });
  });

  group('VmServiceZfaLink', () {
    test('bridges a patch envelope over the RPC channel and applies the '
        'fromWire-validated snapshot', () async {
      final mainChannel = StreamController<Map<String, Object?>>.broadcast();
      final backgroundChannel =
          StreamController<Map<String, Object?>>.broadcast();

      final mainLink = VmServiceZfaLink(
        incoming: mainChannel.stream,
        outgoing: backgroundChannel.sink,
      );
      final backgroundLink = VmServiceZfaLink(
        incoming: backgroundChannel.stream,
        outgoing: mainChannel.sink,
      );

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final binding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: store,
      )..start();

      // A patch envelope carries the patch wire form plus the post-patch
      // snapshot the receiver validates via fromWire.
      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      backgroundLink.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-1',
          revision: 1,
          patchWire: const _ProductPatch(
            price: PatchSet<double>(19.99),
          ).toWire(),
          snapshotWire: patched.toWire(),
        ),
      );
      await _pump();

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);

      await binding.close();
      await mainLink.close();
      await backgroundLink.close();
      await mainChannel.close();
      await backgroundChannel.close();
    });
  });

  group('VmServiceRpcZfaLink Extension events', () {
    test('unwraps extensionData from a VM-service Extension event before '
        'envelope decoding', () async {
      final mainChannel = StreamController<Map<String, Object?>>.broadcast();
      final backgroundChannel =
          StreamController<Map<String, Object?>>.broadcast();

      final mainLink = VmServiceRpcZfaLink(
        incoming: mainChannel.stream,
        outgoing: backgroundChannel.sink,
      );

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final binding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: store,
      )..start();

      // A real VM-service `Extension` event wraps the link payload under
      // `extensionData`; the Event object itself has no top-level typeName/id/
      // revision/snapshot, so it must be unwrapped before fromWire.
      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      mainChannel.add(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'streamNotify',
        'params': <String, Object?>{
          'streamId': 'zuraffa',
          'event': <String, Object?>{
            'kind': 'Extension',
            'extensionKind': 'zuraffa.link',
            'extensionData': ZfaLinkEnvelope(
              typeName: '_Product',
              id: 'sku-1',
              revision: 1,
              snapshotWire: patched.toWire(),
            ).toWire(),
          },
        },
      });
      await _pumpUntil(() => store.get<_Product>('sku-1') != null);

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);
      expect(binding.rejected, 0);

      await binding.close();
      await mainLink.close();
      await mainChannel.close();
      await backgroundChannel.close();
    });
  });

  group('ZfaLinkBinding restart', () {
    test('start() re-subscribes after close() on a reusable stream', () async {
      final mainChannel = StreamController<Map<String, Object?>>.broadcast();
      final backgroundChannel =
          StreamController<Map<String, Object?>>.broadcast();

      final mainLink = VmServiceZfaLink(
        incoming: mainChannel.stream,
        outgoing: backgroundChannel.sink,
      );
      final backgroundLink = VmServiceZfaLink(
        incoming: backgroundChannel.stream,
        outgoing: mainChannel.sink,
      );

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final binding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: store,
      )..start();

      // Cancel then restart on the reusable broadcast stream: close() must clear
      // the subscription so the second start() actually re-listens.
      await binding.close();
      binding.start();

      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      backgroundLink.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-1',
          revision: 1,
          snapshotWire: patched.toWire(),
        ),
      );
      await _pumpUntil(() => store.get<_Product>('sku-1') != null);

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);

      await binding.close();
      await mainLink.close();
      await backgroundLink.close();
      await mainChannel.close();
      await backgroundChannel.close();
    });
  });

  group('SocketZfaLink close', () {
    test('close() shuts down both directions so incoming completes even when '
        'the peer keeps its sending direction open', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final client = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final serverSide = await accepted;

      final receiver = SocketZfaLink(socket: serverSide);
      var done = false;
      receiver.incoming.listen(
        (_) {},
        onDone: () => done = true,
        onError: (_) => fail('unexpected error on incoming'),
      );
      await _pump(1);

      // The peer (client) stays open: a half-close of the write direction would
      // leave the read side (incoming) open, so `done` would never flip.
      await receiver.close();
      await _pumpUntil(() => done, timeout: const Duration(seconds: 2));

      expect(done, isTrue);

      await client.close();
      await server.close();
    });

    test('start() re-subscribes after close() on the single-subscription '
        'socket', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final client = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final serverSide = await accepted;

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final receiver = SocketZfaLink(socket: serverSide);
      final sender = SocketZfaLink(socket: client);
      final binding = ZfaLinkBinding<_Product>(
        link: receiver,
        registry: registry,
        store: store,
      )..start();

      // Cancel then restart: a socket is single-subscription, so close() must
      // leave the link re-listenable for the second start() to work.
      await binding.close();
      binding.start();

      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      sender.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-1',
          revision: 1,
          snapshotWire: patched.toWire(),
        ),
      );
      await _pumpUntil(() => store.get<_Product>('sku-1') != null);

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);

      await binding.close();
      await receiver.close();
      await sender.close();
      await client.close();
      await server.close();
    });
  });

  group('VmServiceRpcZfaLink', () {
    test('unwraps streamNotify events and frames outgoing envelopes as '
        'JSON-RPC requests', () async {
      // The raw VM-service channel: JSON-RPC objects both ways.
      final mainChannel = StreamController<Map<String, Object?>>.broadcast();
      final backgroundChannel =
          StreamController<Map<String, Object?>>.broadcast();

      final mainLink = VmServiceRpcZfaLink(
        incoming: mainChannel.stream,
        outgoing: backgroundChannel.sink,
      );
      final backgroundLink = VmServiceRpcZfaLink(
        incoming: backgroundChannel.stream,
        outgoing: mainChannel.sink,
      );

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final binding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: store,
      )..start();

      // A non-streamNotify JSON-RPC message (e.g. a response) is not a link
      // event and must be ignored, not decoded as an envelope.
      backgroundChannel.add(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 99,
        'result': <String, Object?>{'ok': true},
      });

      // The outgoing envelope is wrapped as a JSON-RPC request; the receiver
      // unwraps params.event and applies the fromWire-validated snapshot.
      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      backgroundLink.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-1',
          revision: 1,
          snapshotWire: patched.toWire(),
        ),
      );
      await _pump();

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);
      expect(binding.rejected, 0);

      await binding.close();
      await mainLink.close();
      await backgroundLink.close();
      await mainChannel.close();
      await backgroundChannel.close();
    });

    test('unwraps extensionData from a VM-service Extension event', () async {
      final mainChannel = StreamController<Map<String, Object?>>.broadcast();
      final backgroundChannel =
          StreamController<Map<String, Object?>>.broadcast();

      final mainLink = VmServiceRpcZfaLink(
        incoming: mainChannel.stream,
        outgoing: backgroundChannel.sink,
      );

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final binding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: store,
      )..start();

      // A VM-service Extension event wraps the envelope payload under
      // extensionData; the link must unwrap it before decoding.
      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      mainChannel.add(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'streamNotify',
        'params': <String, Object?>{
          'event': <String, Object?>{
            'kind': 'Extension',
            'extensionKind': 'zuraffa.link',
            'extensionData': ZfaLinkEnvelope(
              typeName: '_Product',
              id: 'sku-1',
              revision: 1,
              snapshotWire: patched.toWire(),
            ).toWire(),
          },
        },
      });
      await _pump();

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);
      expect(binding.rejected, 0);

      await binding.close();
      await mainLink.close();
      await mainChannel.close();
      await backgroundChannel.close();
    });
  });

  group('ZfaLinkBinding restart', () {
    test('close clears the subscription so start can re-subscribe', () async {
      final mainChannel = StreamController<Map<String, Object?>>.broadcast();
      final backgroundChannel =
          StreamController<Map<String, Object?>>.broadcast();

      final mainLink = VmServiceZfaLink(
        incoming: mainChannel.stream,
        outgoing: backgroundChannel.sink,
      );
      final backgroundLink = VmServiceZfaLink(
        incoming: backgroundChannel.stream,
        outgoing: mainChannel.sink,
      );

      final registry = _registry();
      final store = ZfaStore(registry: registry);
      final binding = ZfaLinkBinding<_Product>(
        link: mainLink,
        registry: registry,
        store: store,
      )..start();

      // Close and restart the binding.
      await binding.close();
      binding.start();

      // A snapshot sent after restart is received and applied.
      final patched = const _Product(id: 'sku-1', name: 'Widget', price: 19.99);
      backgroundLink.send(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'sku-1',
          revision: 1,
          snapshotWire: patched.toWire(),
        ),
      );
      await _pump();

      expect(store.get<_Product>('sku-1')?.value.price, 19.99);

      await binding.close();
      await mainLink.close();
      await backgroundLink.close();
      await mainChannel.close();
      await backgroundChannel.close();
    });
  });
}
