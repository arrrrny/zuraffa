// dart format width=80
part of 'product.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
final class Product implements ZorphyEntityBase<String> {
  const Product.fromTrusted({
    required this.id,
    required this.name,
    required this.price,
  });

  final String id;

  final String name;

  final double price;

  static const ProductLenses lenses = ProductLenses();

  static const ZorphySingleKeyDescriptor<Product> descriptor =
      _ProductDescriptor._();

  static const String idPointer = '/id';

  static const String namePointer = '/name';

  static const String pricePointer = '/price';

  ProductCopyWith get copyWith => _ProductCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Product &&
        this.id == other.id &&
        this.name == other.name &&
        this.price == other.price;
  }

  @override
  int get hashCode => Object.hashAll([id, name, price]);

  @override
  String toString() => 'Product(id: ${id}, name: ${name}, price: ${price})';

  String get principalKey => id;

  static ZorphyBoundaryResult<Product> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    var rawMap = raw;
    final persistedVersion = rawMap['schemaVersion'] ?? 1;
    if (persistedVersion is! int) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion > 2) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int <= 2',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion < 2) {
      rawMap = migrateProductFixture(rawMap, persistedVersion);
    }
    if (rawMap.containsKey('schemaVersion')) {
      rawMap = Map<String, Object?>.of(rawMap)..remove('schemaVersion');
    }
    if (depth > maxDepth) {
      return BoundaryErr<Product>(
        targetType: 'Product',
        violations: <FieldViolation>[
          FieldViolation(
            path: '',
            expected: 'depth <= $maxDepth',
            actual: 'depth $depth',
            code: 'max_depth_exceeded',
          ),
        ],
      );
    }
    if (mode == ZorphyWireMode.strict) {
      for (final key in rawMap.keys) {
        if (!<String>{'id', 'name', 'price'}.contains(key)) {
          violations.add(
            FieldViolation(
              path: '/${ZorphyPatchWire.pointerToken(key)}',
              expected: 'a declared field',
              actual: 'unknown key',
              code: 'unknown_field',
            ),
          );
        }
      }
    }
    final Object? raw_id = rawMap['id'];
    final String? _id = _boundaryAs<String>(raw_id, idPointer, violations);
    final Object? raw_name = rawMap['name'];
    final String? _name = _boundaryAs<String>(
      raw_name,
      namePointer,
      violations,
    );
    final Object? raw_price = rawMap['price'];
    final double? _price = _boundaryDouble(raw_price, pricePointer, violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<Product>(
        targetType: 'Product',
        violations: violations,
      );
    }
    return BoundaryOk<Product>(
      Product.fromTrusted(id: _id!, name: _name!, price: _price!),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding Product',
      );
    }
    final map = <String, Object?>{};
    map['schemaVersion'] = 2;
    map['id'] = this.id;
    map['name'] = this.name;
    map['price'] = this.price;
    return map;
  }

  static ZorphyBoundaryResult<Product> fromJson(Map<String, dynamic> json) {
    return Product.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [Product].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<Product, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      idPointer => ZorphyLens<Product, Object?>(
        path: idPointer,
        get: (root) => root.id,
        set: (root, value) => root.copyWith(id: value as String),
      ),
      namePointer => ZorphyLens<Product, Object?>(
        path: namePointer,
        get: (root) => root.name,
        set: (root, value) => root.copyWith(name: value as String),
      ),
      pricePointer => ZorphyLens<Product, Object?>(
        path: pricePointer,
        get: (root) => root.price,
        set: (root, value) => root.copyWith(price: value as double),
      ),
      _ => null,
    };
  }
}

abstract interface class ProductCopyWith {
  Product call({String? id, String? name, double? price});
}

final class _ProductCopyWith implements ProductCopyWith {
  const _ProductCopyWith(this._value);

  final Product _value;

  @override
  Product call({Object? id, Object? name, Object? price}) {
    _value;
    return Product.fromTrusted(
      id: id == null ? _value.id : id as String,
      name: name == null ? _value.name : name as String,
      price: price == null ? _value.price : price as double,
    );
  }
}

final class ProductPatch implements ZorphyPatch<Product> {
  ProductPatch({
    PatchValue<String> id = const PatchValue.unchanged(),
    PatchValue<String> name = const PatchValue.unchanged(),
    PatchValue<double> price = const PatchValue.unchanged(),
  }) : id = id,
       name = name,
       price = price;

  final PatchValue<String> id;

  final PatchValue<String> name;

  final PatchValue<double> price;

  ProductPatch withId(String value) {
    return ProductPatch(
      id: PatchValue.set(value),
      name: this.name,
      price: this.price,
    );
  }

  ProductPatch withName(String value) {
    return ProductPatch(
      id: this.id,
      name: PatchValue.set(value),
      price: this.price,
    );
  }

  ProductPatch withPrice(double value) {
    return ProductPatch(
      id: this.id,
      name: this.name,
      price: PatchValue.set(value),
    );
  }

