// dart format width=80
part of 'listing.dart';

// ignore_for_file: type=lint
typedef ListingKey = ({String sellerId, String sku});

final class Listing
    implements ZorphyEntityBase<ListingKey>, ZorphyBoundedWireEncodable {
  const Listing.fromTrusted({
    required this.sellerId,
    required this.sku,
    required this.title,
    required this.price,
  });

  final String sellerId;

  final String sku;

  final String title;

  final double price;

  static const ListingLenses lenses = ListingLenses();

  static const ZorphyCompositeKeyDescriptor<Listing, ListingKey> descriptor =
      _ListingDescriptor._();

  static const String sellerIdPointer = '/sellerId';

  static const String skuPointer = '/sku';

  static const String titlePointer = '/title';

  static const String pricePointer = '/price';

  ListingCopyWith get copyWith => _ListingCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Listing &&
        this.sellerId == other.sellerId &&
        this.sku == other.sku &&
        this.title == other.title &&
        this.price == other.price;
  }

  @override
  int get hashCode => Object.hashAll([sellerId, sku, title, price]);

  @override
  String toString() =>
      'Listing(sellerId: ${sellerId}, sku: ${sku}, title: ${title}, price: ${price})';

  Map<String, Object?> get principalKey => <String, Object?>{
    'sellerId': sellerId,
    'sku': sku,
  };

  static ZorphyBoundaryResult<Listing> fromWire(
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
    } else if (persistedVersion > 1) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int <= 1',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion < 1) {
      rawMap = rawMap;
    }
    if (rawMap.containsKey('schemaVersion')) {
      rawMap = Map<String, Object?>.of(rawMap)..remove('schemaVersion');
    }
    if (depth > maxDepth) {
      return BoundaryErr<Listing>(
        targetType: 'Listing',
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
        if (!<String>{'sellerId', 'sku', 'title', 'price'}.contains(key)) {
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
    final Object? raw_sellerId = rawMap['sellerId'];
    final String? _sellerId = _boundaryAs<String>(
      raw_sellerId,
      sellerIdPointer,
      violations,
    );
    final Object? raw_sku = rawMap['sku'];
    final String? _sku = _boundaryAs<String>(raw_sku, skuPointer, violations);
    final Object? raw_title = rawMap['title'];
    final String? _title = _boundaryAs<String>(
      raw_title,
      titlePointer,
      violations,
    );
    final Object? raw_price = rawMap['price'];
    final double? _price = _boundaryDouble(raw_price, pricePointer, violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<Listing>(
        targetType: 'Listing',
        violations: violations,
      );
    }
    return BoundaryOk<Listing>(
      Listing.fromTrusted(
        sellerId: _sellerId!,
        sku: _sku!,
        title: _title!,
        price: _price!,
      ),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding Listing',
      );
    }
    final map = <String, Object?>{};
    map['sellerId'] = this.sellerId;
    map['sku'] = this.sku;
    map['title'] = this.title;
    map['price'] = this.price;
    return map;
  }

  static ZorphyBoundaryResult<Listing> fromJson(Map<String, dynamic> json) {
    return Listing.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [Listing].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<Listing, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      sellerIdPointer => ZorphyLens<Listing, Object?>(
        path: sellerIdPointer,
        get: (root) => root.sellerId,
        set: (root, value) => root.copyWith(sellerId: value as String),
      ),
      skuPointer => ZorphyLens<Listing, Object?>(
        path: skuPointer,
        get: (root) => root.sku,
        set: (root, value) => root.copyWith(sku: value as String),
      ),
      titlePointer => ZorphyLens<Listing, Object?>(
        path: titlePointer,
        get: (root) => root.title,
        set: (root, value) => root.copyWith(title: value as String),
      ),
      pricePointer => ZorphyLens<Listing, Object?>(
        path: pricePointer,
        get: (root) => root.price,
        set: (root, value) => root.copyWith(price: value as double),
      ),
      _ => null,
    };
  }
}

abstract interface class ListingCopyWith {
  Listing call({String? sellerId, String? sku, String? title, double? price});
}

final class _ListingCopyWith implements ListingCopyWith {
  const _ListingCopyWith(this._value);

  final Listing _value;

