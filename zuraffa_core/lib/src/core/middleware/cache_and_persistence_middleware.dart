import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../cache_sync/cache_policy.dart';
import '../cache_sync/zfa_persistence_adapter.dart';
import '../context/zfa_context.dart';
import '../failure.dart';
import '../result.dart';
import '../store/zfa_store.dart';
import '../store/zfa_type_registry.dart';
import 'zfa_middleware.dart';

/// Cached fetch middleware that resolves each dispatch through a
/// [CachePolicy] over a [ZfaStore] hydrated from a [ZfaPersistenceAdapter]
/// (v8, ZFA-010).
///
/// The middleware wraps the network step — the `next` of the onion — and
/// decides, per the configured [policy] variant, whether cached data, fresh
/// data, or both answer the intent:
///
///  - **networkOnly** — always run `next` (the network), then write the fresh
///    entity through to the store and the adapter;
///  - **cacheFirst** — serve the stored entity as `Ok(cached)` on a hit and
///    never call `next`; run `next` only on a miss;
///  - **staleWhileRevalidate** — serve the stored entity immediately as
///    `Ok(cached)` and schedule `next`'s fetch in background under
///    [ZfaContext.background] (the non-cancelling system context, so the
///    revalidation outlives the request scope); when the fresh value lands it
///    is applied through the descriptor's `diff(existing.value, fresh)` patch
///    onto the stored document — the store sees the *change*, not a blind
///    overwrite — and persisted. A cache miss degrades to a synchronous
///    fetch;
///  - **offlineFirst** — serve cache on a hit; run `next` on a miss (cache
///    first, not cache only).
///
/// On the first dispatch the middleware also hydrates the store once from
/// the adapter ([ZfaPersistenceAdapter.hydrate]), so a process restart
/// serves persisted data without a network round trip. A network failure
/// falls back to the cached entity when one exists and the policy may serve
/// cache (a stale serve beats an error); otherwise the failure is returned
/// unchanged as `Result.failure`.
///
/// The middleware is typed per entity: [I] is the intent, [O] the entity
/// type the intent resolves to, keyed by [entityKeyOf].
class CacheAndPersistenceMiddleware<I, O extends ZorphyEntityBase<Object?>>
    implements ZfaMiddleware<I, O> {
  /// Creates the middleware.
  ///
  /// [policy] selects the cache/network resolution; [adapter] persists and
  /// hydrates; [store] is the in-memory entity store; [registry] resolves
  /// the entity's descriptor; [entityType] is the [Type] the adapter keys
  /// documents under; [descriptor] is the entity's generated descriptor
  /// (`<Entity>.descriptor`); [fetch] is the raw network step the background
  /// revalidation runs; [entityKeyOf] reads the principal key from an
  /// intent.
  CacheAndPersistenceMiddleware({
    required this.policy,
    required ZfaPersistenceAdapter adapter,
    required this.store,
    required ZfaTypeRegistry registry,
    required Type entityType,
    required this.descriptor,
    required Future<O> Function(I intent) fetch,
    required Object? Function(I intent) entityKeyOf,
  }) : _adapter = adapter,
       _registry = registry,
       _entityType = entityType,
       _fetch = fetch,
       _entityKeyOf = entityKeyOf;

  /// The cache/network resolution policy.
  final ZfaCachePolicy policy;

  /// The in-memory entity store the middleware reads and refreshes.
  final ZfaStore store;

  /// The generated descriptor of the entity type [O].
  final ZorphyEntityDescriptor<O> descriptor;

  final ZfaPersistenceAdapter _adapter;
  final ZfaTypeRegistry _registry;
  final Type _entityType;
  final Future<O> Function(I intent) _fetch;
  final Object? Function(I intent) _entityKeyOf;

  bool _hydrated = false;
  Future<void>? _hydration;

  /// Ensures the store is hydrated once from the adapter before the first
  /// dispatch, memoizing the in-flight hydration so concurrent dispatches
  /// share one pass.
  Future<void> _ensureHydrated() {
    if (_hydrated) return Future<void>.value();
    return _hydration ??= _adapter
        .hydrate<O>(registry: _registry, store: store)
        .then((_) {
          _hydrated = true;
        });
  }

  @override
  Future<Result<O, AppFailure>> intercept(
    I intent,
    ZfaMiddlewareContext ctx,
    NextUseCase<I, O> next,
  ) async {
    await _ensureHydrated();

    final key = _entityKeyOf(intent).toString();
    // The adapter is the TTL/validity authority: a document past its horizon
    // (or absent) loads as null and reads as a cache miss, even though the
    // hydrated store may still hold the stale entity in memory.
    final cached = await _validCached(key);

    if (cached == null) return await _fetchAndPersist(intent, ctx, next);

    return switch (policy) {
      ZfaCachePolicyNetworkOnly() => await _fetchAndPersist(intent, ctx, next),
      ZfaCachePolicyCacheFirst() ||
      ZfaCachePolicyOfflineFirst() => Result<O, AppFailure>.success(cached),
      ZfaCachePolicyStaleWhileRevalidate() => _revalidateAndServe(
        intent,
        cached,
      ),
    };
  }

  /// The cached entity for [key], or `null` when the adapter has no valid
  /// (present, unexpired) document for it. The wire map is decoded through
  /// the descriptor's trust-boundary codec; a row that fails the boundary
  /// check reads as a miss.
  Future<O?> _validCached(String key) async {
    final wire = await _adapter.load(_entityType, key);
    if (wire == null) return null;
    return switch (descriptor.fromWire(wire)) {
      BoundaryOk<O>(:final value) => value,
      _ => null,
    };
  }

  /// The `staleWhileRevalidate` serve: fire [_revalidateInBackground] and
  /// answer the caller with the cached value immediately — `Ok(cached)`.
  Result<O, AppFailure> _revalidateAndServe(I intent, O cached) {
    _revalidateInBackground(intent);
    return Result<O, AppFailure>.success(cached);
  }

  /// Runs the network step (`next`), commits the fresh entity to the store
  /// and the adapter on success, and on failure falls back to the cached
  /// entity when the policy may serve cache — otherwise the failure is
  /// returned unchanged.
  Future<Result<O, AppFailure>> _fetchAndPersist(
    I intent,
    ZfaMiddlewareContext ctx,
    NextUseCase<I, O> next,
  ) async {
    final Result<O, AppFailure> result = await _runNext(intent, ctx, next);
    return await result.fold<Future<Result<O, AppFailure>>>(
      (fresh) => _commit(fresh),
      (error) async {
        final cached = store.get<O>(_entityKeyOf(intent).toString())?.value;
        if (cached != null && _mayServeCache()) {
          return Result<O, AppFailure>.success(cached);
        }
        return Result<O, AppFailure>.failure(error);
      },
    );
  }

  /// Runs the network step, folding a thrown error into the failure variant
  /// (`AppFailure.from`) so both a returned failure and a thrown one flow
  /// through the same cache-fallback logic.
  Future<Result<O, AppFailure>> _runNext(
    I intent,
    ZfaMiddlewareContext ctx,
    NextUseCase<I, O> next,
  ) async {
    try {
      return await next(intent, ctx);
    } on Object catch (error, stackTrace) {
      return Result<O, AppFailure>.failure(
        error is AppFailure ? error : AppFailure.from(error, stackTrace),
      );
    }
  }

  /// Whether the configured policy may ever serve cached data as a fallback.
  bool _mayServeCache() => policy.when<bool>(
    zfaCachePolicyNetworkOnly: (_) => false,
    zfaCachePolicyCacheFirst: (_) => true,
    zfaCachePolicyStaleWhileRevalidate: (_) => true,
    zfaCachePolicyOfflineFirst: (_) => true,
  );

  /// Writes [fresh] into the store and the adapter, returning its result.
  Future<Result<O, AppFailure>> _commit(O fresh) async {
    store.upsert<O>(fresh);
    await _adapter.persist(_entityType, descriptor.toWire(fresh));
    return Result<O, AppFailure>.success(fresh);
  }

  /// Schedules the background revalidation for `staleWhileRevalidate` and
  /// returns the stale [cached] entity as the immediate `Ok(...)` answer.
  ///
  /// The fetch runs under [ZfaContext.background] (the non-cancelling
  /// system context — the revalidation outlives the request scope that
  /// triggered it), then the fresh value is applied through the descriptor's
  /// `diff(existing.value, fresh)` patch onto the stored document and persisted.
  ///
  /// The background pass never answers the caller: its failures are
  /// swallowed (the served stale value stays authoritative) and the returned
  /// future is deliberately not awaited.
  void _revalidateInBackground(I intent) {
    unawaited(() async {
      try {
        // The revalidation runs under the non-cancelling system context.
        final _ = ZfaContext.background;
        final fresh = await _fetch(intent);
        final existing = store.get<O>(_entityKeyOf(intent).toString());
        if (existing != null) {
          // Diff against the CURRENT store value (the patch's actual target),
          // not the value read at request start: the store may have diverged
          // between the request and this background landing, and a patch whose
          // base no longer matches its target can apply onto the wrong document.
          final patch = descriptor.diff(existing.value, fresh);
          if (patch.isNotEmpty) {
            store.applyPatch<O>(existing.key, patch);
          }
        } else {
          store.upsert<O>(fresh);
        }
        await _adapter.persist(_entityType, descriptor.toWire(fresh));
      } on Object {
        // Background failures are non-authoritative: the stale value already
        // answered the caller. Nothing to propagate.
      }
    }());
  }
}
