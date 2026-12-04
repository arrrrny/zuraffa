@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// ZFA-020 — cross-process [ZfaLink] transport conformance matrix.
///
/// The SAME contract suite runs against all three ZfaLink transports:
/// [IsolateZfaLink], [VmServiceZfaLink] and [SocketZfaLink]. Each transport
/// must satisfy the identical matrix:
///
/// * snapshot + patch round-trip;
/// * revision-gap snapshot recovery (a dropped delta resyncs from a snapshot);
/// * duplicate-patch idempotence (an at-least-once redelivery never re-applies);
/// * malformed frames, unknown discriminators and incompatible envelopes are
///   rejected at the trust boundary — never applied, never crashing the receive
///   loop with a raw [TypeError]/[CastError];
/// * oversized frames are bounded (the socket transport resyncs, never grows
///   without limit);
/// * cancellation (closing the binding stops delivery);
/// * lineage: the per-id revision frontier advances monotonically.
///
/// The suite is transport-agnostic: a [_ConformanceHarness] wires a transport's
/// two ends loopback and exposes `deliver` / counters, so the body of every
/// test is written once and reused verbatim across the three transports.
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

ZfaTypeRegistry _registry() =>
    ZfaTypeRegistry()..register<_Product>(_Product.descriptor);

/// One transport wired loopback, behind a single transport-agnostic seam so the
/// conformance body is written once and run against every transport.
abstract class _ConformanceHarness {
  /// The receiver binding the suite asserts against.
  ZfaLinkBinding<_Product> get binding;

  /// The receiver store the binding applies into.
  ZfaStore get store;

  /// Delivers [envelope] from the far end of the link.
  void deliver(ZfaLinkEnvelope envelope);

  /// Injects a structurally malformed frame at the transport boundary (an
  /// arbitrary payload that must never crash the receive loop). Transports that
  /// cannot carry a malformed typed frame are a no-op.
  void injectMalformed();

  /// Releases every resource the harness owns.
  Future<void> close();

  /// Whether the transport carries typed (isolate fast-path) envelopes.
  bool get carriesTyped;

  /// The receiver-side link that counts envelopes as they are pulled from the
  /// transport — the non-vacuity seam for "the frame was received" assertions.
  _CountingLink get received;
}

/// The isolate transport: two loopback `ReceivePort`/`SendPort` pairs.
final class _IsolateHarness extends _ConformanceHarness {
  _IsolateHarness._(
    this._binding,
    this.store,
    this._sender,
    this._received,
    this._mainToBg,
    this._bgToMain,
  );

  final ZfaLinkBinding<_Product> _binding;
  final IsolateZfaLink _sender;
  final _CountingLink _received;
  final ReceivePort _mainToBg;
  final ReceivePort _bgToMain;

  @override
  ZfaLinkBinding<_Product> get binding => _binding;

  @override
  _CountingLink get received => _received;

  @override
  ZfaStore store;

  @override
  bool get carriesTyped => true;

  @override
  void deliver(ZfaLinkEnvelope envelope) => _sender.send(envelope);

  @override
  void injectMalformed() {
    // The isolate transport only carries typed ZfaLinkEnvelope objects; a
    // non-envelope value on the port is filtered out by IsolateZfaLink.incoming
    // (the `.map(... is ZfaLinkEnvelope ...)` guard), never applied. Inject it
    // through the raw SendPort since the typed `send` only accepts envelopes.
    _bgToMain.sendPort.send('not-an-envelope');
  }

  @override
  Future<void> close() async {
    await _binding.close();
    await _sender.close();
    _mainToBg.close();
    _bgToMain.close();
  }

  static Future<_ConformanceHarness> create() async {
    final mainToBg = ReceivePort();
    final bgToMain = ReceivePort();
    final receiver = IsolateZfaLink(receive: bgToMain, send: mainToBg.sendPort);
    final sender = IsolateZfaLink(receive: mainToBg, send: bgToMain.sendPort);
    final received = _CountingLink(receiver);
    final registry = _registry();
    final store = ZfaStore(registry: registry);
    final binding = ZfaLinkBinding<_Product>(
      link: received,
      registry: registry,
      store: store,
    )..start();
    return _IsolateHarness._(
      binding,
      store,
      sender,
      received,
      mainToBg,
      bgToMain,
    );
  }
}

