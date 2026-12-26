// Part of the generated root library, split per issue #2598 so the root
// stays under the 600-LOC ceiling. Holds only the private persistence
// machinery as top-level helpers; every helper takes its owning instance
// first and reaches private fields through that instance. Public API,
// signatures and behavior are unchanged.

part of '../persistent_store_adapter.dart';

// --- watch / snapshot ------------------------------------------------

/// Emits a change notification on the shared change stream; a closed
/// stream is quiet.
void _notify<T extends ZorphyEntityBase<Object?>>(
  PersistentStoreDataSource<T> adapter,
) {
  if (adapter._changes.isClosed) return;
  adapter._changes.add(null);
}

/// The entities matching [where] through the reactive query window.
List<T> _snapshot<T extends ZorphyEntityBase<Object?>>(
  PersistentStoreDataSource<T> adapter,
  ZorphyFilter<T>? where,
) {
  return adapter.query(where: where).all();
}

// --- mutation serialization ------------------------------------------

/// Runs [body] after every mutation already issued for [key] (and every
/// bulk mutation) settled. A mutation issued on a disposed adapter is
/// refused.
Future<R> _serialized<T extends ZorphyEntityBase<Object?>, R>(
  PersistentStoreDataSource<T> adapter,
  Object key,
  Future<R> Function() body,
) {
  if (adapter._disposed) {
    throw ZfaMisuseError(
      'the adapter is disposed',
      fixHint:
          'dispose the adapter after its last mutation, then open a new one',
    );
  }
  final String identity;
  try {
    identity = zfaPrincipalKeyDigest(adapter._descriptor, key);
  } on Object {
    // An unaddressable key: [body] refuses it exactly as before, and no
    // mutation of it can ever be durable, so there is nothing to order.
    return body();
  }
  final previous = Future.wait<void>(<Future<void>>[
    adapter._mutations[identity] ?? Future<void>.value(),
    adapter._barrier,
  ]);
  final result = previous.then((_) => body());
  final tail = result.then<void>((_) {}, onError: (Object _) {});
  adapter._mutations[identity] = tail;
  unawaited(
    tail.whenComplete(() {
      if (identical(adapter._mutations[identity], tail)) {
        unawaited(adapter._mutations.remove(identity));
      }
    }),
  );
  return result;
}

/// Runs [body] after every mutation already issued settled, and holds
/// later mutations until it does.
Future<R> _serializedAll<T extends ZorphyEntityBase<Object?>, R>(
  PersistentStoreDataSource<T> adapter,
  Future<R> Function() body,
) {
  if (adapter._disposed) {
    throw ZfaMisuseError(
      'the adapter is disposed',
      fixHint:
          'dispose the adapter after its last mutation, then open a new one',
    );
  }
  final previous = Future.wait<void>(<Future<void>>[
    adapter._barrier,
    ...adapter._mutations.values,
  ]);
  final result = previous.then((_) => body());
  final tail = result.then<void>((_) {}, onError: (Object _) {});
  adapter._barrier = tail;
  unawaited(
    tail.whenComplete(() {
      if (identical(adapter._barrier, tail)) {
        adapter._barrier = Future<void>.value();
      }
    }),
  );
  return result;
}

// --- durable-write reconciliation -------------------------------------

/// Makes the durable row agree with the mirror after a patch whose
/// publication did not match the row it wrote.
Future<void> _reconcilePatch<T extends ZorphyEntityBase<Object?>>(
  PersistentStoreDataSource<T> adapter,
  Object key,
  T written,
) async {
  try {
    await adapter._rows.erase(
      adapter._descriptor.typeName,
      adapter._descriptor.zfaPrincipalKeyOf(written),
    );
    final T? mirror = adapter._store.read<T>(adapter._descriptor, key);
    if (mirror != null) await _persist(adapter, mirror);
  } on Object catch (_) {
    // Best effort: the caller answers the patch failure it saw.
  }
}

// --- hydration ---------------------------------------------------------

/// Hydrates every persisted row into the mirror, decoding each through
/// the schema-migration and strict boundary seam.
Future<Result<List<T>, AppFailure>> _decodeAll<
  T extends ZorphyEntityBase<Object?>
>(PersistentStoreDataSource<T> adapter, List<Map<String, Object?>> rows) async {
  final decoded = <T>[];
  for (final raw in rows) {
    final result = await adapter._store.decode<T>(
      adapter._descriptor,
      raw,
      mode: ZorphyWireMode.strict,
    );
    switch (result) {
      case Ok(:final value):
        decoded.add(value);
      case Err(:final failure):
        return Result<List<T>, AppFailure>.err(failure);
    }
  }
  return Result<List<T>, AppFailure>.ok(List<T>.unmodifiable(decoded));
}

// --- durable write path -------------------------------------------------

/// Persists [entity] through the mechanism's rows driver.
Future<void> _persist<T extends ZorphyEntityBase<Object?>>(
  PersistentStoreDataSource<T> adapter,
  T entity,
) async {
  final key = adapter._descriptor.zfaPrincipalKeyOf(entity);
  // The store buckets by this digest and refuses a key kind it has
  // no canonical form for, so refuse it before the row is written:
  // a persisted row under such a key can never be read back.
  zfaPrincipalKeyDigest(adapter._descriptor, key);
  await adapter._rows.put(
    adapter._descriptor.typeName,
    key,
    adapter._descriptor.toWire(entity),
  );
}

/// Persists every write [mutation] applied, in staged order.
Future<void> _flush<T extends ZorphyEntityBase<Object?>>(
  PersistentStoreDataSource<T> adapter,
  ZfaStoreMutation mutation,
) async {
  for (final entry in mutation.entries) {
    if (entry.kind == ZfaStoreMutationKind.delete) {
      await adapter._rows.erase(entry.typeName, entry.key);
      continue;
    }
    final entity = entry.entity;
    if (entity == null) continue;
    await adapter._rows.put(
      entry.typeName,
      entry.key,
      adapter._store.registry.require(entry.typeName).toWire(entity),
    );
  }
}
