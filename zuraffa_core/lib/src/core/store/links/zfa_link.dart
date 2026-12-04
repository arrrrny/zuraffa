import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../zfa_document.dart';
import '../zfa_store.dart';
import '../zfa_type_registry.dart';

/// One unit of cross-process synchronization a [ZfaLink] moves between two
/// [ZfaStore]s (v8, ZFA-009).
///
/// An envelope is tagged with the descriptor's clean [typeName], the entity's
/// principal key [id], and a monotonic [revision]. It carries EITHER a full
/// document snapshot OR a patch delta:
///
/// * the **isolate fast path** carries the live typed [snapshot] / [patch]
///   objects — no wire encoding, the [SendPort] copy is the only cost;
/// * the **wire transports** ([SocketZfaLink], [VmServiceZfaLink]) carry the
///   [snapshotWire] map (the entity's `toWire()` form) plus an optional
///   [patchWire] map (the patch's `toWire()` form, for replay/diagnostics). The
///   receiver validates [snapshotWire] at the trust boundary via the registered
///   descriptor's `fromWire`, so a malformed frame is rejected, never applied.
///
/// The [revision] is the gap-detection key: a receiver that sees a revision
/// more than one past the last applied revision for an [id] knows a delta was
/// dropped and must resync (see [ZfaRevisionTracker]).
final class ZfaLinkEnvelope {
  /// Creates an envelope. At least one payload must be supplied.
  const ZfaLinkEnvelope({
    required this.typeName,
    required this.id,
    required this.revision,
    this.snapshot,
    this.patch,
    this.snapshotWire,
    this.patchWire,
  }) : assert(
         snapshot != null || patch != null || snapshotWire != null,
         'an envelope carries a snapshot, a patch, or a wire snapshot',
       );

  /// The descriptor's clean type name (e.g. `'Product'`).
  final String typeName;

  /// The principal key of the entity this envelope is about.
  final String id;

  /// The monotonic revision of this envelope for [id].
  final int revision;

  /// A live typed document snapshot — the isolate fast path.
  final ZfaDocument<Object?>? snapshot;

  /// A live typed patch delta — the isolate fast path (zero serialization).
  final ZorphyPatch<Object?>? patch;

  /// A wire-encoded document snapshot (the entity's `toWire()` form) — the
  /// socket / VM-service ingress, validated by `fromWire` at the boundary.
  final Map<String, Object?>? snapshotWire;

  /// A wire-encoded patch delta (the patch's `toWire()` form), carried for
  /// replay/diagnostics on the wire transports. The receiver applies the
  /// validated [snapshotWire], never this map directly.
  final Map<String, Object?>? patchWire;

  /// Whether this envelope carries a snapshot (typed or wire).
  bool get isSnapshot => snapshot != null || snapshotWire != null;

  /// Whether this envelope carries a patch (typed or wire).
  bool get isPatch => patch != null || patchWire != null;

  /// The JSON-safe wire form a [SocketZfaLink] / [VmServiceZfaLink] frames.
  ///
  /// Only the wire snapshot is serializable: a typed [snapshot] / [patch] is
  /// isolate-only, so an envelope that carries only those cannot cross a wire
  /// transport and throws rather than silently dropping the payload.
  Map<String, Object?> toWire() {
    final snapshot = snapshotWire;
    if (snapshot == null) {
      throw StateError(
        'a wire ZfaLinkEnvelope must carry snapshotWire; a typed snapshot or '
        'patch is isolate-only and cannot be serialized across a wire link',
      );
    }
    final patch = patchWire;
    return <String, Object?>{
      'typeName': typeName,
      'id': id,
      'revision': revision,
      'snapshot': snapshot,
      'patch': ?patch,
    };
  }

  /// Decodes the wire form a [SocketZfaLink] / [VmServiceZfaLink] received.
  ///
  /// Throws a [FormatException] on a structurally malformed frame; the entity
  /// inside [snapshotWire] is validated separately by the receiver's
  /// `descriptor.fromWire` at the trust boundary.
  factory ZfaLinkEnvelope.fromWire(Map<String, Object?> raw) {
    final typeName = raw['typeName'];
    final id = raw['id'];
    final revision = raw['revision'];
    final snapshot = raw['snapshot'];
    final patch = raw['patch'];
    if (typeName is! String ||
        id is! String ||
        revision is! int ||
        snapshot is! Map ||
        !snapshot.keys.every((k) => k is String)) {
      throw const FormatException('malformed ZfaLinkEnvelope wire form');
    }
    return ZfaLinkEnvelope(
      typeName: typeName,
      id: id,
      revision: revision,
      snapshotWire: Map<String, Object?>.from(snapshot),
      patchWire: patch is Map && patch.keys.every((k) => k is String)
          ? Map<String, Object?>.from(patch)
          : null,
    );
  }