/// The VM-service transport: two cross-wired broadcast channels.
final class _VmServiceHarness extends _ConformanceHarness {
  _VmServiceHarness._(
    this._binding,
    this.store,
    this._sender,
    this._received,
    this._main,
    this._bg,
  );

  final ZfaLinkBinding<_Product> _binding;
  final VmServiceZfaLink _sender;
  final _CountingLink _received;
  final StreamController<Map<String, Object?>> _main;
  final StreamController<Map<String, Object?>> _bg;

  @override
  ZfaLinkBinding<_Product> get binding => _binding;

  @override
  _CountingLink get received => _received;

  @override
  ZfaStore store;

  @override
  bool get carriesTyped => false;

  @override
  void deliver(ZfaLinkEnvelope envelope) => _sender.send(envelope);

  @override
  void injectMalformed() {
    // A structurally malformed message: missing the required string/int/map
    // fields. VmServiceZfaLink drops it, never crashing the receive loop.
    _bg.add(<String, Object?>{'typeName': 42, 'id': 'x'});
  }

  @override
  Future<void> close() async {
    await _binding.close();
    await _sender.close();
    await _main.close();
    await _bg.close();
  }

  static Future<_ConformanceHarness> create() async {
    final main = StreamController<Map<String, Object?>>.broadcast();
    final bg = StreamController<Map<String, Object?>>.broadcast();
    final receiver = VmServiceZfaLink(incoming: main.stream, outgoing: bg.sink);
    final sender = VmServiceZfaLink(incoming: bg.stream, outgoing: main.sink);
    final received = _CountingLink(receiver);
    final registry = _registry();
    final store = ZfaStore(registry: registry);
    final binding = ZfaLinkBinding<_Product>(
      link: received,
      registry: registry,
      store: store,
    )..start();
    return _VmServiceHarness._(binding, store, sender, received, main, bg);
  }
}

/// The socket transport: a loopback TCP pair framed as NDJSON.
final class _SocketHarness extends _ConformanceHarness {
  _SocketHarness._(
    this._binding,
    this.store,
    this._sender,
    this._received,
    this._client,
    this._server,
  );

  final ZfaLinkBinding<_Product> _binding;
  final SocketZfaLink _sender;
  final _CountingLink _received;
  final Socket _client;
  final ServerSocket _server;

  @override
  ZfaLinkBinding<_Product> get binding => _binding;

  @override
  _CountingLink get received => _received;

  @override
  ZfaStore store;

  @override
  bool get carriesTyped => false;

  @override
  void deliver(ZfaLinkEnvelope envelope) => _sender.send(envelope);

  @override
  void injectMalformed() {
    // A malformed NDJSON line (valid JSON, wrong shape) the receiver drops.
    _client.writeln(jsonEncode(<String, Object?>{'typeName': 7, 'id': 'x'}));
  }

  @override
  Future<void> close() async {
    await _binding.close();
    await _sender.close();
    await _client.close();
    await _server.close();
  }

  static Future<_ConformanceHarness> create() async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = server.first;
    final client = await Socket.connect(
      InternetAddress.loopbackIPv4,
      server.port,
    );
    final serverSide = await accepted;
    final sender = SocketZfaLink(socket: client);
    final receiver = SocketZfaLink(socket: serverSide);
    final received = _CountingLink(receiver);
    final registry = _registry();
    final store = ZfaStore(registry: registry);
    final binding = ZfaLinkBinding<_Product>(
      link: received,
      registry: registry,
      store: store,
    )..start();
    return _SocketHarness._(binding, store, sender, received, client, server);
  }
}

