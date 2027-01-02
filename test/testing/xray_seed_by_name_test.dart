// Regression for arrrrny/zuraffa#2610 (core fix arrrrny/zuraffa_core#566,
// shipped in zuraffa_core 8.0.0-dev.68): seeding a single-key entity BY STORE
// NAME through the xray seam throws a `TypeError` — the descriptor's key
// function has type `(Product) => String`, which is not a subtype of the
// widened `(ZorphyEntityBase<Object?>) => Object?` the generic upsert requires,
// and the declared index collapses through the widened generic. The dev.68 core
// fix buckets store indexes by `(typeName, principal-key field)` so the widened
// generic no longer collapses the concrete key function.
//
// This test mirrors the generated seam statement for statement —
// `descriptor = registry.find(name)` → `fromWire` → `store.upsert` — against
// the facade's public surface (`package:zuraffa/zuraffa.dart` re-exports the
// core runtime + testing). It is red on the locked zuraffa_core
// 8.0.0-dev.66/67 (the reported bug, no reification-aware index) and green on
// 8.0.0-dev.68 (the fix).
import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';

/// The wire member `zorphy_annotation` requires of a polymorphic-base double;
/// the kernel never encodes a fixture through the base type, so one default
/// serves (mirrors the core test's `ZorphyPolymorphicDoubles`).
mixin ZorphyPolymorphicDoubles implements ZorphyWireEncodable {
  @override
  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) =>
      const <String, Object?>{};
}

/// A test-only single-key entity with a declared index — the shape the generated
/// xray-seam `Product` has (issue #566): one principal key (`id`, a String) and
/// at least one `@ZorphyIndex`, which is what makes the store build
/// concrete-typed index key functions through the widened generic and collapse
/// them. The mixin default is `indexes => []`, so the declared index below is
/// the reproduction; a bare single-key double would not reproduce the collapse.
final class Product
    with ZorphyPolymorphicDoubles
    implements ZorphyEntityBase<String> {
  const Product({required this.id, required this.name, required this.price});

  final String id;
  final String name;
  final double price;

  /// The principal key (`id`, a String) — the single key the issue reports.
  String get principalKey => id;

  Product copyWith({String? id, String? name, double? price}) => Product(
    id: id ?? this.id,
    name: name ?? this.name,
    price: price ?? this.price,
  );

  @override
  bool operator ==(Object other) =>
      other is Product &&
      other.id == id &&
      other.name == name &&
      other.price == price;

  @override
  int get hashCode => Object.hash(id, name, price);

  @override
  String toString() => 'Product($id, $name, $price)';
}

/// A minimal patch over [Product] — the test double for a generated
/// `<Entity>Patch`.
final class ProductPatch implements ZorphyPatch<Product> {
  const ProductPatch(this.changes);

  final Map<String, Object?> changes;

  @override
  bool get isEmpty => changes.isEmpty;

  @override
  bool get isNotEmpty => !isEmpty;

  @override
  Set<String> get changedPaths => <String>{
    for (final key in changes.keys) '/$key',
  };

  @override
  Product apply(Product target) => Product(
    id: changes['id'] as String? ?? target.id,
    name: changes['name'] as String? ?? target.name,
    price: (changes['price'] as num?)?.toDouble() ?? target.price,
  );

  @override
  ZorphyPatch<Product> compose(covariant ZorphyPatch<Product> next) => next;

  @override
  ZorphyPatch<Product> invert(Product before) =>
      const ProductPatch(<String, Object?>{});

  @override
  Map<String, Object?> toWire() => changes;
}