  @override
  String toString() =>
      'ZfaLinkEnvelope<$typeName>($id, rev $revision, '
      '${isSnapshot ? 'snapshot' : 'patch'})';
}

/// A bidirectional cross-process transport for [ZfaLinkEnvelope]s (ZFA-009).
///
/// Three implementations ship:
/// - [IsolateZfaLink] — the zero-serialization fast path over
///   `SendPort`/`ReceivePort`;
/// - [VmServiceZfaLink] — a live `ZorphyPatch.toWire()` stream + `fromWire`
///   RPC bridge over the VM-service message channel;
/// - [SocketZfaLink] — NDJSON-framed envelopes over a Unix/TCP socket.
///
/// A link exposes the envelopes it receives as [incoming] and sends envelopes
/// with [send]; [close] releases the underlying resource. The link itself only
/// moves bytes/values — applying an envelope to a [ZfaStore] (with revision
/// gap detection and strict `fromWire` validation) is [ZfaLinkBinding]'s job.
abstract interface class ZfaLink {
  /// The stream of envelopes received on this link.
  Stream<ZfaLinkEnvelope> get incoming;

  /// Sends [envelope] across the link.
  void send(ZfaLinkEnvelope envelope);

  /// Closes the link, releasing its underlying resource.
  Future<void> close();
}

/// Per-id revision bookkeeping that flags a gap in a [ZfaLink] stream (ZFA-009).
///
/// A link delivers a monotonic [ZfaRevisionTracker.observe] revision per entity
/// id. The first envelope for an id is always contiguous; after that an
/// envelope is contiguous only when its revision is at most one past the last
/// applied revision. A skipped revision means a delta was dropped and the
/// receiver must resync that id from a full snapshot.
final class ZfaRevisionTracker {
  final Map<String, int> _lastApplied = <String, int>{};

  /// Records [revision] as the last applied for [id].
  ///
  /// Returns `true` when the revision is contiguous (the first for [id], or
  /// exactly one past the previous), `false` when it skips a revision (a gap)
  /// or is a duplicate/regressive delivery (at or below the last applied
  /// revision). A duplicate/regressive revision never rewinds the frontier, so
  /// an at-least-once transport's redelivery cannot make a real gap read as
  /// healed.
  bool observe(String id, int revision) {
    final last = _lastApplied[id];
    if (last != null && revision <= last) return false; // duplicate/regressive
    _lastApplied[id] = revision;
    return last == null || revision == last + 1;
  }

  /// The last revision applied for [id], or `null` when none has been.
  int? lastApplied(String id) => _lastApplied[id];

  /// Whether [revision] for [id] would skip a revision (a gap) without
  /// observing it.
  bool hasGap(String id, int revision) {
    final last = _lastApplied[id];
    return last != null && revision > last + 1;
  }

  /// Whether [revision] for [id] is contiguous with the last applied revision
  /// (the first for [id], or exactly one past it) — without recording it.
  bool isContiguous(String id, int revision) {
    final last = _lastApplied[id];
    return last == null || revision == last + 1;
  }

  /// Whether [revision] for [id] is a duplicate/regressive delivery (at or
  /// below the last applied revision) — without recording it.
  bool isDuplicateOrRegressive(String id, int revision) {
    final last = _lastApplied[id];
    return last != null && revision <= last;
  }

  /// Records [revision] as the last applied for [id] after a successful apply.
  ///
  /// A rejected envelope must never call this, so a lost mutation cannot make a
  /// later revision read as contiguous.
  void commit(String id, int revision) {
    _lastApplied[id] = revision;
  }
}

/// Binds a [ZfaLink] to a [ZfaStore] for one entity type [T] (ZFA-009).
///
/// The binding is the typed seam over the untyped transport: it sends typed
/// snapshots and patches as [ZfaLinkEnvelope]s, and applies every incoming
/// envelope for [T] to [store] — a wire snapshot is validated at the trust
/// boundary through the registered descriptor's `fromWire`, a typed snapshot is
/// upserted, and a typed patch (the isolate fast path) is applied through
/// [ZfaStore.applyPatch]. A malformed envelope is counted in [rejected] and
/// never applied, so a bad frame can never crash the receive loop or leak a raw
/// [TypeError]/[CastError].
///
/// ```dart
/// final binding = ZfaLinkBinding<Product>(
///   link: link,
///   registry: registry,
///   store: store,
/// )..start();
/// binding.sendPatch('sku-1', patch, revision: 1);
/// ```
final class ZfaLinkBinding<T extends ZorphyEntityBase<Object?>> {
  /// Creates a binding of [link] to [store] for the entity type [T] resolved
  /// through [registry].
  ZfaLinkBinding({
    required ZfaLink link,
    required ZfaTypeRegistry registry,
    required ZfaStore store,
  }) : _link = link,
       _registry = registry,
       _store = store;

