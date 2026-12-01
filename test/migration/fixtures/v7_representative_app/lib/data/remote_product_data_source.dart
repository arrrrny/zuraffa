// v7 representative corpus — remote data source (issue #2168).
import 'package:zuraffa/zuraffa.dart';

import '../entities/product.dart';

class RemoteProductDataSource {
  Future<Product> fetch(String id) async {
    // A real v7 remote call; the codemod leaves data sources untouched.
    return Product.fromJson(<String, dynamic>{'id': id, 'name': 'remote'});
  }
}
