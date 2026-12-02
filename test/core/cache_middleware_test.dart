import 'dart:async';

import 'package:test/test.dart';
import 'package:zuraffa_core/src/core/cache_sync/cache_policy.dart';
import 'package:zuraffa_core/src/core/cache_sync/zfa_persistence_adapter.dart';
import 'package:zuraffa_core/src/core/failure.dart';
import 'package:zuraffa_core/src/core/middleware/cache_and_persistence_middleware.dart';
import 'package:zuraffa_core/src/core/middleware/zfa_middleware.dart';
import 'package:zuraffa_core/src/core/result.dart';
import 'package:zuraffa_core/src/core/store/zfa_store.dart';
import 'package:zuraffa_core/src/core/store/zfa_type_registry.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';

// ZFA-010 (issue #2158): @ZorphyUnion CachePolicy, ZfaPersistenceAdapter and
// CacheAndPersistenceMiddleware. The middleware hydrates a ZfaStore from a
// ZfaPersistenceAdapter and resolves fetches through the CachePolicy union:
//
//  - networkOnly            — always fetch fresh, never serve cache;
//  - cacheFirst             — serve cached Ok(cached), fetch only on a miss;
//  - staleWhileRevalidate   — serve cached Ok(cached) immediately and refresh
//                             ZfaStore in background via ZfaContext.background;
//  - offlineFirst           — serve cache, fall back to network on a miss,
//                             never prefer the network.
//
// The entity fixture below is hand-written @ZorphyEntity-shaped code (the
// ZFA-008 idiom) so the middleware's descriptor-driven contract is exercised
// without a code-generation round-trip.

class _Product implements ZorphyEntityBase<String> {
  const _Product({required this.id, required this.name});

  final String id;
  final String name;

  _Product copyWith({String? id, String? name}) =>
      _Product(id: id ?? this.id, name: name ?? this.name);

  Map<String, Object?> toWire() => {'id': id, 'name': name};

  static ZorphyBoundaryResult<_Product> fromWire(Map<String, Object?> raw) {
    final id = raw['id'];
    final name = raw['name'];
    if (id is! String || name is! String) {
      return BoundaryErr<_Product>(
        targetType: '_Product',
        violations: const [],
      );
    }
    return BoundaryOk<_Product>(_Product(id: id, name: name));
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
  const _ProductPatch({this.name = const PatchUnchanged<String>()});

  final PatchValue<String> name;

  static _ProductPatch diff(_Product previous, _Product next) => _ProductPatch(
    name: previous.name == next.name
        ? const PatchUnchanged<String>()
        : PatchSet<String>(next.name),
  );

  @override
  bool get isEmpty => name.isUnchanged;

  @override
  bool get isNotEmpty => !isEmpty;

  @override
  _Product apply(_Product target) {
    if (isEmpty) return target;
    var result = target;
    name.fold(() {}, (v) => result = result.copyWith(name: v));
    return result;
  }

  @override
  ZorphyPatch<_Product> compose(covariant ZorphyPatch<_Product> next) {
    if (next is! _ProductPatch) return next;
    if (next.isEmpty) return this;
    if (isEmpty) return next;
    return _ProductPatch(name: next.name.isSet ? next.name : name);
  }

  @override
  ZorphyPatch<_Product> invert(_Product before) => _ProductPatch(
    name: name.isSet
        ? PatchSet<String>(before.name)
        : const PatchUnchanged<String>(),
  );

  @override
  Map<String, Object?> toWire() => switch (name) {
    PatchSet<String>(:final value) => {'name': value},
    _ => <String, Object?>{},
  };
}

/// A fetch intent the middleware pipeline runs against.
class _FetchProduct {
  const _FetchProduct(this.id);

