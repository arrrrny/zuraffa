// Spec 2164 (ZFA-016) — MCP runtime bridge boundary tests.
//
// The MCP bridge exposes three things over the JSON-RPC boundary:
//   * registered `@ZorphyIntent` tools, decoded strictly through the
//     intent's `fromWire` before the use case runs (malformed payloads are
//     rejected cleanly, never thrown across the boundary);
//   * live `ZfaStore` documents (the state a `ZfaLinkBinding` keeps current
//     over a `VmServiceZfaLink` / `SocketZfaLink`);
//   * the `ZfaReactionBus` choreography graph (its registered reactions).
library;

import 'package:test/test.dart';
import 'package:zuraffa/src/core/context/zfa_context.dart';
import 'package:zuraffa/src/core/failure.dart';
import 'package:zuraffa/src/core/reactions/zfa_reaction_bus.dart';
import 'package:zuraffa/src/core/result.dart';
import 'package:zuraffa/src/core/store/index.dart';
import 'package:zuraffa/src/core/usecase/usecase.dart';
import 'package:zuraffa/src/mcp/mcp_intent_registry.dart';
import 'package:zuraffa/src/mcp/mcp_store_inspector.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';

// --- Intent + use case fixtures -------------------------------------------

/// A `@ZorphyIntent`-shaped command decoded from the wire.
class _GreetIntent implements ZorphyIntentBase {
  const _GreetIntent(this.name);

  final String name;

  /// The `fromWire` trust boundary: a malformed payload throws, it never
  /// returns a half-built intent.
  static _GreetIntent fromWire(Map<String, Object?> raw) {
    final name = raw['name'];
    if (name is! String || name.isEmpty) {
      throw const FormatException('greet requires a non-empty "name" string');
    }
    return _GreetIntent(name);
  }
}

class _GreetUseCase extends UseCase<_GreetIntent, String> {
  @override
  Future<Result<String, AppFailure>> execute(
    _GreetIntent intent,
    ZfaContext ctx,
  ) async {
    ctx.throwIfCancelled();
    return Result.success('hello ${intent.name}');
  }
}

// --- Entity + descriptor fixtures (the ZfaStore seam) ---------------------

class _Product implements ZorphyEntityBase<String> {
  const _Product({required this.id, required this.name});

  final String id;
  final String name;

  _Product copyWith({String? id, String? name}) =>
      _Product(id: id ?? this.id, name: name ?? this.name);

  Map<String, Object?> toWire() => {'id': id, 'name': name};

  static ZorphyBoundaryResult<_Product> fromWire(Map<String, Object?> raw) {
    final id = raw['id'];
    final name = raw['name'];
    if (id is! String || name is! String) {
      return const BoundaryErr<_Product>(
        targetType: '_Product',
        violations: [],
      );
    }
    return BoundaryOk<_Product>(_Product(id: id, name: name));
  }

  static const ZorphyEntityDescriptor<_Product> descriptor =
      _ProductDescriptor();
}

final class _ProductDescriptor implements ZorphyEntityDescriptor<_Product> {
  const _ProductDescriptor();

  @override
  String get typeName => '_Product';

  @override
  Field<_Product, Object?> get principalKeyField => Field<_Product, Object?>(
    'id',
    (p) => p.id,
    (p, v) => p.copyWith(id: v! as String),
  );

  @override
  List<Field<_Product, Object?>> get fields => [
    Field<_Product, Object?>(
      'id',
      (p) => p.id,
      (p, v) => p.copyWith(id: v! as String),
    ),
    Field<_Product, Object?>(
      'name',
      (p) => p.name,
      (p, v) => p.copyWith(name: v! as String),
    ),
  ];

  @override
  ZorphyPatch<_Product> diff(_Product previous, _Product next) =>
      _ProductPatch.diff(previous, next);

  @override
  _Product applyPatch(_Product entity, ZorphyPatch<_Product> patch) =>
      patch.apply(entity);

  @override
  Map<String, Object?> toWire(_Product entity) => entity.toWire();

  @override
  ZorphyBoundaryResult<_Product> fromWire(Map<String, Object?> raw) =>
      _Product.fromWire(raw);

  @override
  Object principalKeyOf(_Product entity) => entity.id;

  @override
  Field<_Product, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  @override
  Set<String> conflictingPaths(
    ZorphyPatch<_Product> a,
    ZorphyPatch<_Product> b,
  ) => a.conflictingPaths(b);

  @override
  ZorphyPatch<_Product> composePatches(
    ZorphyPatch<_Product> base,
    ZorphyPatch<_Product> next,
  ) => base.compose(next);
}

final class _ProductPatch implements ZorphyPatch<_Product> {
  const _ProductPatch({
    this.id = const PatchUnchanged<String>(),
    this.name = const PatchUnchanged<String>(),
  });

  final PatchValue<String> id;
  final PatchValue<String> name;

