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

  static _ProductPatch diff(_Product previous, _Product next) {
    final patch = _ProductPatch(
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
      store = ZfaStore(registry: registry);
    });

    test('upsert stores a document keyed by its principal key', () {
      final doc = store.upsert(
        const _Product(id: 'sku-1', name: 'Widget', price: 9.99),
      );
      expect(doc.id, 'sku-1');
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
      expect(results.map((d) => d.id), ['a', 'c']);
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
      expect(results.map((d) => d.id), ['d', 'b', 'c', 'a']);
    });

    test('query keeps equal-valued documents distinct', () {
      store.upsert(const _Product(id: 'a', name: 'Widget', price: 10.0));
      store.upsert(const _Product(id: 'b', name: 'Widget', price: 10.0));

      final results = store.query(
        ZfaQuery<_Product>(orderBy: [_ProductFields.price.asc()]),
      );
      expect(results.map((d) => d.id).toSet(), {'a', 'b'});
    });

    test('remove deletes a document', () {
      store.upsert(const _Product(id: 'sku-1', name: 'Widget', price: 9.99));
      expect(store.remove<_Product>('sku-1'), isTrue);
      expect(store.get<_Product>('sku-1'), isNull);
      expect(store.remove<_Product>('sku-1'), isFalse);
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
