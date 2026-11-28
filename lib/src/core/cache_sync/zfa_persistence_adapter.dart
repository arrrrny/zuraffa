import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../store/zfa_store.dart';
import '../store/zfa_type_registry.dart';

/// Reflection-free persistence seam for [ZfaStore] hydration (v8, ZFA-010).
///
/// A [ZfaPersistenceAdapter] stores entities as descriptor wire maps
/// (`descriptor.toWire`) keyed by entity type and principal key, and loads
/// them back through the descriptor's trust-boundary codec
/// (`descriptor.fromWire`). It never names a concrete entity: every read and
/// write flows through the registered [ZorphyEntityDescriptor], so the same
/// adapter serves any `@ZorphyEntity` under Dart AOT with zero reflection.
///
/// The TTL question is deliberately left to the implementation: an adapter
/// that persists with a TTL returns `null` from [load]/[loadAll] for a
/// document past its horizon, which the middleware reads as a cache miss.
///
/// ```dart
/// final adapter = HivePersistenceAdapter(box: Hive.box('zfa_store'));
/// await adapter.persistEntity(store: store, registry: registry, entity: product);
/// final hydrated = await adapter.hydrate<Product>(registry: registry, store: store);
/// ```
abstract class ZfaPersistenceAdapter {
  /// Persists [document] (a descriptor wire map) under [entityType].
  Future<void> persist(Type entityType, Map<String, Object?> document);

  /// Loads the wire map stored for [id], or `null` when absent (or expired).
  Future<Map<String, Object?>?> load(Type entityType, String id);

  /// Loads every stored wire map for [entityType] (expired ones excluded).
  Future<List<Map<String, Object?>>> loadAll(Type entityType);

  /// Removes the document stored for [id].
  Future<void> remove(Type entityType, String id);

  /// Removes every stored document for [entityType].
  Future<void> clear(Type entityType);

  /// Persists [entity] as its descriptor wire map, indexed by the principal
  /// key the registered descriptor reads.
  ///
  /// This is the store-shaped convenience over [persist]: the caller hands
  /// over a typed entity and the adapter widens it through the registry, so
  /// no call site ever renders a wire map by hand.
  Future<void> persistEntity<T extends ZorphyEntityBase<Object?>>({
    required ZfaStore store,
    required ZfaTypeRegistry registry,
    required T entity,
  }) async {
    final descriptor = registry.resolve<T>();
    final key = descriptor.principalKeyOf(entity).toString();
    // Render the wire map once and reuse it. The principal-key guard assumes
    // the descriptor emits the key under `principalKeyField.name`; if a
    // descriptor already emits it there, the spread carries it and no extra
    // key is inserted.
    final wire = descriptor.toWire(entity);
    await persist(T, <String, Object?>{
      ...wire,
      if (!wire.containsKey(descriptor.principalKeyField.name))
        descriptor.principalKeyField.name: key,
    });
  }

  /// Loads every stored wire map for [T], decodes each through the
  /// registered descriptor's trust-boundary codec, upserts the decoded
  /// entities into [store], and returns the hydrated entities in load order.
  ///
  /// A wire map that fails the boundary check is skipped, never thrown: a
  /// corrupt stored row is a data problem, not a hydration crash — the
  /// remaining rows still hydrate.
  Future<List<T>> hydrate<T extends ZorphyEntityBase<Object?>>({
    required ZfaTypeRegistry registry,
    required ZfaStore store,
  }) async {
    final descriptor = registry.resolve<T>();
    final wires = await loadAll(T);
    final hydrated = <T>[];
    for (final wire in wires) {
      final decoded = descriptor.fromWire(wire);
      final entity = switch (decoded) {
        BoundaryOk<T>(:final value) => value,
        _ => null,
      };
      if (entity == null) continue;
      store.upsert<T>(entity);
      hydrated.add(entity);
    }
    return hydrated;
  }
}