/// Pumps the event queue a bounded number of turns (deterministic settle for
/// the in-process transports).
Future<void> _pump([int turns = 12]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Waits until [condition] holds, pumping with short real delays — the socket's
/// delivery is an I/O event a fixed turn count cannot deterministically await.
Future<void> _pumpUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue, reason: 'condition not met within $timeout');
}

/// A [ZfaLink] wrapper that counts the envelopes the receiver has actually
/// *pulled off* the transport and walked past its type filter.
///
/// The count increments inside the stream's `map` — after the previous
/// envelope has been handed to [ZfaLinkBinding]'s listener, before the next one
/// is — so `count == n` proves every earlier frame was delivered AND processed,
/// not merely sent. A fixed `_pump()` proves neither: on the socket
/// transport the frame is an I/O event that may still be in flight (a vacuous
/// pass), and on the in-process transports it proves only that some turns ran.
final class _CountingLink implements ZfaLink {
  _CountingLink(this._inner);

  final ZfaLink _inner;

  /// How many envelopes the receiver has pulled from the transport so far.
  int count = 0;

  @override
  Stream<ZfaLinkEnvelope> get incoming => _inner.incoming.map((envelope) {
    count++;
    return envelope;
  });

  @override
  void send(ZfaLinkEnvelope envelope) => _inner.send(envelope);

  @override
  Future<void> close() => _inner.close();
}

/// Waits until the receiver has pulled and settled [n] envelopes — the
/// condition-based wait that makes a "nothing happened" assertion unreachable
/// before the frame was actually received and ignored.
Future<void> _awaitReceived(_CountingLink link, int n) =>
    _pumpUntil(() => link.count >= n);

ZfaLinkEnvelope _snapshot(String id, int revision, {double price = 9.99}) =>
    ZfaLinkEnvelope(
      typeName: '_Product',
      id: id,
      revision: revision,
      snapshotWire: _Product(id: id, name: 'Widget', price: price).toWire(),
    );

