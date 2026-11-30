import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../failure.dart';
import 'zfa_backend_partition.dart';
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
/// Identity is structured, never stringified (issue #2223): the outer index is
/// keyed by the entity's [Type] and each per-type bucket is keyed by the
/// **original** principal-key object, so two same-named types from different
/// libraries and two keys with the same `toString()` stay distinct documents.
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

  /// The per-type buckets, indexed by the entity's [Type] — not its display
  /// name — so two entity types from different libraries that share a clean
  /// descriptor name (two `Product`s) never collide. The original
  /// principal-key object is the inner key, so no `toString()` identity is ever
  /// formed (issue #2223).
  final Map<Type, _ErasedBucket> _buckets = <Type, _ErasedBucket>{};

  /// Stores [value], returning the [ZfaDocument] it is indexed under.
  ///
  /// The principal key is read through the registered descriptor and kept as
  /// the original object, so an upsert of an already-present key replaces the
  /// existing document.
  ZfaDocument<T> upsert<T extends ZorphyEntityBase<Object?>>(T value) {
    final descriptor = _registry.resolve<T>();
    return _bucket<T>().upsert(value, descriptor);
  }

  /// The document stored for [key], or `null` when nothing is stored.
  ZfaDocument<T>? get<T extends ZorphyEntityBase<Object?>>(Object key) =>
      _bucket<T>().get(key);

  /// Applies [patch] to the stored entity [key], returning the updated
  /// document.
  ///
  /// A patch that would change the principal key is rejected **before** any
  /// write (issue #2223): the old document stays intact and no new-key document
  /// appears. Throws a [StateError] via [AppFailure.notFound] when nothing is
  /// stored for [key] — a patch against a missing entity is a caller bug, not a
  /// silent no-op.
  ZfaDocument<T> applyPatch<T extends ZorphyEntityBase<Object?>>(
    Object key,
    ZorphyPatch<T> patch,
  ) {
    final descriptor = _registry.resolve<T>();
    return _bucket<T>().applyPatch(key, patch, descriptor);
  }

  /// Overlays [draftPatch] on the stored entity [key] without committing it,
  /// returning the optimistic [ZfaDocument] a view renders.
  ///
  /// The committed document is left untouched: a [preview] is the signal a
  /// reactive view shows while a real [applyPatch] is in flight, so it must
  /// never write through to the store. A preview that would move the principal
  /// key is rejected for the same reason [applyPatch] rejects it. Throws when
  /// nothing is stored for [key].
  ZfaDocument<T> preview<T extends ZorphyEntityBase<Object?>>(
    Object key,
    ZorphyPatch<T> draftPatch,
  ) {
    final descriptor = _registry.resolve<T>();
    return _bucket<T>().preview(key, draftPatch, descriptor);
  }

  /// Every document matching [query], ordered by its [ZfaQuery.orderBy].
  ///
  /// The query is evaluated in memory over the documents of the queried type —
  /// [ZfaQuery.matches] then [ZfaQuery.compareBy] — sorting the documents
  /// themselves, never their values alone, so two equal-valued documents keep
  /// their cardinality. The sort is **stable**: documents whose sort keys
  /// compare equal keep their insertion order (issue #2223), which a bare
  /// `List.sort` does not guarantee.
  List<ZfaDocument<T>> query<T extends ZorphyEntityBase<Object?>>(
    ZfaQuery<T> query,
  ) => _bucket<T>().query(query);

  /// A mock-first partition over this store for entity type [T] (v8, ZFA-014).
  ///
  /// The [ZfaBackend] is a thin view that seeds, queries, upserts and patches
  /// the same per-type bucket the store owns — a `Mock<Entity>DataSource` reads
  /// and writes through it with **zero standalone maps**, so a mutation is
  /// immediately visible to the next [query] (query visibility only; reactive
  /// push is a later layer's concern) and to any other backend over the same
  /// type.
  ///
  /// ```dart
  /// final backend = store.backend<Product>();
  /// backend.seed(ProductMockData.list(count: 10));
  /// ```
  ZfaBackend<T> backend<T extends ZorphyEntityBase<Object?>>() =>
      ZfaBackend<T>(this, _registry);

  /// Removes the document stored for [key], returning whether one was present.
  bool remove<T extends ZorphyEntityBase<Object?>>(Object key) =>
      _bucket<T>().remove(key);

  /// Observes mutations of the document stored at [key] for entity type [T].
  ///
  /// [onChanged] fires after any [upsert], [applyPatch] or [remove] that
  /// writes or removes the document at [key] — including mutations made by
  /// other [ZfaStore] callers, so every watcher on the key sees the change.
  /// [preview] never fires it: a draft is not a store mutation.
  ///
  /// Returns a [ZfaStoreSubscription] whose [ZfaStoreSubscription.cancel]
  /// stops the notifications; a long-lived watcher (e.g. a [ZfaUiState])
  /// must cancel it in its `dispose()`.
  ///
  /// ```dart
  /// final sub = store.watch<Product>('sku-1', () => print('changed'));
  /// store.upsert(product); // prints 'changed'
  /// sub.cancel();
  /// ```
  ZfaStoreSubscription watch<T extends ZorphyEntityBase<Object?>>(
    Object key,
    void Function() onChanged,
  ) => _bucket<T>().watch(key, onChanged);

  /// Every original principal-key object currently stored for the entity type
  /// [T].
  ///
  /// The keys are the objects callers pass to [get] and [remove] — the bucket
  /// is keyed by the original principal key, so no storage prefix or
  /// `toString()` rendering ever leaks into the result.
  Iterable<Object> keysOf<T extends ZorphyEntityBase<Object?>>() =>
      _bucket<T>().keys();

  /// The store's per-type bucket for [T], created on first use.
  ///
  /// A read on an unregistered type creates nothing observable: the empty
  /// bucket is transient until a write arrives, and a [ZfaStore] that never
  /// upserts [T] holds no documents for it. The single narrowing from the
  /// erased bucket back to `[_Bucket]<T>` is the one encapsulated adapter cast
  /// (issue #2223, requirement 6) — every per-[T] operation below is fully
  /// typed with no further cast and no `dynamic`.
  _Bucket<T> _bucket<T extends ZorphyEntityBase<Object?>>() {
    final existing = _buckets[T];
    if (existing != null) return existing as _Bucket<T>;
    final created = _Bucket<T>();
    _buckets[T] = created;
    return created;
  }
}

