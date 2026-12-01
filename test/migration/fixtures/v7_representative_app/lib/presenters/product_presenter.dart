// v7 representative corpus — presenter shape (issue #2168).
//
// A v7 Presenter/controller shape the codemod cannot prove type-safe: it is
// emitted as a manual item targeting the lean ZfaController migration.
import 'package:zuraffa/zuraffa.dart';

import '../entities/product.dart';

class ProductPresenter {
  final ProductState state;
  ProductPresenter(this.state);

  void onProductTap(Product product) {
    if (product.price is Money) {
      state.selected = product;
    } else {
      state.selected = null;
    }
  }
}