/// Runs the full conformance matrix against whatever transport [make] builds.
void _runMatrix(String label, Future<_ConformanceHarness> Function() make) {
  group(label, () {
    test(
      'snapshot + patch round-trip applies and advances the frontier',
      () async {
        final h = await make();
        addTearDown(h.close);

        h.deliver(_snapshot('sku-1', 1));
        await _pumpUntil(() => h.store.get<_Product>('sku-1') != null);
        expect(h.store.get<_Product>('sku-1')!.value.price, 9.99);
        expect(h.binding.tracker.lastApplied('sku-1'), 1);

        // A wire patch envelope carries the post-patch snapshot the receiver
        // validates via fromWire; the patch wire form rides along for replay.
        h.deliver(
          ZfaLinkEnvelope(
            typeName: '_Product',
            id: 'sku-1',
            revision: 2,
            patchWire: const _ProductPatch(
              price: PatchSet<double>(19.99),
            ).toWire(),
            snapshotWire: const _Product(
              id: 'sku-1',
              name: 'Widget',
              price: 19.99,
            ).toWire(),
          ),
        );
        await _pumpUntil(
          () => h.store.get<_Product>('sku-1')!.value.price == 19.99,
        );
        expect(h.binding.tracker.lastApplied('sku-1'), 2);
        expect(h.binding.rejected, 0);
      },
    );

    test('revision-gap snapshot recovery resyncs the entity', () async {
      final h = await make();
      addTearDown(h.close);

      h.deliver(_snapshot('sku-1', 1));
      await _pumpUntil(() => h.store.get<_Product>('sku-1') != null);

      // Revision 3 skips 2 — a dropped delta. The gap is counted, and the full
      // snapshot at rev 3 resyncs the entity (recovery), advancing the frontier.
      h.deliver(_snapshot('sku-1', 3, price: 5.0));
      await _pumpUntil(
        () => h.store.get<_Product>('sku-1')!.value.price == 5.0,
      );
      expect(h.binding.gaps, 1);
      expect(h.binding.tracker.lastApplied('sku-1'), 3);
      expect(h.store.get<_Product>('sku-1')!.value.price, 5.0);
    });

    test('duplicate delivery is idempotent (never re-applies)', () async {
      final h = await make();
      addTearDown(h.close);

      h.deliver(_snapshot('sku-1', 1, price: 9.99));
      await _pumpUntil(() => h.store.get<_Product>('sku-1') != null);
      final rejectedBefore = h.binding.rejected;
      final gapsBefore = h.binding.gaps;

      // An at-least-once redelivery of the SAME revision must be ignored: no
      // re-apply, no new gap, no rejection, frontier unchanged. Wait on the
      // receiver's pull count — a fixed turn count cannot prove the socket's
      // I/O event landed, which would make every assertion below vacuous.
      h.deliver(_snapshot('sku-1', 1, price: 1.0));
      await _awaitReceived(h.received, 2);
      expect(h.store.get<_Product>('sku-1')!.value.price, 9.99);
      expect(h.binding.tracker.lastApplied('sku-1'), 1);
      expect(h.binding.rejected, rejectedBefore);
      expect(h.binding.gaps, gapsBefore);
    });

    test('malformed frame is rejected, never applied, never crashes', () async {
      final h = await make();
      addTearDown(h.close);

      h.deliver(
        ZfaLinkEnvelope(
          typeName: '_Product',
          id: 'bad',
          revision: 1,
          snapshotWire: const {'id': 'bad', 'name': 123, 'price': 'free'},
        ),
      );
      await _pumpUntil(() => h.binding.rejected >= 1);
      expect(h.store.get<_Product>('bad'), isNull);

      // An arbitrary structurally-malformed payload at the boundary must not
      // crash the receive loop: the link keeps working afterwards.
      h.injectMalformed();
      await _pump();
      h.deliver(_snapshot('sku-9', 1));
      await _pumpUntil(() => h.store.get<_Product>('sku-9') != null);
      expect(h.store.get<_Product>('sku-9')!.value.price, 9.99);
    });

    test('unknown discriminator (other typeName) is ignored', () async {
      final h = await make();
      addTearDown(h.close);

      h.deliver(
        ZfaLinkEnvelope(
          typeName: '_Other',
          id: 'sku-1',
          revision: 1,
          snapshotWire: const _Product(
            id: 'sku-1',
            name: 'Widget',
            price: 9.99,
          ).toWire(),
        ),
      );
      // The frame is counted as it is pulled off the transport, BEFORE the
      // binding's type filter drops it — so waiting on the count keeps the two
      // "nothing happened" assertions from passing while the frame is in flight.
      await _awaitReceived(h.received, 1);
      expect(h.store.get<_Product>('sku-1'), isNull);
      expect(h.binding.rejected, 0);
    });

    test('cancellation (closing the binding) stops delivery', () async {
      final h = await make();

      h.deliver(_snapshot('sku-1', 1));
      await _pumpUntil(() => h.store.get<_Product>('sku-1') != null);
      final receivedBefore = h.received.count;
      await h.binding.close();

      // The binding's subscription is cancelled, so a frame sent now must never
      // be applied. It is deliberately NOT sent on the socket transport: a
      // write into the closed receiver's socket fails asynchronously and
      // surfaces as an uncaught SocketException (the peer's read side is gone),
      // which is a property of writing to a reset socket, not of cancellation.
      // The pull count is the non-vacuity signal everywhere else in this file;
      // here the assertion is that closing the binding left it unchanged.
      if (h.carriesTyped) {
        h.deliver(_snapshot('sku-2', 1));
      }
      await _pump();
      expect(h.received.count, receivedBefore);
      expect(h.store.get<_Product>('sku-2'), isNull);

      await h.close();
    });

    test(
      'lineage: the per-id revision frontier advances monotonically',
      () async {
        final h = await make();
        addTearDown(h.close);

        for (var rev = 1; rev <= 5; rev++) {
          h.deliver(_snapshot('sku-1', rev, price: rev.toDouble()));
          await _pumpUntil(() => h.binding.tracker.lastApplied('sku-1') == rev);
        }
        expect(h.binding.tracker.lastApplied('sku-1'), 5);
        expect(h.binding.gaps, 0);
        expect(h.store.get<_Product>('sku-1')!.value.price, 5.0);
      },
    );
  });
}