  @override
  Listing call({Object? sellerId, Object? sku, Object? title, Object? price}) {
    _value;
    return Listing.fromTrusted(
      sellerId: sellerId == null ? _value.sellerId : sellerId as String,
      sku: sku == null ? _value.sku : sku as String,
      title: title == null ? _value.title : title as String,
      price: price == null ? _value.price : price as double,
    );
  }
}

final class ListingPatch implements ZorphyPatch<Listing> {
  ListingPatch({
    PatchValue<String> sellerId = const PatchValue.unchanged(),
    PatchValue<String> sku = const PatchValue.unchanged(),
    PatchValue<String> title = const PatchValue.unchanged(),
    PatchValue<double> price = const PatchValue.unchanged(),
  }) : sellerId = sellerId,
       sku = sku,
       title = title,
       price = price;

  final PatchValue<String> sellerId;

  final PatchValue<String> sku;

  final PatchValue<String> title;

  final PatchValue<double> price;

  ListingPatch withSellerId(String value) {
    return ListingPatch(
      sellerId: PatchValue.set(value),
      sku: this.sku,
      title: this.title,
      price: this.price,
    );
  }

  ListingPatch withSku(String value) {
    return ListingPatch(
      sellerId: this.sellerId,
      sku: PatchValue.set(value),
      title: this.title,
      price: this.price,
    );
  }

  ListingPatch withTitle(String value) {
    return ListingPatch(
      sellerId: this.sellerId,
      sku: this.sku,
      title: PatchValue.set(value),
      price: this.price,
    );
  }

  ListingPatch withPrice(double value) {
    return ListingPatch(
      sellerId: this.sellerId,
      sku: this.sku,
      title: this.title,
      price: PatchValue.set(value),
    );
  }

  @override
  bool get isEmpty {
    return sellerId.isUnchanged &&
        sku.isUnchanged &&
        title.isUnchanged &&
        price.isUnchanged;
  }

  @override
  bool get isNotEmpty {
    return !isEmpty;
  }

