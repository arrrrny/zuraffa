// v7 representative corpus — DI reaction wiring (issue #2168).
//
// v7 wires reactions through the DI container. v8 uses ZfaReaction /
// ZfaReactionBus. The codemod preserves the wiring shape and flags the
// reaction registration for manual review.
import 'package:zuraffa/zuraffa.dart';

class ReactionWiring {
  void register() {
    _bus.on(ProductSelectedReaction, _onProductSelected);
  }

  void _onProductSelected(ProductSelectedReaction reaction) {
    _presenter.select(reaction.productId);
  }
}