  final ZfaLink _link;
  final ZfaTypeRegistry _registry;
  final ZfaStore _store;
  final ZfaRevisionTracker _tracker = ZfaRevisionTracker();
  StreamSubscription<ZfaLinkEnvelope>? _subscription;
  String? _typeName;

  /// The revision tracker recording every applied envelope's revision per id.
  ZfaRevisionTracker get tracker => _tracker;

  /// How many envelopes were rejected (malformed wire, undecodable snapshot, or
  /// a patch with no usable payload).
  int rejected = 0;

  /// How many envelopes skipped a revision (a detected gap).
  int gaps = 0;

  /// The descriptor's clean type name for [T].
  String get typeName => _typeName ??= _registry.resolve<T>().typeName;

  /// Subscribes to the link, applying every envelope for [T] to the store.
  ///
  /// Idempotent: a second call while a subscription is active returns without
  /// replacing it. Re-subscribing would cancel and re-listen the link's
  /// `incoming` stream, which is single-subscription on the isolate transport
  /// (a `ReceivePort` cannot be re-listened), so replacing it would stop
  /// reception. Cancel with [close] first to start a fresh subscription.
  void start() {
    if (_subscription != null) return;
    _subscription = _link.incoming.listen((envelope) {
      if (envelope.typeName != typeName) return;
      _apply(envelope);
    });
  }

  /// Sends the current document [snapshot] for [id] at [revision] as a typed
  /// snapshot envelope (the isolate fast path).
  void sendSnapshot(ZfaDocument<T> snapshot, {required int revision}) {
    _link.send(
      ZfaLinkEnvelope(
        typeName: typeName,
        id: snapshot.key.toString(),
        revision: revision,
        snapshot: snapshot,
      ),
    );
  }

  /// Sends [patch] for [id] at [revision] as a typed patch envelope (the
  /// isolate fast path).
  void sendPatch(String id, ZorphyPatch<T> patch, {required int revision}) {
    _link.send(
      ZfaLinkEnvelope(
        typeName: typeName,
        id: id,
        revision: revision,
        patch: patch,
      ),
    );
  }

  void _apply(ZfaLinkEnvelope envelope) {
    final id = envelope.id;
    final revision = envelope.revision;
    // A duplicate/regressive delivery (the normal shape of an at-least-once
    // transport): ignore it — never reapply, never rewind the frontier.
    if (_tracker.isDuplicateOrRegressive(id, revision)) return;
    final contiguous = _tracker.isContiguous(id, revision);
    if (!contiguous) gaps++;
    try {
      final wire = envelope.snapshotWire;
      if (wire != null) {
        final descriptor = _registry.resolve<T>();
        final entity = descriptor.fromWire(wire).getOrThrow();
        if (descriptor.principalKeyOf(entity).toString() != id) {
          throw const FormatException(
            'snapshot principal key mismatches envelope id',
          );
        }
        _store.upsert<T>(entity);
        _tracker.commit(id, revision);
        return;
      }
      final snapshot = envelope.snapshot;
      if (snapshot != null) {
        final value = snapshot.value as T;
        if (_registry.resolve<T>().principalKeyOf(value).toString() != id) {
          throw const FormatException(
            'snapshot principal key mismatches envelope id',
          );
        }
        _store.upsert<T>(value);
        _tracker.commit(id, revision);
        return;
      }
      final patch = envelope.patch;
      if (patch != null) {
        // A dependent patch that arrives after a gap would apply on top of a
        // stale base; reject it (the gap is already counted) and wait for a
        // full snapshot to resync the entity. A contiguous patch applies.
        if (!contiguous) {
          rejected++;
          return;
        }
        _store.applyPatch<T>(id, patch as ZorphyPatch<T>);
        _tracker.commit(id, revision);
        return;
      }
      rejected++;
    } on Object catch (_) {
      rejected++;
    }
  }

  /// Cancels the subscription and clears it so a subsequent [start] can
  /// re-subscribe. Closing the underlying link is the caller's job.
  Future<void> close() async {
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
  }
}
