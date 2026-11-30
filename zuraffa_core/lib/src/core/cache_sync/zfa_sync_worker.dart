import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../failure.dart';
import '../result.dart';
import '../store/zfa_type_registry.dart';
import 'zfa_sync_outbox.dart';

/// Drains a [ZfaSyncOutbox] with a deterministic three-way `ZorphyPatch` merge
/// (v8, ZFA-011).
///
/// For each queued entry the worker reconstructs the server-side change as a
/// patch against the same merge base the local patch was computed from, then
/// combines the two through the registered [ZorphyEntityDescriptor]:
///
/// 1. `remotePatch = descriptor.diff(baseSnapshot, serverEntity)` — what the
///    server changed since the common ancestor;
/// 2. `conflicts = descriptor.conflictingPaths(remotePatch, localPatch)` — the
///    exact set of fields BOTH sides changed;
/// 3. when [conflicts] is empty the patches are disjoint and merge cleanly via
///    `descriptor.composePatches(remotePatch, localPatch)` applied to the base
///    (list fields replace atomically rather than by fragile index diffs);
/// 4. when [conflicts] is not empty the merge surfaces
///    [AppFailure.conflict] carrying both patch wire forms, and the entry is
///    left in the outbox for a later resolution.
///
/// The worker is reflection-free and generic over the entity type [T]: it
/// resolves the entity's descriptor from [registry] and never names a concrete
/// entity, so the same worker serves any `@ZorphyEntity` under Dart AOT.
///
/// ```dart
/// final worker = ZfaSyncWorker<Product>(
///   registry: registry,
///   outbox: outbox,
/// );
/// final merged = worker.merge(
///   baseSnapshot: base,
///   localPatch: localPatch,
///   serverEntity: serverProduct,
/// );
/// ```
class ZfaSyncWorker<T extends ZorphyEntityBase<Object?>> {
  /// Creates a worker over [registry] (for the descriptor) and [outbox] (the
  /// queue it drains).
  ZfaSyncWorker({required ZfaTypeRegistry registry, required this.outbox})
    : _registry = registry;

  final ZfaTypeRegistry _registry;

  /// The outbox this worker drains.
  final ZfaSyncOutbox<T> outbox;

  /// Merges [localPatch] with the server's change to the same entity in one
  /// deterministic three-way pass.
  ///
  /// [baseSnapshot] is the common ancestor both sides diverged from;
  /// [serverEntity] is the server's current state. Returns the merged entity as
  /// [Result.success] when the edits are disjoint — or identical on every
  /// overlapping field — or [Result.failure] with [AppFailure.conflict]
  /// (carrying `localPatchWire` and `remotePatchWire`) when both sides changed
  /// the same field to different values.
  Result<T, AppFailure> merge({
    required T baseSnapshot,
    required ZorphyPatch<T> localPatch,
    required T serverEntity,
  }) {
    final descriptor = _registry.resolve<T>();

    // 1. The server's change, expressed against the same base the local patch
    //    was computed from — the two patches are now comparable.
    final remotePatch = descriptor.diff(baseSnapshot, serverEntity);

    // 2. The fields both sides changed, minus the paths where the two sides
    //    wrote the IDENTICAL value — `conflictingPaths` is path-based and
    //    value-blind, so the common both-agree case would otherwise surface a
    //    conflict that needs no resolution. Compose carries the agreed value.
    final conflicts = descriptor
        .conflictingPaths(remotePatch, localPatch)
        .where((path) => !_pathsAgree(path, localPatch, remotePatch))
        .toSet();

    // 4. A true field collision (a shared path, different values): surface
    //    both wire forms for resolution.
    if (conflicts.isNotEmpty) {
      return Result<T, AppFailure>.failure(
        AppFailure.conflict(
          message:
              'Sync conflict on <${descriptor.typeName}> at '
              '${conflicts.join(', ')}: local and server changed the same '
              'field.',
          localPatchWire: localPatch.toWire(),
          remotePatchWire: remotePatch.toWire(),
        ),
      );
    }

    // 3. Disjoint edits: compose remote then local over the base. composePatches
    //    threads left to right, so the result applies the server change first
    //    and the local change on top — list fields replace atomically.
    final composed = descriptor.composePatches(remotePatch, localPatch);
    final merged = descriptor.applyPatch(baseSnapshot, composed);
    return Result<T, AppFailure>.success(merged);
  }

