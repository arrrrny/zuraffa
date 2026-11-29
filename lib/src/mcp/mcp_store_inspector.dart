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

  /// One registered entity type's reader, keyed by the entity's [Type] — not
  /// its display name — so two distinct types that share a descriptor name
  /// (two `Product`s from different libraries) both stay inspectable instead
  /// of silently replacing each other (the same identity rule the store's
  /// own buckets follow, issue #2223).
  final Map<Type, _TypeReader> _readers = <Type, _TypeReader>{};

  /// Registers entity type `T` so [snapshot] includes its live documents.
  ///
  /// Re-registering the same `T` refreshes its reader (last write wins, the
  /// same repeated-registration behavior the store and type registry accept);
  /// a DIFFERENT type that shares `T`'s display name is a separate entry, so
  /// a name collision can never drop another type's documents from
  /// [snapshot].
  ///
  /// The reader captures `T` and reads the store's typed `keysOf`/`get` for it,
  /// encoding each document through the descriptor's `toWire` — the same seam
  /// the wire transports use, so no `runtimeType` switch and no reflection.
  void registerType<T extends ZorphyEntityBase<Object?>>() {
    final descriptor = registry.resolve<T>();
    _readers[T] = _TypeReader(
      typeName: descriptor.typeName,
      read: () {
        final documents = <Map<String, Object?>>[];
        for (final key in store.keysOf<T>()) {
          final document = store.get<T>(key);
          if (document == null) continue;
          documents.add({
            'key': encodeKey(document.key),
            'value': descriptor.toWire(document.value),
          });
        }
        return documents;
      },
    );
  }

  /// The registered entity types, in registration order.
  Iterable<Type> get registeredTypes => _readers.keys;

  /// A snapshot of every registered type's live documents, keyed by the
  /// descriptor's clean type name.
  ///
  /// Two registered types that share a display name each contribute their own
  /// key: the later registration's documents are appended after the earlier
  /// type's under the same name (both types stay visible — the JSON object
  /// shape is the wire constraint that keeps them under one name), so a
  /// name collision merges rather than omits.
  Map<String, List<Map<String, Object?>>> snapshot() {
    final snapshot = <String, List<Map<String, Object?>>>{};
    for (final reader in _readers.values) {
      final documents = snapshot.putIfAbsent(reader.typeName, () => []);
      documents.addAll(reader.read());
    }
    return snapshot;
  }

  /// The [bus]'s choreography graph: one node per registered reaction, naming
  /// the causal hop ([ZfaReaction.reactionId]) and its polarity
  /// ([ZfaReaction.onFailure]).
  List<Map<String, Object?>> reactionGraph(ZfaReactionBus bus) => [
    for (final reaction in bus.reactions)
      {'reactionId': reaction.reactionId, 'onFailure': reaction.onFailure},
  ];
}

/// One registered entity type's reader: the descriptor's display name plus
/// the typed closure that reads the store's live documents for the captured
/// `T`.
final class _TypeReader {
  const _TypeReader({required this.typeName, required this.read});

  /// The descriptor's clean type name the snapshot groups documents under.
  final String typeName;

  /// The typed reader over the captured entity type's live documents.
  final List<Map<String, Object?>> Function() read;
}

/// Encodes a document's principal key in a JSON-safe, identity-preserving
/// form (issue #2164 review: the store retains the ORIGINAL key object, so a
/// `DateTime` key left raw would break `jsonEncode(snapshot)`).
///
/// JSON-native scalars pass through unchanged — `1` and `'1'` stay distinct,
/// and no stringification ever merges two identities. Every other key is
/// wrapped in a typed envelope that keeps its kind and value readable:
///   * `DateTime` → `{'@key': 'DateTime', 'value': iso8601}`;
///   * everything else → `{'@key': '<runtimeType>', 'value': toString()}`.
Object encodeKey(Object key) {
  if (key is String || key is num || key is bool || key is List || key is Map) {
    return key;
  }
  if (key is DateTime) {
    return {'@key': 'DateTime', 'value': key.toIso8601String()};
  }
  return {'@key': key.runtimeType.toString(), 'value': key.toString()};
}
