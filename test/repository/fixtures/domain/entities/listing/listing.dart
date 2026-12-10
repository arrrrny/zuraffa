import 'package:zorphy_annotation/zorphy_annotation.dart';

part 'listing.zorphy.dart';

@ZorphyEntity(principalKey: [#sellerId, #sku])
abstract class $Listing {
  String get sellerId;

  String get sku;

  String get title;

  double get price;
}
