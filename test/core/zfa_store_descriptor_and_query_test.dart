import 'dart:async';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// A hand-written `@ZorphyEntity`-shaped fixture for the ZFA-008 store tests.
///
/// The store operates purely on a [ZorphyEntityDescriptor<T>] and the
/// generated `<Entity>Fields` ([ZorphyField]) descriptors — never on
/// `runtimeType` or reflection. This fixture supplies both by hand so the
/// store's generic contract is exercised without a code-generation round-trip.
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
    this.id = const PatchUnchanged<String>(),
    this.name = const PatchUnchanged<String>(),
    this.price = const PatchUnchanged<double>(),
  });

  final PatchValue<String> id;
  final PatchValue<String> name;
  final PatchValue<double> price;

  static _ProductPatch diff(_Product previous, _Product next) {
    final patch = _ProductPatch(
      id: previous.id == next.id
          ? const PatchUnchanged<String>()
          : PatchSet<String>(next.id),
      name: previous.name == next.name
          ? const PatchUnchanged<String>()
          : PatchSet<String>(next.name),
      price: previous.price == next.price
          ? const PatchUnchanged<double>()
          : PatchSet<double>(next.price),
    );
    return patch;
  }

  @override
  bool get isEmpty => id.isUnchanged && name.isUnchanged && price.isUnchanged;

  @override
  bool get isNotEmpty => !isEmpty;

  @override
  _Product apply(_Product target) {
    if (isEmpty) return target;
    var result = target;
    id.fold(() {}, (v) => result = result.copyWith(id: v));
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
      id: next.id.isSet ? next.id : id,
      name: next.name.isSet ? next.name : name,
      price: next.price.isSet ? next.price : price,
    );
  }

  @override
  ZorphyPatch<_Product> invert(_Product before) => _ProductPatch(
    id: id.isSet ? PatchSet<String>(before.id) : const PatchUnchanged(),
    name: name.isSet ? PatchSet<String>(before.name) : const PatchUnchanged(),
    price: price.isSet
        ? PatchSet<double>(before.price)
        : const PatchUnchanged(),
  );

  @override
  Map<String, Object?> toWire() => {
    if (id case PatchSet<String>(:final value)) 'id': value,
    if (name case PatchSet<String>(:final value)) 'name': value,
    if (price case PatchSet<double>(:final value)) 'price': value,
  };
}

/// A value-equality fixture whose `==`/`hashCode` use the non-key fields
/// (`name`, `price`) and **exclude** the principal key (`id`).
///
/// The "query keeps equal-valued documents distinct" test needs two entities
/// that compare `==` even though their principal keys differ — the case the
/// old value-keyed query reconstruction silently collapsed. [_Product] uses
/// identity equality (`implements`, not `extends`, so it inherits no `==`), so
/// two same-valued `_Product`s compare unequal and never exercised the
/// regression. This fixture makes the equality real.
class _ValueEqualProduct implements ZorphyEntityBase<String> {
  const _ValueEqualProduct({
    required this.id,
    required this.name,
    required this.price,
  });

  final String id;
  final String name;
  final double price;

  _ValueEqualProduct copyWith({String? id, String? name, double? price}) =>
      _ValueEqualProduct(
        id: id ?? this.id,
        name: name ?? this.name,
        price: price ?? this.price,
      );

  Map<String, Object?> toWire() => {'id': id, 'name': name, 'price': price};

  static ZorphyBoundaryResult<_ValueEqualProduct> fromWire(
    Map<String, Object?> raw,
  ) {
    final id = raw['id'];
    final name = raw['name'];
    final price = raw['price'];
    if (id is! String || name is! String || price is! double) {
      return const BoundaryErr<_ValueEqualProduct>(
        targetType: '_ValueEqualProduct',
        violations: [],
      );
    }
    return BoundaryOk<_ValueEqualProduct>(
      _ValueEqualProduct(id: id, name: name, price: price),
    );
  }

  static const ZorphyEntityDescriptor<_ValueEqualProduct> descriptor =
      _ValueEqualProductDescriptor();

  // Value equality over the non-key fields only — `id` is deliberately
  // excluded so two documents with different principal keys but equal
  // name/price compare equal.
  @override
  bool operator ==(Object other) =>
      other is _ValueEqualProduct && other.name == name && other.price == price;

  @override
  int get hashCode => Object.hash(name, price);
}

