// Test fixture for the persistence axis (ZFA-003, issue #2327).
//
// The adapters under `lib/src/persistence/` are generic over a
// `ZorphyEntityDescriptor`, so they are exercised through one real generated
// entity (`fixtures/product.dart`, a zorphy v3 `@ZorphyEntity` with
// `schemaVersion: 2` and a `migrateWire` upcaster) plus a descriptor wrapper
// that throws on demand, which is the only way an in-memory store's failure
// branches are reachable.

import 'dart:convert';

import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import 'product.dart';

export 'product.dart';

/// A `Product` with the given identity, named after it so a list is readable.
Product product(String id, {String? name, double price = 1.5}) {
  return Product.fromTrusted(id: id, name: name ?? 'product-$id', price: price);
}

/// A store seeded with [descriptors], defaulting to the fixture entity alone.
ZfaStore newStore([List<ZorphyEntityDescriptor>? descriptors]) {
  return ZfaStore(
    registry: ZfaTypeRegistry(
      descriptors ?? <ZorphyEntityDescriptor>[Product.descriptor],
    ),
  );
}

/// A v1 wire payload — the shape a v1-era host persisted: `title` instead of
/// `name`, `priceCents` instead of `price`, and an explicit `schemaVersion`.
Map<String, Object?> v1Wire(
  String id, {
  String title = 'legacy',
  int priceCents = 250,
}) {
  return <String, Object?>{
    'schemaVersion': 1,
    'id': id,
    'title': title,
    'priceCents': priceCents,
  };
}

/// A current-version wire payload.
Map<String, Object?> currentWire(
  String id, {
  String name = 'current',
  double price = 9.99,
}) {
  return Product.fromTrusted(id: id, name: name, price: price).toWire();
}

/// A `PersistentStoreRows` that keeps rows in memory, records calls and can be
/// armed to throw on a single operation.
///
/// Recording is asymmetric by design: [rows] records the read before checking
/// [throwOnRows], while [put] and [erase] throw before recording when
/// [throwOnPut] / [throwOnErase] is set. An empty [puts] or [erases] log is
/// therefore not proof that the adapter never attempted the write.
final class FakePersistentRows implements PersistentStoreRows {
  FakePersistentRows({Map<String, Map<String, Map<String, Object?>>>? seed}) {
    if (seed != null) {
      for (final entry in seed.entries) {
        _rows[entry.key] = <String, Map<String, Object?>>{
          for (final row in entry.value.entries) jsonEncode(row.key): row.value,
        };
      }
    }
  }

  final Map<String, Map<String, Map<String, Object?>>> _rows =
      <String, Map<String, Map<String, Object?>>>{};

  /// Every `(collection, key, row)` written, in call order.
  final List<(String, Object, Map<String, Object?>)> puts =
      <(String, Object, Map<String, Object?>)>[];

  /// Every `(collection, key)` erased, in call order.
  final List<(String, Object)> erases = <(String, Object)>[];

  /// Collections `rows` was asked for, in call order.
  final List<String> reads = <String>[];

  Object? throwOnRows;

  Object? throwOnPut;

  Object? throwOnErase;

  @override
  Future<List<Map<String, Object?>>> rows(String collection) async {
    reads.add(collection);
    final failure = throwOnRows;
    if (failure != null) throw failure;
    return List<Map<String, Object?>>.unmodifiable(
      (_rows[collection] ?? const <String, Map<String, Object?>>{}).values,
    );
  }

  @override
  Future<void> put(
    String collection,
    Object key,
    Map<String, Object?> row,
  ) async {
    final failure = throwOnPut;
    if (failure != null) throw failure;
    puts.add((collection, key, row));
    _rows.putIfAbsent(
      collection,
      () => <String, Map<String, Object?>>{},
    )[jsonEncode(key)] = row;
  }

  @override
  Future<bool> erase(String collection, Object key) async {
    final failure = throwOnErase;
    if (failure != null) throw failure;
    erases.add((collection, key));
    final bucket = _rows[collection];
    if (bucket == null) return false;
    return bucket.remove(jsonEncode(key)) != null;
  }

  /// The persisted row for [key] in [collection], or `null`.
  Map<String, Object?>? row(String collection, Object key) {
    return _rows[collection]?[jsonEncode(key)];
  }
}