  /// Drains the outbox, merging each entry against the server state
  /// [fetchServer] returns for its key.
  ///
  /// Entries sharing one key are threaded within the pass: once an entry of a
  /// key merges cleanly, its merged entity becomes the server state every
  /// later entry of that key merges against — the pass behaves as if each
  /// merged result were pushed before the next entry of the key is merged, so
  /// stacked offline edits on one key cannot undo each other through a stale
  /// server read.
  ///
  /// A cleanly merged entry is dequeued; a conflicting entry stays in the
  /// outbox so a later pass (or a user resolution) can retry it. Returns one
  /// [Result] per drained entry, in drain order — a [Result.success] carrying
  /// the merged entity, or a [Result.failure] carrying the [AppFailure.conflict]
  /// that kept the entry queued.
  ///
  /// [fetchServer] returns the server's current entity for a key, or `null`
  /// when the server has no such entity (a delete since the base). A delete
  /// since the base is a conflict for a non-empty local patch — replaying the
  /// patch would resurrect the deleted entity — and a no-op drain for an
  /// empty one, which has nothing to replay.
  Future<List<Result<T, AppFailure>>> flush({
    required Future<T?> Function(Object key) fetchServer,
  }) async {
    final results = <Result<T, AppFailure>>[];
    final latestMerged = <Object, T>{};
    final unresolvedKeys = <Object>{};
    for (final entry in outbox.pending) {
      if (unresolvedKeys.contains(entry.key)) {
        continue;
      }
      T? serverEntity;
      try {
        final threaded = latestMerged[entry.key];
        serverEntity = threaded ?? await fetchServer(entry.key);
      } on Object catch (_) {
        break;
      }
      if (serverEntity == null) {
        // A delete since the base. An empty local patch has nothing to
        // replay — drain it as a no-op. A non-empty one would resurrect the
        // deleted entity, so surface a conflict and keep the entry queued.
        if (entry.localPatch.isEmpty) {
          results.add(Result<T, AppFailure>.success(entry.baseSnapshot));
          outbox.dequeue(entry.id);
        } else {
          unresolvedKeys.add(entry.key);
          results.add(
            Result<T, AppFailure>.failure(
              AppFailure.conflict(
                message:
                    'Sync conflict on key <${entry.key}>: the entity was '
                    'deleted on the server since the offline edit was made.',
                localPatchWire: entry.localPatch.toWire(),
                remotePatchWire: const <String, Object?>{},
              ),
            ),
          );
        }
        continue;
      }
      final result = merge(
        baseSnapshot: entry.baseSnapshot,
        localPatch: entry.localPatch,
        serverEntity: serverEntity,
      );
      results.add(result);
      // Only a clean merge drains the entry; a conflict stays queued. A clean
      // merge also becomes the server state for the key's later entries.
      if (result.isSuccess) {
        latestMerged[entry.key] = result.getOrNull() as T;
        outbox.dequeue(entry.id);
      } else {
        unresolvedKeys.add(entry.key);
      }
    }
    return results;
  }
}

/// Whether the two patches carry the SAME value at [path] — the both-agree
/// case that is not a real conflict. [path] is a JSON pointer (`/title`);
/// a patch's wire map is keyed by the bare field name. Generic invariance
/// keeps the patches apart from `ZorphyPatch<Object?>`, so the values are
/// read through the wire maps, which are `Map<String, Object?>` for every T.
bool _pathsAgree<T extends ZorphyEntityBase<Object?>>(
  String path,
  ZorphyPatch<T> localPatch,
  ZorphyPatch<T> remotePatch,
) {
  final name = path.startsWith('/') ? path.substring(1) : path;
  final localWire = localPatch.toWire();
  final remoteWire = remotePatch.toWire();
  if (!localWire.containsKey(name) || !remoteWire.containsKey(name)) {
    return false;
  }
  return _deepEquals(localWire[name], remoteWire[name]);
}

/// Structural equality over patch wire values, which may be nested lists and
/// maps (atomic list replacements, map deltas), not just scalars.
bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !_deepEquals(a[key], b[key])) return false;
    }
    return true;
  }
  return a == b;
}