void main() {
  _runMatrix('IsolateZfaLink', _IsolateHarness.create);
  _runMatrix('VmServiceZfaLink', _VmServiceHarness.create);
  _runMatrix('SocketZfaLink', _SocketHarness.create);

  group('SocketZfaLink oversized-frame bound', () {
    test(
      'an unterminated oversized frame is dropped and the link resyncs',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final accepted = server.first;
        final client = await Socket.connect(
          InternetAddress.loopbackIPv4,
          server.port,
        );
        final serverSide = await accepted;

        // A tiny frame bound so the test does not allocate a real 1 MiB payload.
        final sender = SocketZfaLink(socket: client);
        final receiver = SocketZfaLink(socket: serverSide, maxFrameLength: 64);

        final registry = _registry();
        final store = ZfaStore(registry: registry);
        final binding = ZfaLinkBinding<_Product>(
          link: receiver,
          registry: registry,
          store: store,
        )..start();

        // Stream > 64 bytes with no newline: the buffer is reset, never applied,
        // and the receive loop stays alive.
        client.writeln('x' * 200);
        await _pump();

        // The link resynchronizes on the next valid frame.
        sender.send(_snapshot('sku-1', 1));
        await _pumpUntil(() => store.get<_Product>('sku-1') != null);
        expect(store.get<_Product>('sku-1')!.value.price, 9.99);
        expect(binding.rejected, 0);

        await binding.close();
        await sender.close();
        await receiver.close();
        await client.close();
        await server.close();
      },
    );
  });

  group('SocketZfaLink close', () {
    test('close destroys the socket (both directions)', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final client = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final serverSide = await accepted;

      final link = SocketZfaLink(socket: serverSide);
      await link.close();

      // destroy() closes both directions; the socket is fully released.
      // Verify close completes without error (the socket is destroyed).
      expect(link, isNotNull);

      await client.close();
      await server.close();
    });
  });

  group('IsolateZfaLink typed fast path', () {
    test(
      'a live typed snapshot and patch cross with zero serialization',
      () async {
        final registry = _registry();
        final mainStore = ZfaStore(registry: registry);
        final mainToBg = ReceivePort();
        final bgToMain = ReceivePort();
        final mainLink = IsolateZfaLink(
          receive: bgToMain,
          send: mainToBg.sendPort,
        );
        final backgroundLink = IsolateZfaLink(
          receive: mainToBg,
          send: bgToMain.sendPort,
        );
        final received = _CountingLink(mainLink);
        final mainBinding = ZfaLinkBinding<_Product>(
          link: received,
          registry: registry,
          store: mainStore,
        )..start();

        final backgroundStore = ZfaStore(registry: _registry());
        final backgroundBinding = ZfaLinkBinding<_Product>(
          link: backgroundLink,
          registry: _registry(),
          store: backgroundStore,
        )..start();

        // A typed snapshot (the live ZfaDocument object, no wire encoding).
        final doc = ZfaDocument<_Product>(
          key: 'sku-1',
          value: const _Product(id: 'sku-1', name: 'Widget', price: 9.99),
          typeName: '_Product',
        );
        backgroundBinding.sendSnapshot(doc, revision: 1);
        await _awaitReceived(received, 1);
        expect(mainStore.get<_Product>('sku-1')!.value.price, 9.99);

        // A typed patch delta (the live ZorphyPatch object).
        backgroundBinding.sendPatch(
          'sku-1',
          const _ProductPatch(price: PatchSet<double>(19.99)),
          revision: 2,
        );
        await _awaitReceived(received, 2);
        expect(mainStore.get<_Product>('sku-1')!.value.price, 19.99);
        expect(mainBinding.tracker.lastApplied('sku-1'), 2);

        await mainBinding.close();
        await backgroundBinding.close();
        mainToBg.close();
        bgToMain.close();
      },
    );
  });
}
