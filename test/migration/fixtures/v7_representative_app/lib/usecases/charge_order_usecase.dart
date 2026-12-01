// v7 representative corpus — retry-unsafe intent + sync use case (issue #2168).
//
// A v7 BackgroundUseCase that performs a non-idempotent side effect. The v8
// migration moves it to the UseCase family with a context-last signature.
import 'package:zuraffa/zuraffa.dart';

class ChargeIntent {
  final String orderId;
  final int cents;
  ChargeIntent(this.orderId, this.cents);
}

class ChargeOrderUseCase extends BackgroundUseCase<void, ChargeIntent> {
  @override
  Future<void> execute(ChargeIntent intent, CancelToken? cancelToken) async {
    // Retry-unsafe: charging twice would double-bill.
    await _gateway.charge(intent.orderId, intent.cents);
  }
}
