// v7 representative corpus — entity hierarchy (issue #2168).
//
// This file is PRE-migration v7 source. The codemod preserves Zorphy
// archetypes (delegated to the Zorphy v3 migration path) and must not touch
// the entity declarations here.
import 'package:zuraffa/zuraffa.dart';

/// A sealed value hierarchy the codemod must leave intact.
sealed class ProductValue {
  const ProductValue();
}

class Money extends ProductValue {
  final double amount;
  final String currency;
  const Money(this.amount, this.currency);
}

class Free extends ProductValue {
  const Free();
}

/// A v7 entity with a custom serializer the codemod must preserve.
class Product {
  final String id;
  final String name;
  final ProductValue price;

  Product(this.id, this.name, this.price);

  factory Product.fromJson(Map<String, dynamic> json) {
    return Product(
      json['id'] as String,
      json['name'] as String,
      json['price'] is num
          ? Money((json['price'] as num).toDouble(), 'USD')
          : const Free(),
    );
  }
}