/// The erased base every per-type bucket is stored as, so the store holds a
/// homogeneous `Map<Type, _ErasedBucket>` and the only narrowing is the single
/// adapter cast in [ZfaStore._bucket].
abstract class _ErasedBucket {}

/// The private typed bucket adapter (issue #2223, requirement 6): one entity
/// type's documents keyed by their original principal-key object, with every
/// per-[T] operation expressed at the real type [T] — no `as ZfaDocument<T>`
/// cast and no `dynamic` payload anywhere in the algorithms. [ZfaStore._bucket]
/// hands back a `[_Bucket]<T>` already narrowed to the concrete entity type, so
/// [T] here IS that type and the body runs cast-free.
final class _Bucket<T extends ZorphyEntityBase<Object?>> extends _ErasedBucket {
  final Map<Object, ZfaDocument<T>> _documents = <Object, ZfaDocument<T>>{};

  /// Per-key change watchers registered through [ZfaStore.watch]. A mutation
  /// notifies a snapshot of the key's listeners, so a listener that subscribes
  /// another during delivery cannot disturb the pass. Each entry is guarded by
  /// its own active flag, so a listener that cancels another watcher mid-pass
  /// is skipped before its snapshot turn runs (issue #2242 review).
  final Map<Object, List<_KeyWatcher>> _keyWatchers =
      <Object, List<_KeyWatcher>>{};

  ZfaStoreSubscription watch(Object key, void Function() onChanged) {
    final listeners = _keyWatchers.putIfAbsent(key, () => <_KeyWatcher>[]);
    final registration = _KeyWatcher(onChanged);
    listeners.add(registration);
    return ZfaStoreSubscription(() {
      if (!registration.active) return;
      registration.active = false;
      listeners.remove(registration);
      if (listeners.isEmpty) _keyWatchers.remove(key);
    });
  }

