import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// Mock-first ZfaStore backend (ZFA-014, issue #2162).
///
/// These tests pin the v8 contract that dissolves the legacy mock plugin's
/// private entity maps: a `Mock<Entity>DataSource` reads and writes a
/// [ZfaStore] partition through [ZfaStore.backend] — `seed`, `query(ZfaQuery)`,
/// `upsert` and `applyPatch` — with **zero standalone maps** and **zero
/// `mockito` dependencies**. The [MockScenarioPolicy] union names the scenario a
/// mock replays; a `corruptBoundary` payload is routed through the descriptor's
/// `fromWire` by [ZfaBackend.decodeScenarioPayload].
///
/// Cancellation is cooperative and split by layer (ZFA-014): [ZfaBackend.seed]
/// observes `ctx.cancellation` before any write, and the `Mock<Entity>DataSource`
/// checks cancellation before each backend mutation — `query`, `upsert` and
/// `applyPatch` take no context and perform no cancellation check of their own.
///
/// The fixtures are hand-written `@ZorphyEntity`-shaped descriptors (the same
/// approach `zfa_store_descriptor_and_query_test.dart` uses), so the backend's
/// generic contract is exercised without a code-generation round-trip.
void main() {
  group('MockScenarioPolicy', () {
    test('is a closed union of the four scenario variants', () {
      final policy = MockScenarioPolicy.nominal();
      expect(policy, isA<MockNominalScenario>());
      expect(MockScenarioPolicy.failing(), isA<MockFailingScenario>());
      expect(
        MockScenarioPolicy.corruptBoundary(),
        isA<MockCorruptBoundaryScenario>(),
      );
      expect(MockScenarioPolicy.crashAfter(3), isA<MockCrashAfterScenario>());
    });

    test('round-trips every variant through its wire codec', () {
      final policies = <MockScenarioPolicy>[
        MockScenarioPolicy.nominal(),
        MockScenarioPolicy.failing(),
        MockScenarioPolicy.corruptBoundary(),
        MockScenarioPolicy.crashAfter(7),
      ];
      for (final policy in policies) {
        final wire = policy.toWire();
        final decoded = MockScenarioPolicy.fromWire(wire).getOrThrow();
        expect(decoded, equals(policy));
      }
    });

    test('crashAfter carries the call index it crashes after', () {
      final policy = MockScenarioPolicy.crashAfter(5);
      expect(policy, isA<MockCrashAfterScenario>());
      expect((policy as MockCrashAfterScenario).callsBeforeCrash, 5);
    });
  });

  group('ZfaStore.backend<T>()', () {
    late ZfaStore store;

    setUp(() {
      store = ZfaStore(registry: _registry);
    });

    test('seed populates the partition from an entity iterable', () {
      final backend = store.backend<_Product>();
      backend.seed(_ProductMockData.list(count: 3));

      final all = backend.query(ZfaQuery<_Product>());
      expect(all.map((doc) => doc.value.id), ['id-0', 'id-1', 'id-2']);
    });

    test('query evaluates a typed ZfaQuery over the partition', () {
      final backend = store.backend<_Product>();
      backend.seed(_ProductMockData.list(count: 5));

      final cheap = backend.query(
        ZfaQuery<_Product>(
          where: [_ProductFields.price.lessThan(2)],
          orderBy: [_ProductFields.price.asc()],
        ),
      );
      expect(cheap.map((doc) => doc.value.id), ['id-0', 'id-1']);

      final named = backend.query(
        ZfaQuery<_Product>(where: [_ProductFields.name.equals('name-3')]),
      );
      expect(named.single.value.id, 'id-3');
    });

    test('upsert writes a document the query then returns', () {
      final backend = store.backend<_Product>();
      backend.upsert(_ProductMockData.single(seed: 9));

      final found = backend.query(
        ZfaQuery<_Product>(where: [_ProductFields.id.equals('id-9')]),
      );
      expect(found.single.value.name, 'name-9');
    });

    test('applyPatch replaces the stored document (query-visible)', () {
      final backend = store.backend<_Product>();
      backend.seed([_ProductMockData.single(seed: 1)]);

      final patch = _ProductPatch(price: const PatchSet<double>(99.0));
      final updated = backend.applyPatch('id-1', patch);

      expect(updated.value.price, 99.0);
      // The same partition read reflects the mutation — no standalone map.
      final reread = backend.query(
        ZfaQuery<_Product>(where: [_ProductFields.id.equals('id-1')]),
      );
      expect(reread.single.value.price, 99.0);
    });

    test(
      'corruptBoundary routes a raw payload through descriptor.fromWire',
      () {
        final backend = store.backend<_Product>();

        final decoded = backend.decodeScenarioPayload(<String, Object?>{
          'id': 'id-1',
          'name': 'name-1',
          'price': 1.0,
        });
        expect(decoded.isOk, isTrue);
        expect(decoded.valueOrNull?.id, 'id-1');

        final corrupt = backend.decodeScenarioPayload(<String, Object?>{
          'id': 'id-1',
          'name': 'name-1',
          'price': 'free',
        });
        expect(corrupt.isOk, isFalse);
      },
    );

    test('honors ctx.cancellation before doing work', () {
      final backend = store.backend<_Product>();
      final cancellation = CancellationToken()..cancel('stop');
      final ctx = ZfaContext.root(cancellation: cancellation);

      expect(
        () => backend.seed(_ProductMockData.list(count: 2), ctx: ctx),
        throwsA(isA<CancellationTokenException>()),
      );
    });

    test('holds no standalone entity map — the store owns every document', () {
      final backend = store.backend<_Product>();
      backend.seed(_ProductMockData.list(count: 2));
      backend.upsert(_ProductMockData.single(seed: 8));

      // The backend is a view over the store; the store's own query sees the
      // same documents, proving there is no second private map.
      final fromStore = store.query<_Product>(ZfaQuery<_Product>());
      final fromBackend = backend.query(ZfaQuery<_Product>());
      expect(fromStore.length, fromBackend.length);
      expect(fromStore.length, 3);
    });
  });
}