  @override
  Set<String> get changedPaths {
    final paths = <String>{};
    for (final pointer in this.sellerId.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? Listing.sellerIdPointer
            : '${Listing.sellerIdPointer}$pointer',
      );
    }
    for (final pointer in this.sku.changedPaths) {
      paths.add(
        pointer.isEmpty ? Listing.skuPointer : '${Listing.skuPointer}$pointer',
      );
    }
    for (final pointer in this.title.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? Listing.titlePointer
            : '${Listing.titlePointer}$pointer',
      );
    }
    for (final pointer in this.price.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? Listing.pricePointer
            : '${Listing.pricePointer}$pointer',
      );
    }
    return paths;
  }

  @override
  Listing apply(covariant Listing target) {
    if (isEmpty) return target;
    return target.copyWith(
      sellerId: this.sellerId.isUnchanged
          ? target.sellerId
          : this.sellerId.valueOrNull,
      sku: this.sku.isUnchanged ? target.sku : this.sku.valueOrNull,
      title: this.title.isUnchanged ? target.title : this.title.valueOrNull,
      price: this.price.isUnchanged ? target.price : this.price.valueOrNull,
    );
  }

  @override
  ListingPatch compose(ZorphyPatch<Listing> next) {
    if (next.isEmpty) return this;
    if (next is! ListingPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'ListingPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return ListingPatch(
      sellerId: next.sellerId.isUnchanged ? this.sellerId : next.sellerId,
      sku: next.sku.isUnchanged ? this.sku : next.sku,
      title: next.title.isUnchanged ? this.title : next.title,
      price: next.price.isUnchanged ? this.price : next.price,
    );
  }

  @override
  ListingPatch invert(Listing before) {
    return ListingPatch(
      sellerId: this.sellerId.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.sellerId),
      sku: this.sku.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.sku),
      title: this.title.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.title),
      price: this.price.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.price),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.sellerId.isSet) wire['sellerId'] = this.sellerId.valueOrNull;
    if (this.sku.isSet) wire['sku'] = this.sku.valueOrNull;
    if (this.title.isSet) wire['title'] = this.title.valueOrNull;
    if (this.price.isSet) wire['price'] = this.price.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'Listing',
      'patchKind': 'Listing',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static ListingPatch diff(Listing previous, Listing next) {
    if (identical(previous, next)) return ListingPatch();
    final patch_sellerId = previous.sellerId != next.sellerId
        ? PatchValue<String>.set(next.sellerId)
        : const PatchValue<String>.unchanged();
    final patch_sku = previous.sku != next.sku
        ? PatchValue<String>.set(next.sku)
        : const PatchValue<String>.unchanged();
    final patch_title = previous.title != next.title
        ? PatchValue<String>.set(next.title)
        : const PatchValue<String>.unchanged();
    final patch_price = previous.price != next.price
        ? PatchValue<double>.set(next.price)
        : const PatchValue<double>.unchanged();
    return ListingPatch(
      sellerId: patch_sellerId,
      sku: patch_sku,
      title: patch_title,
      price: patch_price,
    );
  }

  static ZorphyBoundaryResult<ListingPatch> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    final ops = ZorphyPatchWire.opsOf(raw, '', violations);
    final prefix = ZorphyPatchWire.opsPathOf(raw);
    PatchValue<String>? sellerIdValue;
    if (ops != null && ops.containsKey('sellerId')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['sellerId'],
        '$prefix/sellerId',
        violations,
      );
      sellerIdValue = (() {
        final sellerIdDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/sellerId',
          violations,
        );
        return sellerIdDecoded == null
            ? null
            : PatchValue<String>.set(sellerIdDecoded);
      })();
    }
    PatchValue<String>? skuValue;
    if (ops != null && ops.containsKey('sku')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['sku'],
        '$prefix/sku',
        violations,
      );
      skuValue = (() {
        final skuDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/sku',
          violations,
        );
        return skuDecoded == null ? null : PatchValue<String>.set(skuDecoded);
      })();
    }
    PatchValue<String>? titleValue;
    if (ops != null && ops.containsKey('title')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['title'],
        '$prefix/title',
        violations,
      );
      titleValue = (() {
        final titleDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/title',
          violations,
        );
        return titleDecoded == null
            ? null
            : PatchValue<String>.set(titleDecoded);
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
      return BoundaryErr<ListingPatch>(
        targetType: 'ListingPatch',
        violations: violations,
      );
    }
    return BoundaryOk<ListingPatch>(
      ListingPatch(
        sellerId: sellerIdValue ?? const PatchValue<String>.unchanged(),
        sku: skuValue ?? const PatchValue<String>.unchanged(),
        title: titleValue ?? const PatchValue<String>.unchanged(),
        price: priceValue ?? const PatchValue<double>.unchanged(),
      ),
    );
  }
}

class ListingMockData {
  ListingMockData._();

  static Listing single({int seed = 0, int depth = 0, ListingKey? key}) {
    return Listing.fromTrusted(
      sellerId: key != null ? key.sellerId : 'sellerid-${seed}',
      sku: key != null ? key.sku : 'sku-${seed}',
      title: 'title-${seed}',
      price: (seed % 97 + 601).toDouble() + 0.5,
    );
  }

  static Listing? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<Listing> list({int count = 10}) {
    return List<Listing>.generate(count, (index) => single(seed: index));
  }

  static ListingPatch samplePatch() {
    var patch = ListingPatch();
    patch = patch.withSellerId('sellerid-${0}');
    patch = patch.withSku('sku-${0}');
    patch = patch.withTitle('title-${0}');
    patch = patch.withPrice((0 % 97 + 601).toDouble() + 0.5);
    return patch;
  }
}