  void _notifyKeyWatchers(Object key) {
    final listeners = _keyWatchers[key];
    if (listeners == null || listeners.isEmpty) return;
    for (final registration in listeners.toList(growable: false)) {
      // A watcher cancelled earlier in this pass must not fire (issue #2242).
      if (!registration.active) continue;
      try {
        registration.callback();
      } on Object catch (error) {
        // A throwing watcher must not abort delivery to the remaining
        // watchers or propagate out of the mutation that triggered it — that
        // would corrupt commit()'s result and skip undo recording even though
        // the store already changed (issue #2242 review). Defer the error to
        // the zone's error handler so the mutation completes normally.
        Zone.current.handleUncaughtError(error, StackTrace.current);
      }
    }
  }

  ZfaDocument<T> upsert(T value, ZorphyEntityDescriptor<T> descriptor) {
    final key = descriptor.principalKeyOf(value);
    final document = ZfaDocument<T>(
      key: key,
      value: value,
      typeName: descriptor.typeName,
    );
    _documents[key] = document;
    _notifyKeyWatchers(key);
    return document;
  }

  ZfaDocument<T>? get(Object key) => _documents[key];

  bool remove(Object key) {
    final removed = _documents.remove(key) != null;
    if (removed) _notifyKeyWatchers(key);
    return removed;
  }

  Iterable<Object> keys() => _documents.keys.toList();

  ZfaDocument<T> applyPatch(
    Object key,
    ZorphyPatch<T> patch,
    ZorphyEntityDescriptor<T> descriptor,
  ) {
    final existing = _documents[key];
    if (existing == null) {
      throw AppFailure.notFound(
        message: 'No <$T> stored for key "$key".',
        resourceType: descriptor.typeName,
        resourceId: '$key',
      );
    }
    final next = descriptor.applyPatch(existing.value, patch);
    final nextKey = descriptor.principalKeyOf(next);
    if (nextKey != existing.key) {
      throw StateError(
        'Patch would change the principal key of <${descriptor.typeName}> '
        'from "${existing.key}" to "$nextKey". A principal-key change is not '
        'atomic in place; use a separate move operation if movable identities '
        'are required.',
      );
    }
    final updated = ZfaDocument<T>(
      key: existing.key,
      value: next,
      typeName: descriptor.typeName,
    );
    _documents[existing.key] = updated;
    _notifyKeyWatchers(existing.key);
    return updated;
  }

  ZfaDocument<T> preview(
    Object key,
    ZorphyPatch<T> draftPatch,
    ZorphyEntityDescriptor<T> descriptor,
  ) {
    final existing = _documents[key];
    if (existing == null) {
      throw AppFailure.notFound(
        message: 'No <$T> stored for key "$key".',
        resourceType: descriptor.typeName,
        resourceId: '$key',
      );
    }
    final draft = descriptor.applyPatch(existing.value, draftPatch);
    final draftKey = descriptor.principalKeyOf(draft);
    if (draftKey != existing.key) {
      throw StateError(
        'Preview would change the principal key of '
        '<${descriptor.typeName}> from "${existing.key}" to "$draftKey".',
      );
    }
    return ZfaDocument<T>(
      key: existing.key,
      value: draft,
      typeName: descriptor.typeName,
    );
  }

  List<ZfaDocument<T>> query(ZfaQuery<T> query) {
    final matched = <(int, ZfaDocument<T>)>[];
    var index = 0;
    for (final document in _documents.values) {
      if (query.matches(document.value)) matched.add((index++, document));
    }
    matched.sort((a, b) {
      final byValue = query.compareBy(a.$2.value, b.$2.value);
      if (byValue != 0) return byValue;
      return a.$1.compareTo(b.$1);
    });
    return <ZfaDocument<T>>[for (final entry in matched) entry.$2];
  }
}

/// A [ZfaStore.watch] subscription: [cancel] stops the change notifications.
///
/// Mirrors [ZfaSignalSubscription] — a thin handle over a cancel closure, so
/// the store keeps no subscription registry of its own beyond the per-key
/// listener lists it hands out.
class ZfaStoreSubscription {
  ZfaStoreSubscription(this._cancel);

  final void Function() _cancel;

  /// Stops the notifications. Idempotent: cancelling twice is a no-op.
  void cancel() => _cancel();
}

/// A registered per-key watcher (issue #2242 review): the callback plus the
/// active flag the delivery loop checks before each invocation, so a watcher
/// cancelled mid-pass is skipped rather than run from the stale snapshot.
final class _KeyWatcher {
  _KeyWatcher(this.callback);

  final void Function() callback;
  bool active = true;
}
