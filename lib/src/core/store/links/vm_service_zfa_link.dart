import 'dart:async';

import 'zfa_link.dart';

/// The [ZfaLink] that bridges a live `ZorphyPatch.toWire()` stream and a
/// `fromWire` RPC decode over the VM-service message channel (ZFA-009).
///
/// The VM service speaks JSON-RPC objects over a duplex channel, so this link
/// frames each [ZfaLinkEnvelope] as one JSON object ([ZfaLinkEnvelope.toWire])
/// on [outgoing] and rebuilds it from each object on [incoming]. The channel is
/// caller-owned — in production it is the VM-service client's message stream
/// and sink; the link only shapes envelopes onto it. As with every wire
/// transport, the receiver validates the snapshot through the registered
/// descriptor's `fromWire` at the trust boundary (see [ZfaLinkBinding]).
///
/// A message that is not a structurally valid envelope is dropped, never
/// crashing the receive loop.
final class VmServiceZfaLink implements ZfaLink {
  /// Creates a link over the [incoming] message stream and [outgoing] sink.
  VmServiceZfaLink({
    required Stream<Map<String, Object?>> incoming,
    required StreamSink<Map<String, Object?>> outgoing,
  }) : _incoming = incoming,
       _outgoing = outgoing;

  final Stream<Map<String, Object?>> _incoming;
  final StreamSink<Map<String, Object?>> _outgoing;
  Stream<ZfaLinkEnvelope>? _decoded;

  @override
  Stream<ZfaLinkEnvelope> get incoming => _decoded ??= _incoming.asyncExpand((
    message,
  ) {
    try {
      return Stream<ZfaLinkEnvelope>.value(ZfaLinkEnvelope.fromWire(message));
    } catch (_) {
      // A malformed message is dropped, never crashes the receive loop.
    }
    return const Stream<ZfaLinkEnvelope>.empty();
  });

  @override
  void send(ZfaLinkEnvelope envelope) {
    _outgoing.add(envelope.toWire());
  }

  /// The channel is caller-owned; closing the link leaves it open.
  @override
  Future<void> close() => Future<void>.value();
}