final class _ValueEqualProductDescriptor
    implements ZorphyEntityDescriptor<_ValueEqualProduct> {
  const _ValueEqualProductDescriptor();

  @override
  String get typeName => '_ValueEqualProduct';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire => null;

  @override
  Field<_ValueEqualProduct, Object?> get principalKeyField =>
      Field<_ValueEqualProduct, Object?>(
        'id',
        (p) => p.id,
        (p, v) => p.copyWith(id: v! as String),
      );

  @override
  List<Field<_ValueEqualProduct, Object?>> get fields => [
    Field<_ValueEqualProduct, Object?>(
      'id',
      (p) => p.id,
      (p, v) => p.copyWith(id: v! as String),
    ),
    Field<_ValueEqualProduct, Object?>(
      'name',
      (p) => p.name,
      (p, v) => p.copyWith(name: v! as String),
    ),
    Field<_ValueEqualProduct, Object?>(
      'price',
      (p) => p.price,
      (p, v) => p.copyWith(price: v! as double),
    ),
  ];

  @override
  ZorphyPatch<_ValueEqualProduct> diff(
    _ValueEqualProduct previous,
    _ValueEqualProduct next,
  ) => const _ValueEqualProductPatch();

  @override
  _ValueEqualProduct applyPatch(
    _ValueEqualProduct entity,
    ZorphyPatch<_ValueEqualProduct> patch,
  ) => patch.apply(entity);

  @override
  Map<String, Object?> toWire(_ValueEqualProduct entity) => entity.toWire();

  @override
  ZorphyBoundaryResult<_ValueEqualProduct> fromWire(Map<String, Object?> raw) =>
      _ValueEqualProduct.fromWire(raw);

  @override
  Object principalKeyOf(_ValueEqualProduct entity) => entity.id;

  @override
  Field<_ValueEqualProduct, Object?>? fieldByPath(String jsonPointer) {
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
    ZorphyPatch<_ValueEqualProduct> a,
    ZorphyPatch<_ValueEqualProduct> b,
  ) => a.conflictingPaths(b);

  @override
  ZorphyPatch<_ValueEqualProduct> composePatches(
    ZorphyPatch<_ValueEqualProduct> base,
    ZorphyPatch<_ValueEqualProduct> next,
  ) => base.compose(next);
}

/// The always-empty patch for [_ValueEqualProduct] — the equal-valued query
/// test only reads, it never patches.
final class _ValueEqualProductPatch implements ZorphyPatch<_ValueEqualProduct> {
  const _ValueEqualProductPatch();

  @override
  bool get isEmpty => true;

  @override
  bool get isNotEmpty => false;

  @override
  _ValueEqualProduct apply(_ValueEqualProduct target) => target;

  @override
  ZorphyPatch<_ValueEqualProduct> compose(
    covariant ZorphyPatch<_ValueEqualProduct> next,
  ) => next;

  @override
  ZorphyPatch<_ValueEqualProduct> invert(_ValueEqualProduct before) =>
      const _ValueEqualProductPatch();

  @override
  Map<String, Object?> toWire() => const {};
}

/// The generated `<Entity>Fields` equivalent for the [_ValueEqualProduct]
/// fixture. Only `price` is needed — the equal-valued query test sorts by it.
abstract final class _ValueEqualProductFields {
  static const ZorphyField<_ValueEqualProduct, double> price =
      ZorphyField<_ValueEqualProduct, double>(
        name: 'price',
        jsonKey: 'price',
        pointer: '/price',
        get: _valueEqualGetPrice,
        set: _valueEqualSetPrice,
      );
}

double _valueEqualGetPrice(_ValueEqualProduct p) => p.price;
_ValueEqualProduct _valueEqualSetPrice(_ValueEqualProduct p, double v) =>
    p.copyWith(price: v);

/// A second entity whose descriptor's clean type name deliberately matches
/// [_Product]'s — the collision case the store's per-`Type` buckets must keep
/// separate even when both carry the same principal key.
class _OtherProduct implements ZorphyEntityBase<String> {
  const _OtherProduct({required this.id, required this.name});

  final String id;
  final String name;

  _OtherProduct copyWith({String? id, String? name}) =>
      _OtherProduct(id: id ?? this.id, name: name ?? this.name);

  static const ZorphyEntityDescriptor<_OtherProduct> descriptor =
      _OtherProductDescriptor();
}

