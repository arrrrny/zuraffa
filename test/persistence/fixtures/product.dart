import 'package:zorphy_annotation/zorphy_annotation.dart';

// `product.zorphy.dart` is zorphy v3 generated output (zorphy_annotation
// 3.3.1). After changing the entity, regenerate it with `zfa build` in a
// fixture package configured with this entity, then copy the emitted part
// back; never edit the generated part by hand.
part 'product.zorphy.dart';

/// A legacy v1 payload renamed `title` -> `name` and moved `price` from an int
/// of cents to a double; the upcaster is the only thing that knows that.
Map<String, Object?> migrateProductFixture(
  Map<String, Object?> raw,
  int fromVersion,
) {
  final migrated = <String, Object?>{...raw};
  if (fromVersion < 2) {
    migrated['name'] = raw['title'];
    migrated.remove('title');
    final cents = raw['priceCents'];
    if (cents is int) migrated['price'] = cents / 100;
    migrated.remove('priceCents');
  }
  return migrated;
}

@ZorphyEntity(
  principalKey: #id,
  schemaVersion: 2,
  migrateWireName: #migrateProductFixture,
)
abstract class $Product {
  String get id;

  String get name;

  double get price;
}
