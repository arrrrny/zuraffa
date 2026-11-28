import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../failure.dart';
import 'zfa_document.dart';
import 'zfa_query.dart';
import 'zfa_type_registry.dart';

/// A generic, reflection-free entity store keyed by principal key (v8,
/// ZFA-008).
///
/// [ZfaStore] resolves every entity's metadata — principal key, diff, patch,
/// wire codec, fields — through a [ZfaTypeRegistry] of generated
/// [ZorphyEntityDescriptor]s, so it stores any registered entity type without a
/// `runtimeType` switch. It owns an in-memory index of [ZfaDocument]s and the
/// three operations the v8 surfaces need: [upsert], [applyPatch], and the
/// optimistic [preview] overlay.
///
/// ```dart
/// final store = ZfaStore(registry: registry);
/// store.upsert(product);
/// final draft = store.preview('sku-1', ProductPatch(...));
/// final cheap = store.query(ZfaQuery<Product>(
///   where: [ProductFields.price.lessThan(100)],
/// ));
/// ```
class ZfaStore {
  /// Creates a store backed by [registry].
  ZfaStore({required ZfaTypeRegistry registry}) : _registry = registry;

  final ZfaTypeRegistry _registry;

  /// The documents, keyed by `(type, principal key)`.
  ///
  /// The type is part of the key so two entity types that happen to share a
  /// principal-key value never collide.
  final Map<String, ZfaDocument<Object?>> _documents =
      <String, ZfaDocument<Object?>>{};

  /// Stores [value], returning the [ZfaDocument] it is indexed under.
  ///
  /// The principal key is read through the registered descriptor, so an
  /// upsert of an already-present key replaces the existing document.
  ZfaDocument<T> upsert<T extends ZorphyEntityBase<Object?>>(T value) {
    final descriptor = _registry.resolve<T>();
    final key = descriptor.principalKeyOf(value).toString();
    final document = ZfaDocument<T>(
      id: key,
      value: value,
      typeName: descriptor.typeName,
    );
    _documents[_storageKey<T>(key)] = document as ZfaDocument<Object?>;
    return document;
  }

  /// The document stored for [id], or `null` when nothing is stored.
  ZfaDocument<T>? get<T extends ZorphyEntityBase<Object?>>(String id) {
    final document = _documents[_storageKey<T>(id)];
    if (document == null) return null;
    return document as ZfaDocument<T>;
  }

  /// Applies [patch] to the stored entity [id], returning the updated
  /// document.
  ///
  /// Throws a [StateError] via [AppFailure.notFound] when nothing is stored
  /// for [id] — a patch against a missing entity is a caller bug, not a
  /// silent no-op.
  ZfaDocument<T> applyPatch<T extends ZorphyEntityBase<Object?>>(
    String id,
    ZorphyPatch<T> patch,
  ) {
    final existing = get<T>(id);
    if (existing == null) {
      throw AppFailure.notFound(
        message: 'No <$T> stored for id "$id".',
        resourceType: _registry.resolve<T>().typeName,
        resourceId: id,
      );
    }
    final descriptor = _registry.resolve<T>();
    final next = descriptor.applyPatch(existing.value, patch);
    return upsert<T>(next);
  }

  /// Overlays [draftPatch] on the stored entity [id] without committing it,
  /// returning the optimistic [ZfaDocument] a view renders.
  ///
  /// The committed document is left untouched: a [preview] is the signal a
  /// reactive view shows while a real [applyPatch] is in flight, so it must
  /// never write through to the store. Throws when nothing is stored for [id].
  ZfaDocument<T> preview<T extends ZorphyEntityBase<Object?>>(
    String id,
    ZorphyPatch<T> draftPatch,
  ) {
    final existing = get<T>(id);
    if (existing == null) {
      throw AppFailure.notFound(
        message: 'No <$T> stored for id "$id".',
        resourceType: _registry.resolve<T>().typeName,
        resourceId: id,
      );
    }
    final descriptor = _registry.resolve<T>();
    final draft = descriptor.applyPatch(existing.value, draftPatch);
    return ZfaDocument<T>(id: id, value: draft, typeName: descriptor.typeName);
  }

  /// Every document matching [query], ordered by its [ZfaQuery.orderBy].
  ///
  /// The query is evaluated in memory over the documents of the queried type —
  /// [ZfaQuery.matches] then [ZfaQuery.sort].
  List<ZfaDocument<T>> query<T extends ZorphyEntityBase<Object?>>(
    ZfaQuery<T> query,
  ) {
    final matches = <ZfaDocument<T>>[];
    for (final document in _documents.values) {
      if (document is! ZfaDocument<T>) continue;
      if (query.matches(document.value)) matches.add(document);
    }
    final values = query.sort(matches.map((d) => d.value));
    final byValue = <T, ZfaDocument<T>>{
      for (final document in matches) document.value: document,
    };
    return [for (final value in values) byValue[value]!];
  }

  /// Removes the document stored for [id], returning whether one was present.
  bool remove<T extends ZorphyEntityBase<Object?>>(String id) =>
      _documents.remove(_storageKey<T>(id)) != null;

  /// Every principal key currently stored for the entity type [T].
  Iterable<String> keysOf<T extends ZorphyEntityBase<Object?>>() =>
      _documents.keys.where((key) => key.startsWith('${_typeTag<T>()}:'));

  String _storageKey<T extends ZorphyEntityBase<Object?>>(String id) =>
      '${_typeTag<T>()}:$id';

  String _typeTag<T extends ZorphyEntityBase<Object?>>() =>
      _registry.isRegistered<T>() ? _registry.resolve<T>().typeName : '$T';
}