final class _OtherProductDescriptor
    implements ZorphyEntityDescriptor<_OtherProduct> {
  const _OtherProductDescriptor();

  @override
  String get typeName => '_Product';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire => null;

  @override
  Field<_OtherProduct, Object?> get principalKeyField =>
      Field<_OtherProduct, Object?>(
        'id',
        (p) => p.id,
        (p, v) => p.copyWith(id: v! as String),
      );

  @override
  List<Field<_OtherProduct, Object?>> get fields => [
    Field<_OtherProduct, Object?>(
      'id',
      (p) => p.id,
      (p, v) => p.copyWith(id: v! as String),
    ),
    Field<_OtherProduct, Object?>(
      'name',
      (p) => p.name,
      (p, v) => p.copyWith(name: v! as String),
    ),
  ];

  @override
  ZorphyPatch<_OtherProduct> diff(_OtherProduct previous, _OtherProduct next) =>
      const _OtherProductPatch();

  @override
  _OtherProduct applyPatch(
    _OtherProduct entity,
    ZorphyPatch<_OtherProduct> patch,
  ) => patch.apply(entity);

  @override
  Map<String, Object?> toWire(_OtherProduct entity) => {
    'id': entity.id,
    'name': entity.name,
  };

  @override
  ZorphyBoundaryResult<_OtherProduct> fromWire(Map<String, Object?> raw) {
    final id = raw['id'];
    final name = raw['name'];
    if (id is! String || name is! String) {
      return BoundaryErr<_OtherProduct>(
        targetType: '_OtherProduct',
        violations: const [],
      );
    }
    return BoundaryOk<_OtherProduct>(_OtherProduct(id: id, name: name));
  }

  @override
  Object principalKeyOf(_OtherProduct entity) => entity.id;

  @override
  Field<_OtherProduct, Object?>? fieldByPath(String jsonPointer) {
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
    ZorphyPatch<_OtherProduct> a,
    ZorphyPatch<_OtherProduct> b,
  ) => a.conflictingPaths(b);

  @override
  ZorphyPatch<_OtherProduct> composePatches(
    ZorphyPatch<_OtherProduct> base,
    ZorphyPatch<_OtherProduct> next,
  ) => base.compose(next);
}

/// The always-empty patch [_OtherProductDescriptor] hands back — the
/// same-name fixture only proves storage separation, it never patches.
final class _OtherProductPatch implements ZorphyPatch<_OtherProduct> {
  const _OtherProductPatch();

  @override
  bool get isEmpty => true;

  @override
  bool get isNotEmpty => false;

  @override
  _OtherProduct apply(_OtherProduct target) => target;

  @override
  ZorphyPatch<_OtherProduct> compose(
    covariant ZorphyPatch<_OtherProduct> next,
  ) => next;

  @override
  ZorphyPatch<_OtherProduct> invert(_OtherProduct before) =>
      const _OtherProductPatch();

  @override
  Map<String, Object?> toWire() => const {};
}

/// An entity whose principal key is an arbitrary [Object] — the fixture that
/// proves two legal keys with the same `toString()` rendering (an `int` `1` and
/// a `String` `'1'`) stay distinct documents and read back as their original
/// type (issue #2223).
class _ArbitraryKeyed implements ZorphyEntityBase<Object> {
  const _ArbitraryKeyed({required this.key, required this.label});

  final Object key;
  final String label;

  _ArbitraryKeyed copyWith({Object? key, String? label}) =>
      _ArbitraryKeyed(key: key ?? this.key, label: label ?? this.label);

  static const ZorphyEntityDescriptor<_ArbitraryKeyed> descriptor =
      _ArbitraryKeyedDescriptor();
}