/// A hand-written `@ZorphyEntity`-shaped fixture for the backend tests.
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
      return const BoundaryErr<_Product>(
        targetType: '_Product',
        violations: [],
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
    (p, v) => _Product(id: v! as String, name: p.name, price: p.price),
  );

  @override
  List<Field<_Product, Object?>> get fields => [
    principalKeyField,
    Field<_Product, Object?>(
      'name',
      (p) => p.name,
      (p, v) => _Product(id: p.id, name: v! as String, price: p.price),
    ),
    Field<_Product, Object?>(
      'price',
      (p) => p.price,
      (p, v) => _Product(id: p.id, name: p.name, price: v! as double),
    ),
  ];

  @override
  ZorphyPatch<_Product> diff(_Product previous, _Product next) => _ProductPatch(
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

/// The generated `<Entity>Fields` stand-in the fixture queries build on.
abstract final class _ProductFields {
  static final ZorphyField<_Product, String> id = ZorphyField<_Product, String>(
    name: 'id',
    jsonKey: 'id',
    pointer: '/id',
    get: (p) => p.id,
    set: (p, v) => p.copyWith(id: v),
  );

  static final ZorphyField<_Product, String> name =
      ZorphyField<_Product, String>(
        name: 'name',
        jsonKey: 'name',
        pointer: '/name',
        get: (p) => p.name,
        set: (p, v) => p.copyWith(name: v),
      );

  static final ZorphyField<_Product, double> price =
      ZorphyField<_Product, double>(
        name: 'price',
        jsonKey: 'price',
        pointer: '/price',
        get: (p) => p.price,
        set: (p, v) => p.copyWith(price: v),
      );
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

/// The generated `<Entity>MockData` stand-in: deterministic seed builders.
abstract final class _ProductMockData {
  static _Product single({int seed = 0}) =>
      _Product(id: 'id-$seed', name: 'name-$seed', price: seed.toDouble());

  static List<_Product> list({int count = 10}) =>
      List<_Product>.generate(count, (index) => single(seed: index));
}

final ZfaTypeRegistry _registry = ZfaTypeRegistry()
  ..register<_Product>(_Product.descriptor);
