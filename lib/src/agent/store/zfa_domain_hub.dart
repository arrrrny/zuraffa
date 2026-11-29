import 'package:zorphy_annotation/zorphy_annotation.dart';

import 'package:zuraffa/src/core/store/zfa_query.dart';
import 'package:zuraffa/src/core/store/zfa_store.dart';
import 'package:zuraffa/src/core/store/zfa_type_registry.dart';

import 'agent_tool_intents.dart';
import 'tool_ingress.dart';

/// One fact an agent tool resolved from the store (issue #2256).
///
/// A fact is the tool's answer unit: the principal [key] of the store document
/// it came from, a human-readable [label], and the typed [attributes] read off
/// the entity. Every fact is traceable to a document, which is what makes the
/// agent's answer auditable against what the UI renders.
final class AgentFact {
  /// Creates a fact for [key].
  const AgentFact({
    required this.key,
    required this.label,
    this.attributes = const <String, Object?>{},
  });

  /// The principal key of the store document this fact was read from.
  final String key;

  /// A human-readable label for the fact.
  final String label;

  /// The typed attributes read off the entity.
  final Map<String, Object?> attributes;

  @override
  String toString() => 'AgentFact($key: $label)';
}

/// The outcome of one domain-hub tool call (issue #2256).
final class AgentToolResult {
  /// Creates a tool result.
  const AgentToolResult({required this.ok, required this.facts, this.feedback});

  /// An empty, successful result.
  const AgentToolResult.empty()
    : ok = true,
      facts = const <AgentFact>[],
      feedback = null;

  /// A rejected call carrying the model-readable [feedback].
  const AgentToolResult.rejected(String message)
    : ok = false,
      facts = const <AgentFact>[],
      feedback = message;

  /// Whether the call succeeded.
  final bool ok;

  /// The facts the call resolved from the store.
  final List<AgentFact> facts;

  /// The structured feedback for a rejected call, or `null` on success.
  final String? feedback;
}

/// The three domain-hub tools over [ZfaStore] (issue #2256).
///
/// The agent answers a product question, a reviews question or an
/// alternatives question by calling one of these. Each one validates its
/// arguments through the intent's `fromWire` boundary and then reads the
/// store through `backend<T>()` with a typed [ZfaQuery] built from the
/// entity's registered [ZorphyEntityDescriptor] — never an ad-hoc repository
/// and never a private map, so the model's answer and the UI's rows are the
/// same documents.
final class ProductLookupTool<T extends ZorphyEntityBase<Object?>> {
  /// Creates a product-lookup tool over [store] and [registry].
  ProductLookupTool({required this.store, required this.registry});

  /// The store the tool reads from.
  final ZfaStore store;

  /// The registry that resolves [T]'s descriptor and wire codec.
  final ZfaTypeRegistry registry;

  /// Resolves the product stored under the `id` argument.
  AgentToolResult lookup({required Map<String, Object?> args}) {
    final decoded = ToolIngress.validate(args, ProductLookupIntent.fromWire);
    return decoded.fold((intent) {
      // `limit` is the maximum fact count; a non-positive limit asks for no
      // facts, so an existing product still yields an empty answer rather than
      // the one fact its id resolves to.
      final limit = intent.limit;
      if (limit != null && limit <= 0) {
        return const AgentToolResult.empty();
      }
      final document = store.get<T>(intent.id);
      if (document == null) return const AgentToolResult.empty();
      return AgentToolResult(
        ok: true,
        facts: <AgentFact>[
          _factOf(registry.resolve<T>(), document.key, document.value),
        ],
      );
    }, (error) => AgentToolResult.rejected(ToolIngress.feedback(error)));
  }
}

/// The alternatives tool: store products under a price bound (issue #2256).
final class AlternativesLookupTool<T extends ZorphyEntityBase<Object?>> {
  /// Creates an alternatives tool over [store] and [registry].
  AlternativesLookupTool({required this.store, required this.registry});