final class _ArbitraryKeyedDescriptor
    implements ZorphyEntityDescriptor<_ArbitraryKeyed> {
  const _ArbitraryKeyedDescriptor();

  @override
  String get typeName => '_ArbitraryKeyed';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire => null;

  @override
  Field<_ArbitraryKeyed, Object?> get principalKeyField =>
      Field<_ArbitraryKeyed, Object?>(
        'key',
        (p) => p.key,
        (p, v) => p.copyWith(key: v!),
      );

  @override
  List<Field<_ArbitraryKeyed, Object?>> get fields => [
    Field<_ArbitraryKeyed, Object?>(
      'key',
      (p) => p.key,
      (p, v) => p.copyWith(key: v!),
    ),
    Field<_ArbitraryKeyed, Object?>(
      'label',
      (p) => p.label,
      (p, v) => p.copyWith(label: v! as String),
    ),
  ];

  @override
  ZorphyPatch<_ArbitraryKeyed> diff(
    _ArbitraryKeyed previous,
    _ArbitraryKeyed next,
  ) => const _ArbitraryKeyedPatch();

  @override
  _ArbitraryKeyed applyPatch(
    _ArbitraryKeyed entity,
    ZorphyPatch<_ArbitraryKeyed> patch,
  ) => patch.apply(entity);

  @override
  Map<String, Object?> toWire(_ArbitraryKeyed entity) => {
    'key': entity.key,
    'label': entity.label,
  };

  @override
  ZorphyBoundaryResult<_ArbitraryKeyed> fromWire(Map<String, Object?> raw) {
    final key = raw['key'];
    final label = raw['label'];
    if (key == null || label is! String) {
      return const BoundaryErr<_ArbitraryKeyed>(
        targetType: '_ArbitraryKeyed',
        violations: [],
      );
    }
    return BoundaryOk<_ArbitraryKeyed>(_ArbitraryKeyed(key: key, label: label));
  }

  @override
  Object principalKeyOf(_ArbitraryKeyed entity) => entity.key;

  @override
  Field<_ArbitraryKeyed, Object?>? fieldByPath(String jsonPointer) {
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
    ZorphyPatch<_ArbitraryKeyed> a,
    ZorphyPatch<_ArbitraryKeyed> b,
  ) => a.conflictingPaths(b);

  @override
  ZorphyPatch<_ArbitraryKeyed> composePatches(
    ZorphyPatch<_ArbitraryKeyed> base,
    ZorphyPatch<_ArbitraryKeyed> next,
  ) => base.compose(next);
}

/// The always-empty patch for [_ArbitraryKeyed] — the same-string-render keys
/// fixture only proves storage separation, it never patches.
final class _ArbitraryKeyedPatch implements ZorphyPatch<_ArbitraryKeyed> {
  const _ArbitraryKeyedPatch();

  @override
  bool get isEmpty => true;

  @override
  bool get isNotEmpty => false;

  @override
  _ArbitraryKeyed apply(_ArbitraryKeyed target) => target;

  @override
  ZorphyPatch<_ArbitraryKeyed> compose(
    covariant ZorphyPatch<_ArbitraryKeyed> next,
  ) => next;

  @override
  ZorphyPatch<_ArbitraryKeyed> invert(_ArbitraryKeyed before) =>
      const _ArbitraryKeyedPatch();

  @override
  Map<String, Object?> toWire() => const {};
}

/// The generated `<Entity>Fields` equivalent for the [_Product] fixture.
abstract final class _ProductFields {
  static const ZorphyField<_Product, String> id = ZorphyField<_Product, String>(
    name: 'id',
    jsonKey: 'id',
    pointer: '/id',
    get: _getId,
    set: _setId,
  );

  static const ZorphyField<_Product, String> name =
      ZorphyField<_Product, String>(
        name: 'name',
        jsonKey: 'name',
        pointer: '/name',
        get: _getName,
        set: _setName,
      );

  static const ZorphyField<_Product, double> price =
      ZorphyField<_Product, double>(
        name: 'price',
        jsonKey: 'price',
        pointer: '/price',
        get: _getPrice,
        set: _setPrice,
      );

  static final List<ZorphyField<_Product, Object?>> all = [
    id.asObject,
    name.asObject,
    price.asObject,
  ];
}

String _getId(_Product p) => p.id;
String _getName(_Product p) => p.name;
double _getPrice(_Product p) => p.price;
_Product _setId(_Product p, String v) => p.copyWith(id: v);
_Product _setName(_Product p, String v) => p.copyWith(name: v);
_Product _setPrice(_Product p, double v) => p.copyWith(price: v);