  @override
  bool get isEmpty {
    return id.isUnchanged && name.isUnchanged && price.isUnchanged;
  }

  @override
  bool get isNotEmpty {
    return !isEmpty;
  }

  @override
  Product apply(covariant Product target) {
    if (isEmpty) return target;
    return target.copyWith(
      id: this.id.isUnchanged ? target.id : this.id.valueOrNull,
      name: this.name.isUnchanged ? target.name : this.name.valueOrNull,
      price: this.price.isUnchanged ? target.price : this.price.valueOrNull,
    );
  }

  @override
  ProductPatch compose(ZorphyPatch<Product> next) {
    if (next.isEmpty) return this;
    if (next is! ProductPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'ProductPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return ProductPatch(
      id: next.id.isUnchanged ? this.id : next.id,
      name: next.name.isUnchanged ? this.name : next.name,
      price: next.price.isUnchanged ? this.price : next.price,
    );
  }

  @override
  ProductPatch invert(Product before) {
    return ProductPatch(
      id: this.id.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.id),
      name: this.name.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.name),
      price: this.price.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.price),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.id.isSet) wire['id'] = this.id.valueOrNull;
    if (this.name.isSet) wire['name'] = this.name.valueOrNull;
    if (this.price.isSet) wire['price'] = this.price.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'Product',
      'patchKind': 'Product',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static ProductPatch diff(Product previous, Product next) {
    if (identical(previous, next)) return ProductPatch();
    var changes = ProductPatch();
    if (previous.id != next.id) changes = changes.withId(next.id);
    if (previous.name != next.name) changes = changes.withName(next.name);
    if (previous.price != next.price) changes = changes.withPrice(next.price);
    return changes;
  }

  static ZorphyBoundaryResult<ProductPatch> fromWire(Map<String, Object?> raw) {
    final violations = <FieldViolation>[];
    final ops = ZorphyPatchWire.opsOf(raw, '', violations);
    final prefix = ZorphyPatchWire.opsPathOf(raw);
    PatchValue<String>? idValue;
    if (ops != null && ops.containsKey('id')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['id'],
        '$prefix/id',
        violations,
      );
      idValue = (() {
        final idDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/id',
          violations,
        );
        return idDecoded == null ? null : PatchValue<String>.set(idDecoded);
      })();
    }
    PatchValue<String>? nameValue;
    if (ops != null && ops.containsKey('name')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['name'],
        '$prefix/name',
        violations,
      );
      nameValue = (() {
        final nameDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/name',
          violations,
        );
        return nameDecoded == null ? null : PatchValue<String>.set(nameDecoded);
      })();
    }
    PatchValue<double>? priceValue;
    if (ops != null && ops.containsKey('price')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['price'],
        '$prefix/price',
        violations,
      );
      priceValue = (() {
        final priceDecoded = ZorphyPatchWire.asDouble(
          rawValue,
          '$prefix/price',
          violations,
        );
        return priceDecoded == null
            ? null
            : PatchValue<double>.set(priceDecoded);
      })();
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<ProductPatch>(
        targetType: 'ProductPatch',
        violations: violations,
      );
    }
    return BoundaryOk<ProductPatch>(
      ProductPatch(
        id: idValue ?? const PatchValue<String>.unchanged(),
        name: nameValue ?? const PatchValue<String>.unchanged(),
        price: priceValue ?? const PatchValue<double>.unchanged(),
      ),
    );
  }
}

class ProductMockData {
  ProductMockData._();

  static Product single({int seed = 0, int depth = 0}) {
    return Product.fromTrusted(
      id: 'id-${seed}',
      name: 'name-${seed}',
      price: (seed % 97 + 601).toDouble() + 0.5,
    );
  }

  static Product? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<Product> list({int count = 10}) {
    return List<Product>.generate(count, (index) => single(seed: index));
  }

  static ProductPatch samplePatch() {
    var patch = ProductPatch();
    patch = patch.withId('id-${0}');
    patch = patch.withName('name-${0}');
    patch = patch.withPrice((0 % 97 + 601).toDouble() + 0.5);
    return patch;
  }
}

class ProductWireFixtures {
  ProductWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return ProductMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('name'));
    maps.add(Map<String, Object?>.of(base)..['name'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('price'));
    maps.add(Map<String, Object?>.of(base)..['price'] = 'not-a-number');
    return maps;
  }
}

String _boundaryDescribe(Object? value) {
  if (value == null) return 'null';
  final text = value.toString();
  final clipped = text.length > 60 ? '${text.substring(0, 60)}…' : text;
  return '${value.runtimeType} ("$clipped")';
}

