import 'package:zorphy_annotation/zorphy_annotation.dart';

/// A queued offline mutation (v8, ZFA-011).
///
/// An entry pairs the [localPatch] the user made while offline with the
/// [baseSnapshot] the patch was computed against — the common ancestor a
/// three-way merge needs — and the principal [key] of the entity it edits. The
/// optional [intentDigest] is the canonical `intentDigest()` of the intent that
/// produced the patch, so a receiver can verify a replay against it.
///
/// The entry is immutable: the worker reads [localPatch] and [baseSnapshot]
/// to merge, and never rewrites them in place.
class ZfaSyncEntry<T extends ZorphyEntityBase<Object?>> {
  /// Creates a sync entry.
  const ZfaSyncEntry({
    required this.id,
    required this.key,
    required this.localPatch,
    required this.baseSnapshot,
    this.intentDigest,
  });

  /// The entry's unique id, assigned by the outbox at [ZfaSyncOutbox.enqueue].
  final String id;

  /// The principal key of the entity this patch edits.
  final Object key;

  /// The mutation the user made offline.
  final ZorphyPatch<T> localPatch;

  /// The entity state [localPatch] was computed against — the merge base.
  final T baseSnapshot;

  /// The canonical `intentDigest()` of the producing intent, when it carries
  /// replay metadata.
  final String? intentDigest;
}

/// An offline-first queue of [ZfaSyncEntry]s waiting to be merged and pushed
/// (v8, ZFA-011).
///
/// The outbox is the staging side of offline-first sync: a mutation made with
/// no connectivity is [enqueue]d here instead of being dropped, and a
/// [ZfaSyncWorker] later drains it with a deterministic three-way merge. It is
/// reflection-free and generic over the entity type [T]; every entry's patch
/// and base snapshot flow through the registered
/// [ZorphyEntityDescriptor] the worker resolves, so the same outbox serves any
/// `@ZorphyEntity` under Dart AOT.
///
/// The queue is **in-memory** — entries and their snapshots live in a plain
/// list, and ids are assigned from a counter that restarts per instance, so a
/// process restart loses the queue and ids are unique only within one outbox
/// instance. An app that needs mutations to survive a restart must persist
/// them itself (e.g. snapshot `pending` through each entry's `toWire()`-able
/// patch and base into its own store and re-`enqueue` on boot); this class
/// deliberately ships no storage backend so the host chooses its own.
///
/// Ordering is insertion order, and ids are unique within one outbox, so
/// [dequeue] removes exactly the named entry and leaves the rest untouched.
///
/// ```dart
/// final outbox = ZfaSyncOutbox<Product>();
/// outbox.enqueue(
///   key: product.id,
///   localPatch: ProductPatch.diff(base, edited),
///   baseSnapshot: base,
///   intentDigest: intent.intentDigest(),
/// );
/// ```
class ZfaSyncOutbox<T extends ZorphyEntityBase<Object?>> {
  final List<ZfaSyncEntry<T>> _entries = <ZfaSyncEntry<T>>[];
  var _sequence = 0;

  /// Enqueues [localPatch] against [baseSnapshot] for the entity [key] and
  /// returns the stored entry (carrying its assigned [ZfaSyncEntry.id]).
  ///
  /// [intentDigest] is the canonical digest of the producing intent, when one
  /// exists. An empty patch is still enqueued as-is — the worker decides
  /// whether it merges to a no-op — so the outbox never silently drops a
  /// caller's mutation.
  ZfaSyncEntry<T> enqueue({
    required Object key,
    required ZorphyPatch<T> localPatch,
    required T baseSnapshot,
    String? intentDigest,
  }) {
    final entry = ZfaSyncEntry<T>(
      id: 'zfa-sync-${_sequence++}',
      key: key,
      localPatch: localPatch,
      baseSnapshot: baseSnapshot,
      intentDigest: intentDigest,
    );
    _entries.add(entry);
    return entry;
  }

  /// Every queued entry, in insertion order (read-only view).
  List<ZfaSyncEntry<T>> get pending =>
      List<ZfaSyncEntry<T>>.unmodifiable(_entries);

  /// Whether the outbox holds no entries.
  bool get isEmpty => _entries.isEmpty;

  /// Whether the outbox holds at least one entry.
  bool get isNotEmpty => _entries.isNotEmpty;

  /// The number of queued entries.
  int get length => _entries.length;

  /// Removes the entry with [id], returning whether one was present.
  ///
  /// Only the named entry is removed; every other entry keeps its place and
  /// its id.
  bool dequeue(String id) {
    for (var i = 0; i < _entries.length; i++) {
      if (_entries[i].id == id) {
        _entries.removeAt(i);
        return true;
      }
    }
    return false;
  }
}
