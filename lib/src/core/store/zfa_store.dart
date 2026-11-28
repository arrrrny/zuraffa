import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../failure.dart';
import 'zfa_document.dart';
import 'zfa_query.dart';
import 'zfa_type_registry.dart';

/// The erased element type every store map uses. A bare `Object?` does not
/// satisfy [ZfaDocument]'s bound, so the erased document is declared at the
/// bound itself and every read narrows it back to [ZfaDocument]<T>.
typedef _ErasedDocument = ZfaDocument<ZorphyEntityBase<Object?>>;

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

  /// The documents, indexed per registered entity type by principal key.
  ///
  /// The outer map is keyed by the entity's [Type] — not its display name —
  /// so two entity types from different libraries that share a clean
  /// descriptor name (two `Product`s) and a principal-key value stay separate
  /// documents. Types resolve through [ZfaTypeRegistry], so reads and writes
  /// use the same identity a generated descriptor was registered under.
  final Map<Type, Map<String, _ErasedDocument>> _documents =
      <Type, Map<String, _ErasedDocument>>{};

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
    _bucket<T>()[key] = document;
    return document;
  }

  /// The document stored for [id], or `null` when nothing is stored.
  ZfaDocument<T>? get<T extends ZorphyEntityBase<Object?>>(String id) {
    final document = _bucket<T>()[id];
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
  /// [ZfaQuery.matches] then [ZfaQuery.compareBy] — sorting the documents
  /// themselves, never their values alone. Sorting values and re-associating
  /// them through a value-keyed map would collapse two equal-valued documents
  /// into one and would silently require the principal key to participate in
  /// the entity's `==`.
  List<ZfaDocument<T>> query<T extends ZorphyEntityBase<Object?>>(
    ZfaQuery<T> query,
  ) {
    final matches = <ZfaDocument<T>>[];
    for (final document in _bucket<T>().values) {
      final typed = document as ZfaDocument<T>;
      if (query.matches(typed.value)) matches.add(typed);
    }
    return matches..sort((a, b) => query.compareBy(a.value, b.value));
  }

  /// Removes the document stored for [id], returning whether one was present.
  bool remove<T extends ZorphyEntityBase<Object?>>(String id) =>
      _bucket<T>().remove(id) != null;

  /// Every principal key currently stored for the entity type [T].
  ///
  /// The keys are the ids callers pass to [get] and [remove] — the bucket is
  /// keyed by principal key directly, so no storage prefix ever leaks into
  /// the result.
  Iterable<String> keysOf<T extends ZorphyEntityBase<Object?>>() =>
      _bucket<T>().keys.toList();

  /// The store's per-type bucket for [T], created on first use.
  ///
  /// A read on an unregistered type creates nothing: the empty map is
  /// transient until a write arrives, and a [ZfaStore] that never upserts [T]
  /// never holds a bucket for it.
  Map<String, _ErasedDocument> _bucket<T extends ZorphyEntityBase<Object?>>() {
    final type = T;
    return _documents.putIfAbsent(type, () => <String, _ErasedDocument>{});
  }
}