  static _ProductPatch diff(_Product previous, _Product next) {
    return _ProductPatch(
      id: previous.id == next.id
          ? const PatchUnchanged<String>()
          : PatchSet<String>(next.id),
      name: previous.name == next.name
          ? const PatchUnchanged<String>()
          : PatchSet<String>(next.name),
    );
  }

  @override
  bool get isEmpty => id.isUnchanged && name.isUnchanged;

  @override
  bool get isNotEmpty => !isEmpty;

  @override
  Map<String, Object?> toWire() => {
    if (id case PatchSet<String>(:final value)) 'id': value,
    if (name case PatchSet<String>(:final value)) 'name': value,
  };

  @override
  _Product apply(_Product target) {
    if (isEmpty) return target;
    var result = target;
    id.fold(() {}, (v) => result = result.copyWith(id: v));
    name.fold(() {}, (v) => result = result.copyWith(name: v));
    return result;
  }

  @override
  ZorphyPatch<_Product> compose(covariant ZorphyPatch<_Product> next) {
    if (next is! _ProductPatch) return next;
    if (next.isEmpty) return this;
    if (isEmpty) return next;
    return _ProductPatch(
      id: next.id.isSet ? next.id : id,
      name: next.name.isSet ? next.name : name,
    );
  }

  @override
  ZorphyPatch<_Product> invert(_Product before) => _ProductPatch(
    id: id.isSet ? PatchSet<String>(before.id) : const PatchUnchanged(),
    name: name.isSet ? PatchSet<String>(before.name) : const PatchUnchanged(),
  );
}

void main() {
  group('McpIntentRegistry dispatch', () {
    test('dispatches a valid @ZorphyIntent through its use case', () async {
      final registry = McpIntentRegistry()
        ..register<_GreetIntent, String>(
          name: 'greet',
          description: 'Greets the named user.',
          inputSchema: const {
            'type': 'object',
            'properties': {
              'name': {'type': 'string'},
            },
            'required': ['name'],
          },
          useCase: _GreetUseCase(),
          decode: _GreetIntent.fromWire,
        );

      final outcome = await registry.dispatch('greet', {'name': 'world'});

      expect(outcome.known, isTrue);
      expect(outcome.accepted, isTrue);
      expect(outcome.result?.isSuccess, isTrue);
      expect(outcome.result?.getOrNull(), 'hello world');
    });

    test('rejects a malformed payload cleanly (no throw)', () async {
      final registry = McpIntentRegistry()
        ..register<_GreetIntent, String>(
          name: 'greet',
          description: 'Greets the named user.',
          inputSchema: const {'type': 'object', 'properties': {}},
          useCase: _GreetUseCase(),
          decode: _GreetIntent.fromWire,
        );

      final outcome = await registry.dispatch('greet', {'name': 42});

      expect(outcome.known, isTrue);
      expect(outcome.accepted, isFalse);
      expect(outcome.rejection, isNotNull);
      expect(outcome.result, isNull);
    });

    test('reports an unknown tool name', () async {
      final registry = McpIntentRegistry();
      final outcome = await registry.dispatch('nope', {});
      expect(outcome.known, isFalse);
      expect(outcome.accepted, isFalse);
    });

    test('exposes registered tools as MCP tool definitions', () {
      final registry = McpIntentRegistry()
        ..register<_GreetIntent, String>(
          name: 'greet',
          description: 'Greets the named user.',
          inputSchema: const {'type': 'object', 'properties': {}},
          useCase: _GreetUseCase(),
          decode: _GreetIntent.fromWire,
        );

      final defs = registry.toolDefinitions();
      expect(defs, hasLength(1));
      expect(defs.single['name'], 'greet');
    });
  });

  group('McpStoreInspector', () {
    test('exposes live ZfaStore documents by type', () {
      final registry = ZfaTypeRegistry()
        ..register<_Product>(_Product.descriptor);
      final store = ZfaStore(registry: registry)
        ..upsert<_Product>(const _Product(id: 'p1', name: 'Widget'));

      final inspector = McpStoreInspector(store: store, registry: registry)
        ..registerType<_Product>();

      final snapshot = inspector.snapshot();
      final docs = snapshot['_Product'] as List;
      expect(docs, hasLength(1));
      expect((docs.single as Map)['key'], 'p1');
    });

    test('renders the ZfaReactionBus choreography graph', () {
      final bus = ZfaReactionBus()
        ..onSuccess<_GreetIntent, String, _GreetIntent>(
          reactionId: 'greet -> greet',
          toIntent: (_, _) => const _GreetIntent('again'),
        );

      final registry = ZfaTypeRegistry();
      final inspector = McpStoreInspector(
        store: ZfaStore(registry: registry),
        registry: registry,
      );
      final graph = inspector.reactionGraph(bus);

      expect(graph, hasLength(1));
      expect(graph.single['reactionId'], 'greet -> greet');
      expect(graph.single['onFailure'], isFalse);
    });
  });
}
