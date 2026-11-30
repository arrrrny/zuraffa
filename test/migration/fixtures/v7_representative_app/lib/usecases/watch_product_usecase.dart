// v7 representative corpus — watch/stream use case (issue #2168).
//
// A v7 StreamUseCase becomes a v8 WatchUseCase (read + execute on
// `(I intent, ZfaContext ctx)`).
import 'package:zuraffa/zuraffa.dart';

import '../entities/product.dart';

class WatchProductIntent {
  final String id;
  WatchProductIntent(this.id);
}

class WatchProductUseCase extends StreamUseCase<Product, WatchProductIntent> {
  @override
  Stream<Product> execute(
    WatchProductIntent intent,
    CancelToken? cancelToken,
  ) {
    return _repo.watch(intent.id);
  }
}