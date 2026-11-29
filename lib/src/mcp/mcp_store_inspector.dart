// MCP runtime bridge — live `ZfaStore` inspection & `ZfaReactionBus` tracing
// (ZFA-016, #2164).
//
// A `ZfaStore` is kept live across a process boundary by a `ZfaLinkBinding`
// over a `VmServiceZfaLink` / `SocketZfaLink` (ZFA-009): the binding applies
// every incoming snapshot/patch envelope, so the store always reflects the
// latest replicated state. [McpStoreInspector] renders that live state as
// JSON-safe maps an MCP client can read, and renders a [ZfaReactionBus]'s
// choreography graph (its registered reactions) for tracing.
//
// The store's per-type buckets are private and the layer is reflection-free, so
// the inspector reads each entity type through a typed [registerType] closure —
// the same descriptor-driven seam the store itself uses, never `runtimeType`.

import 'package:zuraffa/src/core/reactions/zfa_reaction_bus.dart';
import 'package:zuraffa/src/core/store/index.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';

/// Renders a [ZfaStore]'s live documents and a [ZfaReactionBus]'s choreography
/// graph as JSON-safe structures for the MCP boundary.
///
/// ```dart
/// final inspector = McpStoreInspector(store: store, registry: registry)
///   ..registerType<Product>();
/// final snapshot = inspector.snapshot(); // { 'Product': [{key, value}, ...] }
/// ```
final class McpStoreInspector {
  /// Creates an inspector over [store] (kept live by a link binding) and the
  /// [registry] that resolves each registered type's descriptor.
  McpStoreInspector({required this.store, required this.registry});

  /// The live store whose documents are inspected.
  final ZfaStore store;

  /// The registry that resolves each registered entity type's descriptor.
  final ZfaTypeRegistry registry;

  final Map<String, List<Map<String, Object?>> Function()> _readers =
      <String, List<Map<String, Object?>> Function()>{};

  /// Registers entity type `T` so [snapshot] includes its live documents.
  ///
  /// The reader captures `T` and reads the store's typed `keysOf`/`get` for it,
  /// encoding each document through the descriptor's `toWire` — the same seam
  /// the wire transports use, so no `runtimeType` switch and no reflection.
  void registerType<T extends ZorphyEntityBase<Object?>>() {
    final descriptor = registry.resolve<T>();
    final typeName = descriptor.typeName;
    _readers[typeName] = () {
      final documents = <Map<String, Object?>>[];
      for (final key in store.keysOf<T>()) {
        final document = store.get<T>(key);
        if (document == null) continue;
        documents.add({
          'key': document.key,
          'value': descriptor.toWire(document.value),
        });
      }
      return documents;
    };
  }

  /// The registered type names this inspector renders, in registration order.
  Iterable<String> get registeredTypes => _readers.keys;

  /// A snapshot of every registered type's live documents, keyed by the
  /// descriptor's clean type name.
  Map<String, List<Map<String, Object?>>> snapshot() => {
    for (final entry in _readers.entries) entry.key: entry.value(),
  };

  /// The [bus]'s choreography graph: one node per registered reaction, naming
  /// the causal hop ([ZfaReaction.reactionId]) and its polarity
  /// ([ZfaReaction.onFailure]).
  List<Map<String, Object?>> reactionGraph(ZfaReactionBus bus) => [
    for (final reaction in bus.reactions)
      {'reactionId': reaction.reactionId, 'onFailure': reaction.onFailure},
  ];
}