  final String id;
}

/// An in-memory persistence adapter recording every persisted wire document,
/// with per-type TTL timestamps the tests can drive through a virtual clock.
final class _MemoryAdapter extends ZfaPersistenceAdapter {
  _MemoryAdapter({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<Type, Map<String, Map<String, Object?>>> _wires = {};
  final Map<Type, Map<String, int>> _storedAt = {};

  /// Completes on the next [persist] call, then clears — a deterministic
  /// signal a test can await instead of a wall-clock delay for a background
  /// write to land.
  Completer<void>? nextPersist;

  /// The virtual TTL horizon used by the test adapter's validity records.
  Duration ttl = const Duration(minutes: 5);

  @override
  Future<void> persist(Type entityType, Map<String, Object?> document) async {
    final key = (document['id'] as String?) ?? '';
    (_wires[entityType] ??= {})[key] = Map<String, Object?>.of(document);
    (_storedAt[entityType] ??= {})[key] = _clock().millisecondsSinceEpoch;
    final signal = nextPersist;
    if (signal != null) {
      nextPersist = null;
      signal.complete();
    }
  }

  @override
  Future<Map<String, Object?>?> load(Type entityType, String id) async {
    final wire = _wires[entityType]?[id];
    if (wire == null) return null;
    final storedAt = _storedAt[entityType]?[id];
    if (storedAt == null) return null;
    final age = _clock().millisecondsSinceEpoch - storedAt;
    if (age > ttl.inMilliseconds) {
      return null; // expired
    }
    return wire;
  }

  @override
  Future<List<Map<String, Object?>>> loadAll(Type entityType) async {
    final bucket = _wires[entityType];
    if (bucket == null) return const [];
    final out = <Map<String, Object?>>[];
    for (final id in bucket.keys.toList()) {
      final wire = await load(entityType, id);
      if (wire != null) out.add(wire);
    }
    return out;
  }

  @override
  Future<void> remove(Type entityType, String id) async {
    _wires[entityType]?.remove(id);
    _storedAt[entityType]?.remove(id);
  }

  @override
  Future<void> clear(Type entityType) async {
    _wires.remove(entityType);
    _storedAt.remove(entityType);
  }
}

/// A controllable network fetcher: returns queued entities, records calls,
/// and can be made to fail.
final class _Network {
  final Map<String, _Product> _responses = {};
  final List<_FetchProduct> calls = [];
  Object? failure;

  void queue(_Product product) => _responses[product.id] = product;

  Future<_Product> fetch(_FetchProduct intent) async {
    calls.add(intent);
    final error = failure;
    if (error != null) throw error;
    final response = _responses[intent.id];
    if (response == null) {
      throw StateError('no queued response for ${intent.id}');
    }
    return response;
  }
}

/// Builds a middleware over the fixture entities with the given policy.
CacheAndPersistenceMiddleware<_FetchProduct, _Product> _middleware({
  required ZfaCachePolicy policy,
  required _MemoryAdapter adapter,
  required _Network network,
  required ZfaStore store,
}) {
  return CacheAndPersistenceMiddleware<_FetchProduct, _Product>(
    policy: policy,
    adapter: adapter,
    store: store,
    registry: registryOf(),
    entityType: _Product,
    descriptor: _Product.descriptor,
    fetch: network.fetch,
    entityKeyOf: (intent) => intent.id,
  );
}

ZfaTypeRegistry registryOf() =>
    ZfaTypeRegistry()..register<_Product>(_Product.descriptor);

void main() {
  group('ZfaCachePolicy union (ZFA-010)', () {
    test('exposes exactly the four documented variants', () {
      final policies = <ZfaCachePolicy>[
        ZfaCachePolicy.networkOnly(),
        ZfaCachePolicy.cacheFirst(),
        ZfaCachePolicy.staleWhileRevalidate(),
        ZfaCachePolicy.offlineFirst(),
      ];
      expect(policies, hasLength(4));
      final labels = policies
          .map(
            (p) => p.when(
              zfaCachePolicyNetworkOnly: (_) => 'networkOnly',
              zfaCachePolicyCacheFirst: (_) => 'cacheFirst',
              zfaCachePolicyStaleWhileRevalidate: (_) => 'staleWhileRevalidate',
              zfaCachePolicyOfflineFirst: (_) => 'offlineFirst',
            ),
          )
          .toList();
      expect(labels, [
        'networkOnly',
        'cacheFirst',
        'staleWhileRevalidate',
        'offlineFirst',
      ]);
    });

    test('variants are equal within a kind and distinct across kinds', () {
      expect(ZfaCachePolicy.cacheFirst(), ZfaCachePolicy.cacheFirst());
      expect(ZfaCachePolicy.networkOnly(), isNot(ZfaCachePolicy.cacheFirst()));
    });
  });

  group('ZfaPersistenceAdapter contract', () {
    test('round-trips an entity through the descriptor wire codec', () async {
      final adapter = _MemoryAdapter();
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      final product = const _Product(id: 'p1', name: 'original');

      store.upsert(product);
      await adapter.persistEntity(
        store: store,
        registry: registry,
        entity: product,
      );

      final wire = await adapter.load(_Product, 'p1');
      expect(wire, isNotNull);
      expect(wire!['name'], 'original');

      final hydrated = await adapter.hydrate<_Product>(
        registry: registry,
        store: store,
      );
      expect(hydrated, hasLength(1));
      expect(store.get<_Product>('p1')?.value.name, 'original');
    });

    test('remove and clear drop stored documents', () async {
      final adapter = _MemoryAdapter();
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      store.upsert(const _Product(id: 'p1', name: 'a'));
      await adapter.persistEntity(
        store: store,
        registry: registry,
        entity: const _Product(id: 'p1', name: 'a'),
      );

      await adapter.remove(_Product, 'p1');
      expect(await adapter.load(_Product, 'p1'), isNull);

      await adapter.persistEntity(
        store: store,
        registry: registry,
        entity: const _Product(id: 'p2', name: 'b'),
      );
      await adapter.clear(_Product);
      expect(await adapter.loadAll(_Product), isEmpty);
    });
  });

  group('CacheAndPersistenceMiddleware', () {
    test(
      'hydrates the store from the adapter before the first dispatch',
      () async {
        final adapter = _MemoryAdapter();
        final registry = registryOf();
        final store = ZfaStore(registry: registry);
        final network = _Network();

        // A document persisted by an earlier session.
        await adapter.persistEntity(
          store: store,
          registry: registry,
          entity: const _Product(id: 'p1', name: 'persisted'),
        );

        final mw = _middleware(
          policy: ZfaCachePolicy.cacheFirst(),
          adapter: adapter,
          network: network,
          store: store,
        );

        final ctx = ZfaMiddlewareContext(
          useCaseName: 'fetchProduct',
          timestamp: DateTime.now(),
        );
        final result = await mw.intercept(const _FetchProduct('p1'), ctx, (
          intent,
          ctx,
        ) async {
          return Result<_Product, AppFailure>.success(
            await network.fetch(intent),
          );
        });

        expect(store.get<_Product>('p1')?.value.name, 'persisted');
        result.fold(
          (value) => expect(value.name, 'persisted'),
          (error) => fail('expected success, got $error'),
        );
        expect(
          network.calls,
          isEmpty,
          reason: 'cacheFirst must not hit network',
        );
      },
    );

    test('cacheFirst serves cached and never fetches on a hit', () async {
      final adapter = _MemoryAdapter();
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      final network = _Network();
      network.queue(const _Product(id: 'p1', name: 'fresh'));

      await adapter.persistEntity(
        store: store,
        registry: registry,
        entity: const _Product(id: 'p1', name: 'cached'),
      );

      final mw = _middleware(
        policy: ZfaCachePolicy.cacheFirst(),
        adapter: adapter,
        network: network,
        store: store,
      );
      final ctx = ZfaMiddlewareContext(
        useCaseName: 'fetchProduct',
        timestamp: DateTime.now(),
      );

      final result = await mw.intercept(
        const _FetchProduct('p1'),
        ctx,
        (intent, ctx) async =>
            Result<_Product, AppFailure>.success(await network.fetch(intent)),
      );

      result.fold(
        (value) => expect(value.name, 'cached'),
        (error) => fail('expected cached success, got $error'),
      );
      expect(network.calls, isEmpty);
    });

    test('cacheFirst falls back to network on a cache miss', () async {
      final adapter = _MemoryAdapter();
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      final network = _Network();
      network.queue(const _Product(id: 'p1', name: 'fresh'));

      final mw = _middleware(
        policy: ZfaCachePolicy.cacheFirst(),
        adapter: adapter,
        network: network,
        store: store,
      );
      final ctx = ZfaMiddlewareContext(
        useCaseName: 'fetchProduct',
        timestamp: DateTime.now(),
      );

      final result = await mw.intercept(
        const _FetchProduct('p1'),
        ctx,
        (intent, ctx) async =>
            Result<_Product, AppFailure>.success(await network.fetch(intent)),
      );

      result.fold(
        (value) => expect(value.name, 'fresh'),
        (error) => fail('expected fresh success, got $error'),
      );
      expect(network.calls, hasLength(1));
      expect(store.get<_Product>('p1')?.value.name, 'fresh');
    });

    test('staleWhileRevalidate returns cached immediately and revalidates '
        'ZfaStore in background', () async {
      final adapter = _MemoryAdapter();
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      final network = _Network();
      network.queue(const _Product(id: 'p1', name: 'fresh'));

      await adapter.persistEntity(
        store: store,
        registry: registry,
        entity: const _Product(id: 'p1', name: 'stale'),
      );

      // Arm the signal AFTER the seed persist so it fires only for the
      // background revalidation's write — no wall-clock delay needed.
      final backgroundPersisted = Completer<void>();
      adapter.nextPersist = backgroundPersisted;

      final mw = _middleware(
        policy: ZfaCachePolicy.staleWhileRevalidate(),
        adapter: adapter,
        network: network,
        store: store,
      );
      final ctx = ZfaMiddlewareContext(
        useCaseName: 'fetchProduct',
        timestamp: DateTime.now(),
      );

      final result = await mw.intercept(
        const _FetchProduct('p1'),
        ctx,
        (intent, ctx) async =>
            Result<_Product, AppFailure>.success(await network.fetch(intent)),
      );

      // Immediate Ok(cached).
      result.fold(
        (value) => expect(value.name, 'stale'),
        (error) => fail('expected stale-cached success, got $error'),
      );

      // The background revalidation refreshes ZfaStore and persists. The
      // caller was already answered above; await the adapter's persist signal
      // so this test is deterministic under load (no fixed wall-clock delay).
      await backgroundPersisted.future;
      expect(store.get<_Product>('p1')?.value.name, 'fresh');
      final persisted = await adapter.load(_Product, 'p1');
      expect(persisted?['name'], 'fresh');
    });

    test(
      'staleWhileRevalidate falls back to a synchronous fetch on a miss',
      () async {
        final adapter = _MemoryAdapter();
        final registry = registryOf();
        final store = ZfaStore(registry: registry);
        final network = _Network();
        network.queue(const _Product(id: 'p1', name: 'fresh'));

        final mw = _middleware(
          policy: ZfaCachePolicy.staleWhileRevalidate(),
          adapter: adapter,
          network: network,
          store: store,
        );
        final ctx = ZfaMiddlewareContext(
          useCaseName: 'fetchProduct',
          timestamp: DateTime.now(),
        );

        final result = await mw.intercept(
          const _FetchProduct('p1'),
          ctx,
          (intent, ctx) async =>
              Result<_Product, AppFailure>.success(await network.fetch(intent)),
        );

        result.fold(
          (value) => expect(value.name, 'fresh'),
          (error) => fail('expected fetched success, got $error'),
        );
        expect(network.calls, hasLength(1));
      },
    );

    test(
      'offlineFirst serves cache without network and fetches only on a miss',
      () async {
        final adapter = _MemoryAdapter();
        final registry = registryOf();
        final store = ZfaStore(registry: registry);
        final network = _Network();
        network.queue(const _Product(id: 'p1', name: 'fresh'));

        await adapter.persistEntity(
          store: store,
          registry: registry,
          entity: const _Product(id: 'p1', name: 'cached'),
        );

        final mw = _middleware(
          policy: ZfaCachePolicy.offlineFirst(),
          adapter: adapter,
          network: network,
          store: store,
        );
        final ctx = ZfaMiddlewareContext(
          useCaseName: 'fetchProduct',
          timestamp: DateTime.now(),
        );

        final hit = await mw.intercept(
          const _FetchProduct('p1'),
          ctx,
          (intent, ctx) async =>
              Result<_Product, AppFailure>.success(await network.fetch(intent)),
        );
        hit.fold(
          (value) => expect(value.name, 'cached'),
          (error) => fail('expected cached success, got $error'),
        );
        expect(network.calls, isEmpty);

        // Clear the cache to force a miss: offlineFirst still goes to the
        // network (offline-first means cache first, not cache only).
        await adapter.clear(_Product);
        store.remove<_Product>('p1');
        final missAfterClear = await mw.intercept(
          const _FetchProduct('p1'),
          ZfaMiddlewareContext(useCaseName: 'x', timestamp: DateTime.now()),
          (intent, ctx) async =>
              Result<_Product, AppFailure>.success(await network.fetch(intent)),
        );
        missAfterClear.fold(
          (value) => expect(value.name, 'fresh'),
          (error) =>
              fail('expected fetched success after cache clear, got $error'),
        );
      },
    );

    test('networkOnly always fetches fresh and refreshes the cache', () async {
      final adapter = _MemoryAdapter();
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      final network = _Network();
      network.queue(const _Product(id: 'p1', name: 'v1'));

      await adapter.persistEntity(
        store: store,
        registry: registry,
        entity: const _Product(id: 'p1', name: 'old'),
      );

      final mw = _middleware(
        policy: ZfaCachePolicy.networkOnly(),
        adapter: adapter,
        network: network,
        store: store,
      );
      final ctx = ZfaMiddlewareContext(
        useCaseName: 'fetchProduct',
        timestamp: DateTime.now(),
      );

      final result = await mw.intercept(
        const _FetchProduct('p1'),
        ctx,
        (intent, ctx) async =>
            Result<_Product, AppFailure>.success(await network.fetch(intent)),
      );

      result.fold(
        (value) => expect(value.name, 'v1'),
        (error) => fail('expected fresh success, got $error'),
      );
      expect(network.calls, hasLength(1));
      expect(store.get<_Product>('p1')?.value.name, 'v1');
      expect((await adapter.load(_Product, 'p1'))?['name'], 'v1');
    });

    test('maps a network failure to a Result.failure variant', () async {
      final adapter = _MemoryAdapter();
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      final network = _Network();
      network.failure = AppFailure.network(message: 'boom');

      final mw = _middleware(
        policy: ZfaCachePolicy.networkOnly(),
        adapter: adapter,
        network: network,
        store: store,
      );
      final ctx = ZfaMiddlewareContext(
        useCaseName: 'fetchProduct',
        timestamp: DateTime.now(),
      );

      final result = await mw.intercept(
        const _FetchProduct('p1'),
        ctx,
        (intent, ctx) async =>
            Result<_Product, AppFailure>.success(await network.fetch(intent)),
      );

      expect(result.isFailure, isTrue);
      result.fold(
        (value) => fail('expected failure'),
        (error) => expect(error.message, 'boom'),
      );
    });

    test('TTL expiry: a cached document past its TTL is not served', () async {
      var now = DateTime(2026, 1, 1, 12);
      final adapter = _MemoryAdapter(clock: () => now);
      final registry = registryOf();
      final store = ZfaStore(registry: registry);
      final network = _Network();
      network.queue(const _Product(id: 'p1', name: 'fresh'));

      await adapter.persistEntity(
        store: store,
        registry: registry,
        entity: const _Product(id: 'p1', name: 'stale'),
      );

      final mw = _middleware(
        policy: ZfaCachePolicy.cacheFirst(),
        adapter: adapter,
        network: network,
        store: store,
      );
      ZfaMiddlewareContext ctxOf() => ZfaMiddlewareContext(
        useCaseName: 'fetchProduct',
        timestamp: DateTime.now(),
      );

      // Within TTL: served from cache.
      final within = await mw.intercept(
        const _FetchProduct('p1'),
        ctxOf(),
        (intent, ctx) async =>
            Result<_Product, AppFailure>.success(await network.fetch(intent)),
      );
      within.fold(
        (value) => expect(value.name, 'stale'),
        (error) => fail('expected cached success, got $error'),
      );
      expect(network.calls, isEmpty);

      // Past TTL (10 minutes later): cache misses, network serves.
      now = now.add(const Duration(minutes: 10));
      final past = await mw.intercept(
        const _FetchProduct('p1'),
        ctxOf(),
        (intent, ctx) async =>
            Result<_Product, AppFailure>.success(await network.fetch(intent)),
      );
      past.fold(
        (value) => expect(value.name, 'fresh'),
        (error) => fail('expected fresh success, got $error'),
      );
      expect(network.calls, hasLength(1));
    });
  });
}
