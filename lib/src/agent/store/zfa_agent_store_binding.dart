import 'package:zorphy_annotation/zorphy_annotation.dart';

import 'package:zuraffa/src/core/store/zfa_store.dart';
import 'package:zuraffa/src/core/store/zfa_type_registry.dart';

/// Binds an agent runtime to the v8 [ZfaStore] as its single domain hub
/// (issue #2256).
///
/// The store is the one typed, normalized surface the app UI, the TUI and a
/// remote `ZfaLink` inspector all observe. An agent that reads product facts
/// or writes session progress must therefore go through THIS binding rather
/// than an ad-hoc repository: [store] is the same instance the views hold, and
/// [registry] is the same type registry that resolves every entity's
/// descriptor.
///
/// ```dart
/// final binding = ZfaAgentStoreBinding(store: store, registry: registry);
/// binding.register<AgentSessionDocument>(AgentSessionDocument.descriptor);
/// ```
final class ZfaAgentStoreBinding {
  /// Creates a binding over [store] and its [registry].
  const ZfaAgentStoreBinding({required this.store, required this.registry});

  /// The v8 store every agent read and write goes through.
  final ZfaStore store;

  /// The registry that maps an entity type to its generated descriptor.
  final ZfaTypeRegistry registry;

  /// Registers [descriptor] for entity type [T] on the bound registry.
  ///
  /// Registration is idempotent for the identical descriptor (the registry's
  /// own duplicate policy), so a rebuilt agent graph wiring the same
  /// generated `static const` descriptor twice is harmless.
  void register<T extends ZorphyEntityBase<Object?>>(
    ZorphyEntityDescriptor<T> descriptor,
  ) {
    registry.register<T>(descriptor);
  }
}
