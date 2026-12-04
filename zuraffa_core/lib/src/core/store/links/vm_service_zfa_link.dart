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
    } on Object catch (_) {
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

/// The [ZfaLink] that bridges [ZfaLinkEnvelope]s onto the Dart VM-service
/// JSON-RPC message channel (ZFA-009).
///
/// The VM service is a JSON-RPC duplex channel: it delivers events as
/// `streamNotify` requests whose payload lives under `params.event`, and it
/// expects outgoing requests to carry a `method`, `params` and `id`. This link
/// is the adapter [VmServiceZfaLink] deliberately does not apply itself:
///
/// * incoming — only `streamNotify` requests are link events; the link unwraps
///   `params.event` and hands that payload to [ZfaLinkEnvelope.fromWire], so
///   the JSON-RPC wrapper messages are never mistaken for envelopes;
/// * outgoing — each envelope is wrapped as a JSON-RPC request `{jsonrpc,
///   method, params, id}` under the extension [method].
///
/// [method] names the VM-service extension the protocol uses (a peer registers
/// or handles the same method); it defaults to [defaultMethod]. A message that
/// is not a `streamNotify` request, or whose event is not a structurally valid
/// envelope, is dropped, never crashing the receive loop.
final class VmServiceRpcZfaLink implements ZfaLink {
  /// Creates a link over the raw VM-service [incoming] message stream and
  /// [outgoing] sink, framing envelopes under the extension [method].
  VmServiceRpcZfaLink({
    required Stream<Map<String, Object?>> incoming,
    required StreamSink<Map<String, Object?>> outgoing,
    this.method = defaultMethod,
    int nextId = 1,
  }) : _incoming = incoming,
       _outgoing = outgoing,
       _nextId = nextId;

  /// The default VM-service extension method the link frames envelopes under.
  static const String defaultMethod = 'zuraffa.link.notify';

  final Stream<Map<String, Object?>> _incoming;
  final StreamSink<Map<String, Object?>> _outgoing;

  /// The VM-service extension method outgoing requests carry.
  final String method;
  int _nextId;
  Stream<ZfaLinkEnvelope>? _decoded;

  @override
  Stream<ZfaLinkEnvelope> get incoming => _decoded ??= _incoming
      .map<Map<String, Object?>?>((message) {
        final m = message['method'];
        // Link events arrive either as the VM service's `streamNotify` push or
        // as a request under our own extension [method]; anything else (a
        // response, a different extension) is not a link event.
        if (m != 'streamNotify' && m != method) return null;
        final params = message['params'];
        if (params is! Map) return null;
        final event = params['event'];
        if (event is! Map<String, Object?>) return null;
        // A real VM-service `Extension` event wraps its payload under
        // `extensionData`; the Event object itself (kind/extensionKind/...) is
        // not an envelope, so unwrap the payload before decoding. Events in the
        // adapter's own framing (the envelope directly under `event`) decode as
        // before; an Extension event with no map payload is dropped.
        if (event['kind'] == 'Extension') {
          final data = event['extensionData'];
          return data is Map<String, Object?> ? data : null;
        }
        return event;
      })
      .where((event) => event != null)
      .cast<Map<String, Object?>>()
      .asyncExpand((event) {
        try {
          return Stream<ZfaLinkEnvelope>.value(ZfaLinkEnvelope.fromWire(event));
        } on Object catch (_) {
          // A malformed event is dropped, never crashes the receive loop.
        }
        return const Stream<ZfaLinkEnvelope>.empty();
      });

  @override
  void send(ZfaLinkEnvelope envelope) {
    _outgoing.add(<String, Object?>{
      'jsonrpc': '2.0',
      'method': method,
      'id': _nextId++,
      'params': <String, Object?>{'event': envelope.toWire()},
    });
  }

  /// The channel is caller-owned; closing the link leaves it open.
  @override
  Future<void> close() => Future<void>.value();
}