T? _boundaryAs<T>(Object? value, String path, List<FieldViolation> violations) {
  if (value is T) return value;
  violations.add(
    FieldViolation(
      path: path,
      expected: '$T',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

double? _boundaryDouble(
  Object? value,
  String path,
  List<FieldViolation> violations,
) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  violations.add(
    FieldViolation(
      path: path,
      expected: 'double',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

/// Typed lenses over [Product] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `Product.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class ProductLenses {
  const ProductLenses();

  ZorphyLens<Product, String> get id => const ZorphyLens<Product, String>(
    path: Product.idPointer,
    get: _getId,
    set: _setId,
  );

  static String _getId(Product root) => root.id;

  static Product _setId(Product root, String value) => root.copyWith(id: value);

  ZorphyLens<Product, String> get name => const ZorphyLens<Product, String>(
    path: Product.namePointer,
    get: _getName,
    set: _setName,
  );

  static String _getName(Product root) => root.name;

  static Product _setName(Product root, String value) =>
      root.copyWith(name: value);

  ZorphyLens<Product, double> get price => const ZorphyLens<Product, double>(
    path: Product.pricePointer,
    get: _getPrice,
    set: _setPrice,
  );

  static double _getPrice(Product root) => root.price;

  static Product _setPrice(Product root, double value) =>
      root.copyWith(price: value);
}

/// Typed field descriptors over [Product] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `ProductFields.all`.
abstract final class ProductFields {
  static const ZorphyField<Product, String> id = ZorphyField<Product, String>(
    name: 'id',
    jsonKey: 'id',
    pointer: Product.idPointer,
    get: _getId,
    set: _setId,
  );

  static const ZorphyField<Product, String> name = ZorphyField<Product, String>(
    name: 'name',
    jsonKey: 'name',
    pointer: Product.namePointer,
    get: _getName,
    set: _setName,
  );

  static const ZorphyField<Product, double> price =
      ZorphyField<Product, double>(
        name: 'price',
        jsonKey: 'price',
        pointer: Product.pricePointer,
        get: _getPrice,
        set: _setPrice,
      );

  static final List<ZorphyField<Product, Object?>> all = List.unmodifiable([
    id.asObject,
    name.asObject,
    price.asObject,
  ]);

  static String _getId(Product root) => root.id;

  static Product _setId(Product root, String value) => root.copyWith(id: value);

  static String _getName(Product root) => root.name;

  static Product _setName(Product root, String value) =>
      root.copyWith(name: value);

  static double _getPrice(Product root) => root.price;

  static Product _setPrice(Product root, double value) =>
      root.copyWith(price: value);
}

/// The reflection-free descriptor for [Product] (issue #251).
final class _ProductDescriptor implements ZorphySingleKeyDescriptor<Product> {
  const _ProductDescriptor._();

  String get typeName {
    return 'Product';
  }

  int get schemaVersion {
    return 2;
  }

  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire {
    return migrateProductFixture;
  }

  List<Field<Product, Object?>> get principalKeyFields {
    return [
      Field<Product, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
    ];
  }

  Field<Product, Object?> get principalKeyField {
    return principalKeyFields.single;
  }

  Map<String, Object?> encodeKey(Product entity) {
    return <String, Object?>{'id': entity.id};
  }

  ZorphyBoundaryResult<void> validateKey(Product entity) {
    final violations = <FieldViolation>[];
    if (violations.isEmpty) return const BoundaryOk<void>(null);
    return BoundaryErr<void>(
      targetType: 'Product',
      violations: List<FieldViolation>.unmodifiable(violations),
    );
  }

  String keyDigest(Product entity) {
    return _keySegment('id', entity.id);
  }

  static String _keySegment(String field, Object? value) {
    final text = value == null ? '' : value.toString();
    final tag = value == null ? '~' : '=';
    return '${field.length}:$field^@$tag${text.length}:$text|';
  }

  Object? keyComponent(Product entity, String field) {
    switch (field) {
      case 'id':
        return entity.id;
    }
    return null;
  }

  List<Field<Product, Object?>> get fields {
    return [
      Field<Product, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
      Field<Product, Object?>(
        'name',
        (entity) => entity.name,
        (entity, value) => entity.copyWith(name: value as String),
      ),
      Field<Product, Object?>(
        'price',
        (entity) => entity.price,
        (entity, value) => entity.copyWith(price: value as double),
      ),
    ];
  }

  ZorphyPatch<Product> diff(Product previous, Product next) {
    return ProductPatch.diff(previous, next);
  }

  Product applyPatch(Product entity, ZorphyPatch<Product> patch) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(Product entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<Product> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return Product.fromWire(raw, mode: mode);
  }

  Object principalKeyOf(Product entity) {
    return entity.id;
  }

  Field<Product, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  Set<String> conflictingPaths(ZorphyPatch<Product> a, ZorphyPatch<Product> b) {
    final mine = a.toWire().keys.toSet();
    final theirs = b.toWire().keys.toSet();
    return <String>{for (final key in mine.intersection(theirs)) '/$key'};
  }

  ZorphyPatch<Product> composePatches(
    ZorphyPatch<Product> base,
    ZorphyPatch<Product> next,
  ) {
    return base.compose(next);
  }
}
