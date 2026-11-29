import 'package:test/test.dart';
import 'package:zuraffa/agent.dart';
import 'package:zuraffa/zuraffa.dart';

import 'product_fixture.dart';

void main() {
  group('domain-hub tools resolve facts from ZfaStore', () {
    late ZfaStore store;
    late ZfaTypeRegistry registry;

    setUp(() {
      registry = ZfaTypeRegistry()
        ..register<ProductFixture>(ProductFixture.descriptor);
      store = ZfaStore(registry: registry);
      store.backend<ProductFixture>().seed(const <ProductFixture>[
        ProductFixture(id: 'sku-1', name: 'Widget', price: 10.0),
        ProductFixture(id: 'sku-2', name: 'Gadget', price: 250.0),
      ]);
    });

    test('ProductLookup reads the product through the store backend', () {
      final tool = ProductLookupTool<ProductFixture>(
        store: store,
        registry: registry,
      );

      final result = tool.lookup(args: <String, Object?>{'id': 'sku-1'});

      expect(result.ok, isTrue);
      expect(result.facts, hasLength(1));
      expect(result.facts.single.key, 'sku-1');
      expect(result.facts.single.attributes['name'], 'Widget');
    });

    test('AlternativesLookup ranks store products under the budget', () {
      final tool = AlternativesLookupTool<ProductFixture>(
        store: store,
        registry: registry,
      );

      final result = tool.alternatives(
        args: <String, Object?>{'maxPrice': 100.0},
      );

      expect(result.ok, isTrue);
      expect(result.facts.map((f) => f.key), <String>['sku-1']);
    });

    test('ReviewsLookup answers from the store, empty when none are held', () {
      final tool = ReviewsLookupTool<ReviewFixture>(
        store: store,
        registry: registry,
      );

      final result = tool.reviews(args: <String, Object?>{'id': 'sku-1'});

      expect(result.ok, isTrue);
      expect(result.facts, isEmpty);
    });

    test('a malformed argument bag is rejected with field feedback', () {
      final tool = ProductLookupTool<ProductFixture>(
        store: store,
        registry: registry,
      );

      final result = tool.lookup(args: <String, Object?>{'id': 42});

      expect(result.ok, isFalse);
      expect(result.feedback, contains('/id'));
    });
  });
}