class ListingWireFixtures {
  ListingWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return ListingMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('sellerId'));
    maps.add(Map<String, Object?>.of(base)..['sellerId'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('sku'));
    maps.add(Map<String, Object?>.of(base)..['sku'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('title'));
    maps.add(Map<String, Object?>.of(base)..['title'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('price'));
    maps.add(Map<String, Object?>.of(base)..['price'] = 'not-a-number');
    return maps;
  }
}

String _boundaryDescribe(Object? value) {
  if (value == null) {
    return 'null';
  }
  final text = value.toString();
  final clipped = text.length > 60 ? '${text.substring(0, 60)}…' : text;
  return '${value.runtimeType} ("$clipped")';
}

T? _boundaryAs<T>(Object? value, String path, List<FieldViolation> violations) {
  if (value is T) {
    return value;
  }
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
  if (value is double) {
    return value;
  }
  if (value is num) {
    return value.toDouble();
  }
  violations.add(
    FieldViolation(
      path: path,
      expected: 'double',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

/// Typed lenses over [Listing] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `Listing.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class ListingLenses {
  const ListingLenses();

  ZorphyLens<Listing, String> get sellerId => const ZorphyLens<Listing, String>(
    path: Listing.sellerIdPointer,
    get: _getSellerId,
    set: _setSellerId,
  );

  static String _getSellerId(Listing root) => root.sellerId;

  static Listing _setSellerId(Listing root, String value) =>
      root.copyWith(sellerId: value);

  ZorphyLens<Listing, String> get sku => const ZorphyLens<Listing, String>(
    path: Listing.skuPointer,
    get: _getSku,
    set: _setSku,
  );

  static String _getSku(Listing root) => root.sku;

  static Listing _setSku(Listing root, String value) =>
      root.copyWith(sku: value);

  ZorphyLens<Listing, String> get title => const ZorphyLens<Listing, String>(
    path: Listing.titlePointer,
    get: _getTitle,
    set: _setTitle,
  );

  static String _getTitle(Listing root) => root.title;

  static Listing _setTitle(Listing root, String value) =>
      root.copyWith(title: value);

  ZorphyLens<Listing, double> get price => const ZorphyLens<Listing, double>(
    path: Listing.pricePointer,
    get: _getPrice,
    set: _setPrice,
  );

  static double _getPrice(Listing root) => root.price;

  static Listing _setPrice(Listing root, double value) =>
      root.copyWith(price: value);
}

/// Typed field descriptors over [Listing] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `ListingFields.all`.
abstract final class ListingFields {
  static const ZorphyField<Listing, String> sellerId =
      ZorphyField<Listing, String>(
        name: 'sellerId',
        jsonKey: 'sellerId',
        pointer: Listing.sellerIdPointer,
        get: _getSellerId,
        set: _setSellerId,
      );

  static const ZorphyField<Listing, String> sku = ZorphyField<Listing, String>(
    name: 'sku',
    jsonKey: 'sku',
    pointer: Listing.skuPointer,
    get: _getSku,
    set: _setSku,
  );

  static const ZorphyField<Listing, String> title =
      ZorphyField<Listing, String>(
        name: 'title',
        jsonKey: 'title',
        pointer: Listing.titlePointer,
        get: _getTitle,
        set: _setTitle,
      );

  static const ZorphyField<Listing, double> price =
      ZorphyField<Listing, double>(
        name: 'price',
        jsonKey: 'price',
        pointer: Listing.pricePointer,
        get: _getPrice,
        set: _setPrice,
      );

  static final List<ZorphyField<Listing, Object?>> all = List.unmodifiable([
    sellerId.asObject,
    sku.asObject,
    title.asObject,
    price.asObject,
  ]);

  static const ListingKeyField key = ListingKeyField();

  static String _getSellerId(Listing root) => root.sellerId;

  static Listing _setSellerId(Listing root, String value) =>
      root.copyWith(sellerId: value);

  static String _getSku(Listing root) => root.sku;

  static Listing _setSku(Listing root, String value) =>
      root.copyWith(sku: value);

  static String _getTitle(Listing root) => root.title;

  static Listing _setTitle(Listing root, String value) =>
      root.copyWith(title: value);

  static double _getPrice(Listing root) => root.price;

  static Listing _setPrice(Listing root, double value) =>
      root.copyWith(price: value);
}

/// The composite principal-key field of [Listing]
/// (zorphy#997).
final class ListingKeyField {
  const ListingKeyField();

  ZorphyFilter<Listing> equals({
    required String sellerId,
    required String sku,
  }) {
    return ZorphyAnd<Listing>(<ZorphyFilter<Listing>>[
      ListingFields.sellerId.equals(sellerId),
      ListingFields.sku.equals(sku),
    ]);
  }

  ZorphyFilter<Listing> isIn(Iterable<ListingKey> keys) {
    return ZorphyOr<Listing>([
      for (final key in keys) equals(sellerId: key.sellerId, sku: key.sku),
    ]);
  }

  ZorphyKeySort<Listing> asc({bool nullsFirst = false}) {
    return ZorphyKeySort<Listing>(
      components: [ListingFields.sellerId.asObject, ListingFields.sku.asObject],
      nullsFirst: nullsFirst,
    );
  }

  ZorphyKeySort<Listing> desc({bool nullsFirst = false}) {
    return ZorphyKeySort<Listing>(
      components: [ListingFields.sellerId.asObject, ListingFields.sku.asObject],
      descending: true,
      nullsFirst: nullsFirst,
    );
  }
}

/// The reflection-free descriptor for [Listing] (issue #251).
final class _ListingDescriptor
    implements
        ZorphyCompositeKeyDescriptor<Listing, ListingKey>,
        ZorphyPatchWireDecodable<Listing>,
        ZorphyKeyMapDigestible<Listing>,
        ZorphyCompositeKeyDigestible<Listing, ListingKey> {
  const _ListingDescriptor._();

  static final List<ZorphyDescriptorField<Listing, Object?>>
  _descriptorAllFields = [
    (ZorphyDescriptorField<Listing, Object?>(
      'sellerId',
      (entity) => entity.sellerId,
      (entity, value) => entity.copyWith(sellerId: value as String),
    )),
    (ZorphyDescriptorField<Listing, Object?>(
      'sku',
      (entity) => entity.sku,
      (entity, value) => entity.copyWith(sku: value as String),
    )),
    (ZorphyDescriptorField<Listing, Object?>(
      'title',
      (entity) => entity.title,
      (entity, value) => entity.copyWith(title: value as String),
    )),
    (ZorphyDescriptorField<Listing, Object?>(
      'price',
      (entity) => entity.price,
      (entity, value) => entity.copyWith(price: value as double),
    )),
  ];

  static final List<String> _descriptorPointers = [
    Listing.sellerIdPointer,
    Listing.skuPointer,
    Listing.titlePointer,
    Listing.pricePointer,
  ];

  static final List<String> _descriptorWirePointers = [
    Listing.sellerIdPointer,
    Listing.skuPointer,
    Listing.titlePointer,
    Listing.pricePointer,
  ];

  String get typeName {
    return 'Listing';
  }

  int get schemaVersion {
    return 1;
  }

  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire {
    return null;
  }

  List<ZorphyDescriptorField<Listing, Object?>> get principalKeyFields {
    return [
      ZorphyDescriptorField<Listing, Object?>(
        'sellerId',
        (entity) => entity.sellerId,
        (entity, value) => entity.copyWith(sellerId: value as String),
      ),
      ZorphyDescriptorField<Listing, Object?>(
        'sku',
        (entity) => entity.sku,
        (entity, value) => entity.copyWith(sku: value as String),
      ),
    ];
  }

  Map<String, Object?> encodeKey(Listing entity) {
    return <String, Object?>{'sellerId': entity.sellerId, 'sku': entity.sku};
  }

  ZorphyBoundaryResult<void> validateKey(Listing entity) {
    final violations = <FieldViolation>[];
    if (violations.isEmpty) return const BoundaryOk<void>(null);
    return BoundaryErr<void>(
      targetType: 'Listing',
      violations: List<FieldViolation>.unmodifiable(violations),
    );
  }

  String keyDigest(Listing entity) {
    return _keySegment('sellerId', entity.sellerId) +
        _keySegment('sku', entity.sku);
  }

  static String _keySegment(String field, Object? value) {
    final text = value == null ? '' : value.toString();
    final tag = value == null ? '~' : '=';
    return '${field.length}:$field^@$tag${text.length}:$text|';
  }

  String keyDigestOf(ListingKey key) {
    return _keySegment('sellerId', key.sellerId) + _keySegment('sku', key.sku);
  }

  Object? keyComponent(Listing entity, String field) {
    switch (field) {
      case 'sellerId':
        return entity.sellerId;
      case 'sku':
        return entity.sku;
    }
    return null;
  }

  ZorphyBoundaryResult<ListingKey> decodeKey(Map<String, Object?> key) {
    final violations = <FieldViolation>[];
    final c0 = key['sellerId'];
    if (c0 is! String) {
      violations.add(
        FieldViolation(
          path: Listing.sellerIdPointer,
          expected: 'String',
          actual: c0 == null ? 'null' : c0.runtimeType.toString(),
          code: c0 == null ? 'missing_principal_key' : 'invalid_principal_key',
        ),
      );
    }
    final c1 = key['sku'];
    if (c1 is! String) {
      violations.add(
        FieldViolation(
          path: Listing.skuPointer,
          expected: 'String',
          actual: c1 == null ? 'null' : c1.runtimeType.toString(),
          code: c1 == null ? 'missing_principal_key' : 'invalid_principal_key',
        ),
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr(
        targetType: 'Listing',
        violations: List<FieldViolation>.unmodifiable(violations),
      );
    }
    return BoundaryOk((sellerId: c0 as String, sku: c1 as String));
  }

  List<ZorphyDescriptorField<Listing, Object?>> get fields {
    return [
      ZorphyDescriptorField<Listing, Object?>(
        'sellerId',
        (entity) => entity.sellerId,
        (entity, value) => entity.copyWith(sellerId: value as String),
      ),
      ZorphyDescriptorField<Listing, Object?>(
        'sku',
        (entity) => entity.sku,
        (entity, value) => entity.copyWith(sku: value as String),
      ),
      ZorphyDescriptorField<Listing, Object?>(
        'title',
        (entity) => entity.title,
        (entity, value) => entity.copyWith(title: value as String),
      ),
      ZorphyDescriptorField<Listing, Object?>(
        'price',
        (entity) => entity.price,
        (entity, value) => entity.copyWith(price: value as double),
      ),
    ];
  }

  List<ZorphyIndex<Listing>> get indexes {
    return const <ZorphyIndex<Listing>>[];
  }

  ZorphyPatch<Listing> diff(Listing previous, Listing next) {
    return ListingPatch.diff(previous, next);
  }

  Listing applyPatch(Listing entity, ZorphyPatch<Listing> patch) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(Listing entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<Listing> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return Listing.fromWire(raw, mode: mode);
  }

  ZorphyBoundaryResult<ZorphyPatch<Listing>> patchFromWire(
    Map<String, Object?> raw,
  ) {
    return ListingPatch.fromWire(raw)
        .fold<ZorphyBoundaryResult<ZorphyPatch<Listing>>>(
          (value) => BoundaryOk<ZorphyPatch<Listing>>(value),
          (error) => BoundaryErr<ZorphyPatch<Listing>>(
            targetType: error.targetType,
            violations: error.violations,
          ),
        );
  }

  ZorphyBoundaryResult<String> keyDigestFromMap(Map<String, Object?> key) {
    final decoded = decodeKey(key);
    return decoded.fold<ZorphyBoundaryResult<String>>(
      (value) => BoundaryOk<String>(
        _keySegment('sellerId', value.sellerId) + _keySegment('sku', value.sku),
      ),
      (error) => BoundaryErr<String>(
        targetType: error.targetType,
        violations: error.violations,
      ),
    );
  }

  ZorphyDescriptorField<Listing, Object?>? fieldByPath(String jsonPointer) {
    return _descriptorByPointer(jsonPointer);
  }

  Set<String> conflictingPaths(ZorphyPatch<Listing> a, ZorphyPatch<Listing> b) {
    return a.conflictingPaths(b);
  }

  ZorphyPatch<Listing> composePatches(
    ZorphyPatch<Listing> base,
    ZorphyPatch<Listing> next,
  ) {
    return base.compose(next);
  }

  static ZorphyDescriptorField<Listing, Object?>? _descriptorByPointer(
    String pointer,
  ) {
    final trimmed = pointer.startsWith('/') ? pointer.substring(1) : pointer;
    final tokens = trimmed
        .split('/')
        .map((t) => t.replaceAll('~1', '/').replaceAll('~0', '~'))
        .toList();
    final canonical = '/${tokens.join('/')}';
    for (var i = 0; i < _descriptorAllFields.length; i++) {
      if (_descriptorPointers[i] == canonical ||
          _descriptorWirePointers[i] == canonical) {
        return _descriptorAllFields[i];
      }
    }
    return null;
  }
}