/// Single-key descriptor members derived for a test double that keys on one
/// field — the bodies the generator emits (and the core regression test mixes
/// in as `SingleKeyDescriptorDoubles`), inlined here so the facade test stays
/// self-contained (the facade ships no test support).
mixin _SingleKeyDoubles<T extends ZorphyEntityBase<Object?>>
    implements ZorphySingleKeyDescriptor<T> {
  /// The one field this double's identity is read from.
  @override
  ZorphyDescriptorField<T, Object?> get principalKeyField;

  /// The descriptor's type name, named by [decodeKey]'s fail-closed diagnostic.
  @override
  String get typeName;

  /// The principal-key value of [entity] — the double's own answer.
  @override
  Object principalKeyOf(T entity);

  @override
  List<ZorphyDescriptorField<T, Object?>> get principalKeyFields =>
      <ZorphyDescriptorField<T, Object?>>[principalKeyField];

  /// No declared index by default, which is what the generator emits for an
  /// entity whose `@ZorphyEntity` carries no `@ZorphyIndex` (#996).
  @override
  List<ZorphyIndex<T>> get indexes => <ZorphyIndex<T>>[];

  @override
  Map<String, Object?> encodeKey(T entity) => <String, Object?>{
    principalKeyField.name: principalKeyOf(entity),
  };

  /// The inverse of [encodeKey] for a scalar identity: the one component, and a
  /// typed [FieldViolation] naming the pointer when it is absent.
  @override
  ZorphyBoundaryResult<Object?> decodeKey(Map<String, Object?> key) {
    final value = key[principalKeyField.name];
    if (value == null) {
      return BoundaryErr<Object?>(
        targetType: typeName,
        violations: <FieldViolation>[
          FieldViolation(
            path: '/${principalKeyField.name}',
            expected: principalKeyField.name,
            actual: 'null',
            code: 'missing_principal_key',
          ),
        ],
      );
    }
    return BoundaryOk<Object?>(value);
  }

  @override
  ZorphyBoundaryResult<void> validateKey(T entity) =>
      const BoundaryOk<void>(null);

  @override
  String keyDigest(T entity) =>
      _keySegment(principalKeyField.name, principalKeyOf(entity));

  @override
  Object? keyComponent(T entity, String field) {
    final Map<String, Object?> encoded = encodeKey(entity);
    return encoded.containsKey(field) ? encoded[field] : null;
  }

  /// One identity segment of the generated digest: `name^@tag value`.
  ///
  /// Length-prefixed so `{'ab': 'c'}` and `{'a': 'bc'}` never collide, and
  /// tagged `=` / `~` so a null component cannot collide with the text `'~null'`.
  static String _keySegment(String field, Object? value) {
    final String text = value == null ? '' : value.toString();
    final String tag = value == null ? '~' : '=';
    return '${field.length}:$field^@$tag${text.length}:$text|';
  }
}