/// A `ZorphyEntityDescriptor<Product>` that delegates to the generated one and
/// throws from a chosen seam, so the adapters' failure branches run.
final class FaultyProductDescriptor implements ZorphyEntityDescriptor<Product> {
  FaultyProductDescriptor._();

  /// Throws from [principalKeyOf]; every other seam delegates to
  /// [Product.descriptor].
  factory FaultyProductDescriptor.principalKeyOf([Object? error]) {
    return FaultyProductDescriptor._().._principalKeyOfError = error ?? _boom;
  }

  /// Records every map passed to [fromWire] and throws from no seam.
  factory FaultyProductDescriptor.recording() {
    return FaultyProductDescriptor._();
  }

  /// Throws from [applyPatch].
  factory FaultyProductDescriptor.applyPatch([Object? error]) {
    return FaultyProductDescriptor._().._applyPatchError = error ?? _boom;
  }

  /// Throws from [toWire].
  factory FaultyProductDescriptor.toWire([Object? error]) {
    return FaultyProductDescriptor._().._toWireError = error ?? _boom;
  }

  /// Throws from [typeName] — the seam a store reads before any per-entity
  /// work, so it is the only way a store operation fails before touching data.
  factory FaultyProductDescriptor.typeName([Object? error]) {
    return FaultyProductDescriptor._().._typeNameError = error ?? _boom;
  }

  static final StateError _boom = StateError('faulty descriptor');

  final ZorphyEntityDescriptor<Product> _delegate = Product.descriptor;

  /// Maps passed to [fromWire], in call order.
  final List<Map<String, Object?>> fromWireInputs = <Map<String, Object?>>[];

  Object? _principalKeyOfError;

  Object? _applyPatchError;

  Object? _toWireError;

  Object? _typeNameError;

  @override
  String get typeName {
    final failure = _typeNameError;
    if (failure != null) throw failure;
    return _delegate.typeName;
  }

  @override
  int get schemaVersion => _delegate.schemaVersion;

  // The composite-identity surface `zorphy_annotation` 3.3.5 added to the base
  // descriptor: the double delegates every seam, so it must forward these too.
  @override
  List<Field<Product, Object?>> get principalKeyFields =>
      _delegate.principalKeyFields;

  @override
  Map<String, Object?> encodeKey(Product entity) => _delegate.encodeKey(entity);

  @override
  ZorphyBoundaryResult<void> validateKey(Product entity) =>
      _delegate.validateKey(entity);

  @override
  String keyDigest(Product entity) => _delegate.keyDigest(entity);

  @override
  Object? keyComponent(Product entity, String field) =>
      _delegate.keyComponent(entity, field);

  @override
  Map<String, Object?> Function(Map<String, Object?> _, int _)?
  get migrateWire => _delegate.migrateWire;

  @override
  Field<Product, Object?> get principalKeyField => _delegate.principalKeyField;

  @override
  List<Field<Product, Object?>> get fields => _delegate.fields;

  @override
  ZorphyPatch<Product> diff(Product previous, Product next) {
    return _delegate.diff(previous, next);
  }

  @override
  Product applyPatch(Product entity, ZorphyPatch<Product> patch) {
    final failure = _applyPatchError;
    if (failure != null) throw failure;
    return _delegate.applyPatch(entity, patch);
  }

  @override
  Map<String, Object?> toWire(Product entity) {
    final failure = _toWireError;
    if (failure != null) throw failure;
    return _delegate.toWire(entity);
  }

  @override
  ZorphyBoundaryResult<Product> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    fromWireInputs.add(raw);
    return _delegate.fromWire(raw, mode: mode);
  }

  @override
  Object principalKeyOf(Product entity) {
    final failure = _principalKeyOfError;
    if (failure != null) throw failure;
    return _delegate.principalKeyOf(entity);
  }

  @override
  Field<Product, Object?>? fieldByPath(String jsonPointer) {
    return _delegate.fieldByPath(jsonPointer);
  }

  @override
  Set<String> conflictingPaths(ZorphyPatch<Product> a, ZorphyPatch<Product> b) {
    return _delegate.conflictingPaths(a, b);
  }

  @override
  ZorphyPatch<Product> composePatches(
    ZorphyPatch<Product> base,
    ZorphyPatch<Product> next,
  ) {
    return _delegate.composePatches(base, next);
  }
}
