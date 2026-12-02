import 'package:zorphy_annotation/zorphy_annotation.dart';

/// A hand-written `@ZorphyEntity`-shaped product fixture for the agent/store
/// tests.
///
/// The domain-hub tools resolve their facts through [ZfaStore.backend] and a
/// typed [ZfaQuery] over a registered [ZorphyEntityDescriptor], so this
/// fixture supplies that descriptor by hand — exactly as the store's own
/// tests do — instead of paying a code-generation round-trip per test.
class ProductFixture implements ZorphyEntityBase<String> {
  const ProductFixture({
    required this.id,
    required this.name,
    required this.price,
  });

  final String id;
  final String name;
  final double price;

  Map<String, Object?> toWire() => <String, Object?>{
    'id': id,
    'name': name,
    'price': price,
  };

  static ZorphyBoundaryResult<ProductFixture> fromWire(
    Map<String, Object?> raw,
  ) {
    final id = raw['id'];
    final name = raw['name'];
    final price = raw['price'];
    final violations = <FieldViolation>[];
    if (id is! String) {
      violations.add(
        const FieldViolation(path: '/id', expected: 'String', actual: 'other'),
      );
    }
    if (name is! String) {
      violations.add(
        const FieldViolation(
          path: '/name',
          expected: 'String',
          actual: 'other',
        ),
      );
    }
    if (price is! num) {
      violations.add(
        const FieldViolation(
          path: '/price',
          expected: 'double',
          actual: 'other',
        ),
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<ProductFixture>(
        targetType: 'ProductFixture',
        violations: violations,
      );
    }
    return BoundaryOk<ProductFixture>(
      ProductFixture(
        id: id as String,
        name: name as String,
        price: (price as num).toDouble(),
      ),
    );
  }

  static const ZorphyEntityDescriptor<ProductFixture> descriptor =
      _ProductFixtureDescriptor();

  static const Field<ProductFixture, Object?> idField = Field(
    'id',
    _getId,
    _setId,
  );

  static const Field<ProductFixture, Object?> nameField = Field(
    'name',
    _getName,
    _setName,
  );

  static const Field<ProductFixture, Object?> priceField = Field(
    'price',
    _getPrice,
    _setPrice,
  );

  static Object? _getId(ProductFixture p) => p.id;
  static Object? _getName(ProductFixture p) => p.name;
  static Object? _getPrice(ProductFixture p) => p.price;

  static ProductFixture _setId(ProductFixture p, Object? v) =>
      p._with(id: v as String);
  static ProductFixture _setName(ProductFixture p, Object? v) =>
      p._with(name: v as String);
  static ProductFixture _setPrice(ProductFixture p, Object? v) =>
      p._with(price: (v as num).toDouble());

  ProductFixture _with({String? id, String? name, double? price}) =>
      ProductFixture(
        id: id ?? this.id,
        name: name ?? this.name,
        price: price ?? this.price,
      );
}

class _ProductFixtureDescriptor
    implements ZorphyEntityDescriptor<ProductFixture> {
  const _ProductFixtureDescriptor();

  @override
  String get typeName => 'ProductFixture';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire => null;

  @override
  Field<ProductFixture, Object?> get principalKeyField =>
      ProductFixture.idField;

  @override
  List<Field<ProductFixture, Object?>> get fields =>
      <Field<ProductFixture, Object?>>[
        ProductFixture.idField,
        ProductFixture.nameField,
        ProductFixture.priceField,
      ];

  @override
  ZorphyPatch<ProductFixture> diff(
    ProductFixture previous,
    ProductFixture next,
  ) => throw UnimplementedError('the agent/store tests never diff');

  @override
  ProductFixture applyPatch(
    ProductFixture entity,
    ZorphyPatch<ProductFixture> patch,
  ) => patch.apply(entity);

  @override
  Map<String, Object?> toWire(ProductFixture entity) => entity.toWire();

  @override
  ZorphyBoundaryResult<ProductFixture> fromWire(Map<String, Object?> raw) =>
      ProductFixture.fromWire(raw);

  @override
  Object principalKeyOf(ProductFixture entity) => entity.id;

  @override
  Field<ProductFixture, Object?>? fieldByPath(String jsonPointer) {
    for (final field in fields) {
      if (field.name == jsonPointer.replaceFirst('/', '')) return field;
    }
    return null;
  }

  @override
  Set<String> conflictingPaths(
    ZorphyPatch<ProductFixture> a,
    ZorphyPatch<ProductFixture> b,
  ) => a.changedPaths.intersection(b.changedPaths);

  @override
  ZorphyPatch<ProductFixture> composePatches(
    ZorphyPatch<ProductFixture> base,
    ZorphyPatch<ProductFixture> next,
  ) => base.compose(next);
}

/// A second entity type for the reviews tool (issue #2256).
///
/// Reviews are their own entity type keyed by the product they belong to, so
/// the reviews tool answers from the store's review bucket — a store holding
/// no review documents answers with no facts, never from a parallel buffer.
class ReviewFixture implements ZorphyEntityBase<String> {
  const ReviewFixture({required this.id, required this.productId});