  /// The store the tool reads from.
  final ZfaStore store;

  /// The registry that resolves [T]'s descriptor.
  final ZfaTypeRegistry registry;

  /// Resolves the alternatives whose `price` stays under `maxPrice`.
  AgentToolResult alternatives({required Map<String, Object?> args}) {
    final decoded = ToolIngress.validate(
      args,
      AlternativesLookupIntent.fromWire,
    );
    return decoded.fold((intent) {
      // A negative limit is an int, so `fromWire` accepts it, but `take(-1)`
      // throws a RangeError. Reject it as `/limit` field feedback before
      // querying, matching the zero-trust ingress contract; omitted, zero and
      // positive limits stay valid.
      final limit = intent.limit;
      if (limit != null && limit < 0) {
        return AgentToolResult.rejected(
          '/limit expected a non-negative int but got $limit',
        );
      }
      final descriptor = registry.resolve<T>();
      final price = _priceField(descriptor);
      final query = ZfaQuery<T>(
        where: <ZorphyFilter<T>>[
          if (price != null && intent.maxPrice != null)
            price.lessThan(intent.maxPrice!),
        ],
        orderBy: <ZorphySort<T>>[if (price != null) price.asc()],
      );
      final documents = store.backend<T>().query(query);
      final take = limit == null ? documents : documents.take(limit);
      return AgentToolResult(
        ok: true,
        facts: <AgentFact>[
          for (final document in take)
            _factOf(descriptor, document.key, document.value),
        ],
      );
    }, (error) => AgentToolResult.rejected(ToolIngress.feedback(error)));
  }
}

/// The reviews tool over the same store (issue #2256).
///
/// Reviews are entities of type [T] keyed by the product they belong to, so
/// the tool answers from the store and returns no facts when the store holds
/// none — never from a second, ad-hoc review buffer.
final class ReviewsLookupTool<T extends ZorphyEntityBase<Object?>> {
  /// Creates a reviews tool over [store] and [registry].
  ReviewsLookupTool({required this.store, required this.registry});

  /// The store the tool reads from.
  final ZfaStore store;

  /// The registry that resolves [T]'s descriptor and wire codec.
  final ZfaTypeRegistry registry;

  /// Resolves the reviews held for the `id` argument.
  AgentToolResult reviews({required Map<String, Object?> args}) {
    final decoded = ToolIngress.validate(args, ReviewsLookupIntent.fromWire);
    return decoded.fold((intent) {
      final document = store.get<T>(intent.id);
      if (document == null) return const AgentToolResult.empty();
      return AgentToolResult(
        ok: true,
        facts: <AgentFact>[
          _factOf(registry.resolve<T>(), document.key, document.value),
        ],
      );
    }, (error) => AgentToolResult.rejected(ToolIngress.feedback(error)));
  }
}

AgentFact _factOf<T extends ZorphyEntityBase<Object?>>(
  ZorphyEntityDescriptor<T> descriptor,
  Object key,
  T value,
) => AgentFact(
  key: '$key',
  label: descriptor.typeName,
  attributes: descriptor.toWire(value),
);

/// The descriptor's `price` field as a comparable query handle.
///
/// The descriptor widens every field to `Object?`; an ordering predicate needs
/// a [Comparable] value type, so the field is re-typed to `num` here — the
/// same narrowing a generated `<Entity>Fields.price` carries.
ZorphyField<T, num>? _priceField<T extends ZorphyEntityBase<Object?>>(
  ZorphyEntityDescriptor<T> descriptor,
) {
  for (final field in descriptor.fields) {
    if (field.name != 'price') continue;
    final get = field.getValue;
    if (get == null) return null;
    return ZorphyField<T, num>(
      name: field.name,
      jsonKey: field.name,
      pointer: '/${field.name}',
      get: (instance) => get(instance) as num,
      set: (instance, value) =>
          throw StateError('read-only query field ${field.name}'),
    );
  }
  return null;
}
