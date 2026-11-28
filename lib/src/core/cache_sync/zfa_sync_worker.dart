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
  /// [Result.success] when the edits are disjoint, or
  /// [Result.failure] with [AppFailure.conflict] (carrying
  /// `localPatchWire` and `remotePatchWire`) when both sides changed the same
  /// field.
  Result<T, AppFailure> merge({
    required T baseSnapshot,
    required ZorphyPatch<T> localPatch,
    required T serverEntity,
  }) {
    final descriptor = _registry.resolve<T>();

    // 1. The server's change, expressed against the same base the local patch
    //    was computed from — the two patches are now comparable.
    final remotePatch = descriptor.diff(baseSnapshot, serverEntity);

    // 2. The exact fields both sides changed.
    final conflicts = descriptor.conflictingPaths(remotePatch, localPatch);

    // 4. A true field collision: surface both wire forms for resolution.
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
  /// A cleanly merged entry is dequeued; a conflicting entry stays in the
  /// outbox so a later pass (or a user resolution) can retry it. Returns one
  /// [Result] per drained entry, in drain order — a [Result.success] carrying
  /// the merged entity, or a [Result.failure] carrying the [AppFailure.conflict]
  /// that kept the entry queued.
  ///
  /// [fetchServer] returns the server's current entity for a key, or `null`
  /// when the server has no such entity (a delete since the base). A `null`
  /// server entity is treated as the empty change — `diff(base, base)` — so the
  /// local patch replays onto the base unchanged.
  Future<List<Result<T, AppFailure>>> flush({
    required Future<T?> Function(Object key) fetchServer,
  }) async {
    final results = <Result<T, AppFailure>>[];
    for (final entry in outbox.pending) {
      final serverEntity = await fetchServer(entry.key);
      final result = merge(
        baseSnapshot: entry.baseSnapshot,
        localPatch: entry.localPatch,
        serverEntity: serverEntity ?? entry.baseSnapshot,
      );
      results.add(result);
      // Only a clean merge drains the entry; a conflict stays queued.
      if (result.isSuccess) outbox.dequeue(entry.id);
    }
    return results;
  }
}