  final String id;
  final String productId;

  Map<String, Object?> toWire() => <String, Object?>{
    'id': id,
    'productId': productId,
  };

  static ZorphyBoundaryResult<ReviewFixture> fromWire(
    Map<String, Object?> raw,
  ) {
    final id = raw['id'];
    final productId = raw['productId'];
    if (id is! String || productId is! String) {
      return const BoundaryErr<ReviewFixture>(
        targetType: 'ReviewFixture',
        violations: <FieldViolation>[],
      );
    }
    return BoundaryOk<ReviewFixture>(
      ReviewFixture(id: id, productId: productId),
    );
  }

  static const ZorphyEntityDescriptor<ReviewFixture> descriptor =
      _ReviewFixtureDescriptor();
}

class _ReviewFixtureDescriptor
    implements ZorphyEntityDescriptor<ReviewFixture> {
  const _ReviewFixtureDescriptor();

  @override
  String get typeName => 'ReviewFixture';
  @override
  int get schemaVersion => 1;
  @override
  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire => null;

  @override
  Field<ReviewFixture, Object?> get principalKeyField =>
      const Field<ReviewFixture, Object?>('id', _getId, _setId);

  @override
  List<Field<ReviewFixture, Object?>> get fields =>
      const <Field<ReviewFixture, Object?>>[
        Field<ReviewFixture, Object?>('id', _getId, _setId),
      ];

  @override
  ZorphyPatch<ReviewFixture> diff(ReviewFixture previous, ReviewFixture next) =>
      throw UnimplementedError('the agent/store tests never diff');

  @override
  ReviewFixture applyPatch(
    ReviewFixture entity,
    ZorphyPatch<ReviewFixture> patch,
  ) => patch.apply(entity);

  @override
  Map<String, Object?> toWire(ReviewFixture entity) => entity.toWire();

  @override
  ZorphyBoundaryResult<ReviewFixture> fromWire(Map<String, Object?> raw) =>
      ReviewFixture.fromWire(raw);

  @override
  Object principalKeyOf(ReviewFixture entity) => entity.id;

  @override
  Field<ReviewFixture, Object?>? fieldByPath(String jsonPointer) =>
      jsonPointer.replaceFirst('/', '') == 'id' ? principalKeyField : null;

  @override
  Set<String> conflictingPaths(
    ZorphyPatch<ReviewFixture> a,
    ZorphyPatch<ReviewFixture> b,
  ) => a.changedPaths.intersection(b.changedPaths);

  @override
  ZorphyPatch<ReviewFixture> composePatches(
    ZorphyPatch<ReviewFixture> base,
    ZorphyPatch<ReviewFixture> next,
  ) => base.compose(next);

  static Object? _getId(ReviewFixture r) => r.id;
  static ReviewFixture _setId(ReviewFixture r, Object? _) => r;
}