void main() {
  group('ZfaTypeRegistry', () {
    test('registers and resolves a descriptor by type', () {
      final registry = ZfaTypeRegistry();
      registry.register<_Product>(_Product.descriptor);

      final resolved = registry.resolve<_Product>();
      expect(resolved.typeName, '_Product');
      expect(identical(resolved, _Product.descriptor), isTrue);
    });

    test('throws when a type is not registered', () {
      final registry = ZfaTypeRegistry();
      expect(() => registry.resolve<_Product>(), throwsStateError);
    });

    test('re-registering the identical descriptor is a harmless no-op', () {
      final registry = ZfaTypeRegistry();
      registry.register<_Product>(_Product.descriptor);
      // The same generated `static const` descriptor again — canonicalized to
      // the identical instance — must not throw.
      registry.register<_Product>(_Product.descriptor);
      expect(
        identical(registry.resolve<_Product>(), _Product.descriptor),
        isTrue,
      );
    });

    test('a different descriptor for the same type throws StateError', () {
      final registry = ZfaTypeRegistry();
      registry.register<_Product>(_Product.descriptor);
      // A fresh, non-canonicalized instance is a DIFFERENT descriptor for the
      // same T — accidental duplicate wiring must fail explicitly.
      expect(
        () => registry.register<_Product>(_ProductDescriptor()),
        throwsStateError,
      );
      // The original registration is untouched.
      expect(
        identical(registry.resolve<_Product>(), _Product.descriptor),
        isTrue,
      );
    });

    test('replace swaps the descriptor for the same type explicitly', () {
      final registry = ZfaTypeRegistry();
      registry.register<_Product>(_Product.descriptor);
      final replacement = _ProductDescriptor();
      registry.replace<_Product>(replacement);
      expect(identical(registry.resolve<_Product>(), replacement), isTrue);
    });

    test('resolves a field by pointer from the Fields.all registry', () {
      final byPointer = _ProductFields.all.byPointer;
      expect(byPointer('/price')?.name, 'price');
      expect(byPointer('/name')?.name, 'name');
      expect(byPointer('/missing'), isNull);
    });
  });

  group('ZfaStore', () {
    late ZfaTypeRegistry registry;
    late ZfaStore store;

    setUp(() {
      registry = ZfaTypeRegistry()..register<_Product>(_Product.descriptor);
      registry.register<_OtherProduct>(_OtherProduct.descriptor);
      registry.register<_ArbitraryKeyed>(_ArbitraryKeyed.descriptor);
      registry.register<_ValueEqualProduct>(_ValueEqualProduct.descriptor);
      store = ZfaStore(registry: registry);
    });

    test('upsert stores a document keyed by its principal key', () {
      final doc = store.upsert(
        const _Product(id: 'sku-1', name: 'Widget', price: 9.99),
      );
      expect(doc.key, 'sku-1');
      expect(store.get<_Product>('sku-1')?.value.name, 'Widget');
    });

    test('get returns null for an unknown id', () {
      expect(store.get<_Product>('missing'), isNull);
    });

    test('applyPatch updates a stored document', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      final updated = store.applyPatch<_Product>(
        'sku-1',
        const _ProductPatch(price: PatchSet<double>(19.99)),
      );
      expect(updated.value.price, 19.99);
      expect(store.get<_Product>('sku-1')?.value.price, 19.99);
    });

    test('preview overlays an optimistic draft without committing it', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      final preview = store.preview<_Product>(
        'sku-1',
        const _ProductPatch(name: PatchSet<String>('Draft')),
      );
      expect(preview.value.name, 'Draft');
      // The committed document is unchanged.
      expect(store.get<_Product>('sku-1')?.value.name, 'Widget');
    });

    test('query evaluates typed ZorphyField predicates in memory', () {
      store.upsert(const _Product(id: 'a', name: 'Cheap', price: 5.0));
      store.upsert(const _Product(id: 'b', name: 'Pricey', price: 150.0));
      store.upsert(const _Product(id: 'c', name: 'Mid', price: 50.0));

      final query = ZfaQuery<_Product>(
        where: [_ProductFields.price.lessThan(100)],
        orderBy: [_ProductFields.price.asc()],
      );
      final results = store.query(query);
      expect(results.map((d) => d.key), ['a', 'c']);
    });

    test('query applies every ordering in one comparator', () {
      store.upsert(const _Product(id: 'a', name: 'Widget', price: 30.0));
      store.upsert(const _Product(id: 'b', name: 'Widget', price: 10.0));
      store.upsert(const _Product(id: 'c', name: 'Widget', price: 20.0));
      store.upsert(const _Product(id: 'd', name: 'Anvil', price: 99.0));

      final query = ZfaQuery<_Product>(
        orderBy: [_ProductFields.name.asc(), _ProductFields.price.asc()],
      );
      final results = store.query(query);
      expect(results.map((d) => d.key), ['d', 'b', 'c', 'a']);
    });

    test('query keeps equal-valued documents distinct', () {
      // A fixture whose equality is VALUE-based and EXCLUDES the principal key:
      // the two instances compare `==` even though their ids differ, so this
      // test exercises the "equal values" case the old value-keyed query
      // reconstruction collapsed. The store must key by the original principal
      // key, never by the entity value, so both documents survive.
      final first = _ValueEqualProduct(id: 'a', name: 'Widget', price: 10.0);
      final second = _ValueEqualProduct(id: 'b', name: 'Widget', price: 10.0);
      expect(first == second, isTrue, reason: 'fixture must compare equal');
      expect(first.hashCode, second.hashCode);

      store.upsert(first);
      store.upsert(second);

      final results = store.query(
        ZfaQuery<_ValueEqualProduct>(
          orderBy: [_ValueEqualProductFields.price.asc()],
        ),
      );
      expect(results.map((d) => d.key).toSet(), {'a', 'b'});
    });

    test('remove deletes a document', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      expect(store.remove<_Product>('sku-1'), isTrue);
      expect(store.get<_Product>('sku-1'), isNull);
      expect(store.remove<_Product>('sku-1'), isFalse);
    });

    test('watch notifies on upsert, applyPatch and remove for the key', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      var changes = 0;
      final sub = store.watch<_Product>('sku-1', () => changes++);

      store.upsert(const _Product(id: 'sku-1', name: 'Gadget', price: 1.0));
      store.applyPatch<_Product>(
        'sku-1',
        const _ProductPatch(price: PatchSet<double>(2.0)),
      );
      expect(changes, 2);

      store.remove<_Product>('sku-1');
      expect(changes, 3);
      // Removing a missing key is not a mutation.
      store.remove<_Product>('sku-1');
      expect(changes, 3);

      sub.cancel();
    });

    test('watch only fires for its own key and entity type', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      var productChanges = 0;
      var otherChanges = 0;
      final productSub = store.watch<_Product>('sku-1', () => productChanges++);
      final otherSub = store.watch<_OtherProduct>('x', () => otherChanges++);

      store.upsert(const _Product(id: 'sku-2', name: 'Other', price: 5.0));
      expect(productChanges, 0);
      expect(otherChanges, 0);

      store.upsert(const _OtherProduct(id: 'x', name: 'B'));
      expect(otherChanges, 1);
      expect(productChanges, 0);

      productSub.cancel();
      otherSub.cancel();
    });

    test('a cancelled watch stops the notifications', () {
      var changes = 0;
      final sub = store.watch<_Product>('sku-1', () => changes++);
      sub.cancel();
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      expect(changes, 0);
    });

    test('a watcher cancelled mid-pass does not fire from the snapshot', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      var firstCalls = 0;
      var secondCalls = 0;
      late final ZfaStoreSubscription secondSub;
      // The first watcher cancels the second while the pass is in flight; the
      // second is still in the snapshot but must be skipped before its turn.
      final firstSub = store.watch<_Product>('sku-1', () {
        firstCalls++;
        secondSub.cancel();
      });
      secondSub = store.watch<_Product>('sku-1', () => secondCalls++);

      store.upsert(const _Product(id: 'sku-1', name: 'Gadget', price: 1.0));
      expect(firstCalls, 1);
      expect(secondCalls, 0);

      firstSub.cancel();
    });

    test('a throwing watcher is isolated and later watchers still fire', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      var laterCalls = 0;
      // The throwing watcher runs first; its error is routed to the zone's
      // error handler and must not stop delivery to the later watcher or
      // propagate out of the mutation that triggered the pass.
      final errors = <Object>[];
      var mutationReturned = false;
      late final ZfaStoreSubscription throwingSub;
      late final ZfaStoreSubscription laterSub;
      runZonedGuarded(() {
        throwingSub = store.watch<_Product>('sku-1', () {
          throw StateError('watcher boom');
        });
        laterSub = store.watch<_Product>('sku-1', () => laterCalls++);

        store.upsert(const _Product(id: 'sku-1', name: 'Gadget', price: 1.0));
        mutationReturned = true;
      }, (error, _) => errors.add(error));
      // Assert delivery and normal completion OUTSIDE the guarded body: a
      // synchronous error caught by the guard would skip these cancellations
      // yet still satisfy `errors.single`, so the test must distinguish a
      // normal return from a caught propagation.
      expect(mutationReturned, isTrue);
      expect(laterCalls, 1);
      throwingSub.cancel();
      laterSub.cancel();
      expect(errors.single, isA<StateError>());
    });

    test('keysOf returns principal keys that get and remove accept', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      store.upsert(const _Product(id: 'sku-2', name: 'Gadget', price: 3.5));

      final keys = store.keysOf<_Product>().toList()..sort();
      expect(keys, ['sku-1', 'sku-2']);
      for (final key in keys) {
        expect(store.get<_Product>(key), isNotNull);
      }
      expect(store.remove<_Product>(keys.first), isTrue);
    });

    test('keeps two same-named types with the same principal key separate', () {
      store.upsert(const _Product(id: 'x', name: 'A', price: 1.0));
      store.upsert(const _OtherProduct(id: 'x', name: 'B'));

      expect(store.get<_Product>('x')?.value.name, 'A');
      expect(store.get<_OtherProduct>('x')?.value.name, 'B');
      expect(store.keysOf<_Product>(), ['x']);
      expect(store.keysOf<_OtherProduct>(), ['x']);
    });

    test('keeps keys with the same string rendering distinct', () {
      store.upsert(const _ArbitraryKeyed(key: 1, label: 'int'));
      store.upsert(const _ArbitraryKeyed(key: '1', label: 'string'));

      // `1.toString() == '1'.toString()`, but the original objects differ, so
      // the two documents never collapse and each reads back its own type.
      expect(store.get<_ArbitraryKeyed>(1)?.value.label, 'int');
      expect(store.get<_ArbitraryKeyed>('1')?.value.label, 'string');
      final keys = store.keysOf<_ArbitraryKeyed>().toList();
      expect(keys.length, 2);
      expect(keys.contains(1), isTrue);
      expect(keys.contains('1'), isTrue);
    });

    test('rejects a principal-key-changing patch atomically', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));

      expect(
        () => store.applyPatch<_Product>(
          'sku-1',
          const _ProductPatch(id: PatchSet<String>('sku-2')),
        ),
        throwsStateError,
      );

      // The old document is intact and no new-key document appeared.
      expect(store.get<_Product>('sku-1')?.value.name, 'Widget');
      expect(store.get<_Product>('sku-2'), isNull);
      expect(store.keysOf<_Product>().toList(), ['sku-1']);
    });

    test('query preserves insertion order for equal sort keys', () {
      store.upsert(const _Product(id: 'a', name: 'X', price: 10.0));
      store.upsert(const _Product(id: 'b', name: 'X', price: 10.0));
      store.upsert(const _Product(id: 'c', name: 'X', price: 10.0));

      final results = store.query(
        ZfaQuery<_Product>(orderBy: [_ProductFields.price.asc()]),
      );
      expect(results.map((d) => d.key), ['a', 'b', 'c']);
    });

    test('remove isolates one key from the others', () {
      store.upsert(const _Product(id: 'a', name: 'A', price: 1.0));
      store.upsert(const _Product(id: 'b', name: 'B', price: 2.0));

      expect(store.remove<_Product>('a'), isTrue);
      expect(store.get<_Product>('a'), isNull);
      expect(store.get<_Product>('b')?.value.name, 'B');
      expect(store.keysOf<_Product>().toList(), ['b']);
    });

    test('applyPatch throws when nothing is stored for the key', () {
      expect(
        () => store.applyPatch<_Product>(
          'missing',
          const _ProductPatch(name: PatchSet<String>('x')),
        ),
        throwsA(isA<AppFailure>()),
      );
    });
  });

  group('ZfaQuery', () {
    test('serializes filters and sorts to their wire form', () {
      final query = ZfaQuery<_Product>(
        where: [_ProductFields.name.equals('Widget')],
        orderBy: [_ProductFields.price.desc()],
      );
      final wire = query.toWire();
      expect(wire['where'], isA<List>());
      expect((wire['where'] as List).first, isA<Map>());
      expect(wire['orderBy'], isA<List>());
    });
  });

  group('ZfaToggleIntent', () {
    test('carries the id, the typed field and the target value', () {
      final intent = ZfaToggleIntent<_Product, String>(
        id: 'sku-1',
        field: _ProductFields.name,
        value: 'Renamed',
      );
      expect(intent.id, 'sku-1');
      expect(intent.field.name, 'name');
      expect(intent.value, 'Renamed');
    });
  });
}