/// A descriptor faithful to the generated one: single key `id`, concrete-typed
/// getters, AND a declared index (`byName`). The declared index is what makes
/// the store build concrete-typed index key functions through the widened
/// generic and collapse them — the reported bug.
final class _IndexedProductDescriptor
    with _SingleKeyDoubles<Product>
    implements ZorphyEntityDescriptor<Product> {
  const _IndexedProductDescriptor();

  static final ZorphyDescriptorField<Product, Object?> _id =
      ZorphyDescriptorField<Product, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      );

  static final ZorphyDescriptorField<Product, Object?> _name =
      ZorphyDescriptorField<Product, Object?>(
        'name',
        (entity) => entity.name,
        (entity, value) => entity.copyWith(name: value as String),
      );

  static final ZorphyDescriptorField<Product, Object?> _price =
      ZorphyDescriptorField<Product, Object?>(
        'price',
        (entity) => entity.price,
        (entity, value) => entity.copyWith(price: (value as num).toDouble()),
      );

  static final ZorphyField<Product, Object?> _nameField =
      ZorphyField<Product, Object?>(
        name: 'name',
        jsonKey: 'name',
        pointer: '/name',
        get: (entity) => entity.name,
        set: (entity, value) => entity.copyWith(name: value as String),
      );

  static final ZorphyIndex<Product> _byName = ZorphyIndex<Product>.define(
    name: 'byName',
    fields: <ZorphyField<Product, Object?>>[_nameField],
  );

  @override
  String get typeName => 'Product';

  @override
  int get schemaVersion => 1;

  @override
  Map<String, Object?> Function(Map<String, Object?> _, int _)?
  get migrateWire => null;

  @override
  ZorphyDescriptorField<Product, Object?> get principalKeyField => _id;

  @override
  List<ZorphyDescriptorField<Product, Object?>> get fields =>
      <ZorphyDescriptorField<Product, Object?>>[_id, _name, _price];

  @override
  List<ZorphyIndex<Product>> get indexes => <ZorphyIndex<Product>>[_byName];

  @override
  ZorphyPatch<Product> diff(Product previous, Product next) => ProductPatch(
    <String, Object?>{'id': next.id, 'name': next.name, 'price': next.price},
  );

  @override
  Product applyPatch(Product entity, ZorphyPatch<Product> patch) =>
      patch.apply(entity);

  @override
  Set<String> conflictingPaths(
    ZorphyPatch<Product> a,
    ZorphyPatch<Product> b,
  ) => a.conflictingPaths(b);

  @override
  ZorphyPatch<Product> composePatches(
    ZorphyPatch<Product> base,
    ZorphyPatch<Product> next,
  ) => base.compose(next);

  @override
  Object principalKeyOf(Product entity) => entity.id;

  @override
  ZorphyDescriptorField<Product, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.replaceFirst('/', '');
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  @override
  ZorphyBoundaryResult<Product> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.strict,
  }) {
    final id = raw['id'];
    final name = raw['name'];
    final price = raw['price'];
    if (id is! String || name is! String || price is! num) {
      return const BoundaryErr<Product>(
        targetType: 'Product',
        violations: <FieldViolation>[
          FieldViolation(
            path: '/id',
            expected: 'String',
            actual: 'null',
            code: 'missing_principal_key',
          ),
        ],
      );
    }
    return BoundaryOk<Product>(
      Product(id: id, name: name, price: price.toDouble()),
    );
  }

  @override
  Map<String, Object?> toWire(Product entity) => <String, Object?>{
    'id': entity.id,
    'name': entity.name,
    'price': entity.price,
  };

  static const _IndexedProductDescriptor instance = _IndexedProductDescriptor();
}

void main() {
  ({ZfaStore store, ZfaTypeRegistry registry}) newStore() {
    // A descriptor faithful to the generated one: single key `id`,
    // concrete-typed getters, AND a declared index. The registry is keyed by
    // type name, so `registry.find('Product')` is the base-typed descriptor the
    // generated seam passes to the upsert.
    final registry = ZfaTypeRegistry(<ZorphyTypeDescriptor>[
      _IndexedProductDescriptor.instance,
    ]);
    return (store: ZfaStore(registry: registry), registry: registry);
  }

  group('by-store-name upsert of a single-key entity (issue #2610)', () {
    test('seeds a single-key entity through the base-typed registry descriptor '
        'the generated seam uses', () {
      final (:store, :registry) = newStore();
      // The generated zfaXraySeedStoreJson path, statement for statement:
      final descriptor = registry.find('Product')!;
      final entity = descriptor.fromWire(<String, Object?>{
        'id': 'p1',
        'name': 'lamp',
        'price': 9.99,
      }, mode: ZorphyWireMode.strict).getOrThrow();
      store.upsert(descriptor, entity);
      final read = store.read(_IndexedProductDescriptor.instance, 'p1');
      expect(read, isA<Product>());
      expect(read, Product(id: 'p1', name: 'lamp', price: 9.99));
    });

    test('seeds a single-key entity by name and reads it back concrete '
        '(no base collapse)', () {
      final (:store, :registry) = newStore();
      final descriptor = registry.find('Product')!;
      final entity = descriptor.fromWire(<String, Object?>{
        'id': 'p2',
        'name': 'desk',
        'price': 12.5,
      }, mode: ZorphyWireMode.strict).getOrThrow();
      store.upsert(descriptor, entity);
      final read = store.read(_IndexedProductDescriptor.instance, 'p2');
      expect(read, isA<Product>());
      expect(read, Product(id: 'p2', name: 'desk', price: 12.5));
    });
  });
}
