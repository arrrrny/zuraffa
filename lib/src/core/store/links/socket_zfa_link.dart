import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'zfa_link.dart';

/// The NDJSON-framed [ZfaLink] over a Unix/TCP socket (ZFA-009).
///
/// Each [ZfaLinkEnvelope] is framed as one NDJSON line — `jsonEncode` of its
/// [ZfaLinkEnvelope.toWire] map followed by a newline. The receive side splits
/// the byte stream into lines, decodes each, and rebuilds the envelope; the
/// entity inside [ZfaLinkEnvelope.snapshotWire] is then validated at the trust
/// boundary by [ZfaLinkBinding] through the registered descriptor's `fromWire`,
/// so a malformed frame is rejected there and never applied. A line that is not
/// a structurally valid envelope is dropped, never crashing the receive loop.
///
/// The socket is caller-owned for its lifetime; [close] closes it.
final class SocketZfaLink implements ZfaLink {
  /// Creates a link over [socket].
  SocketZfaLink({required Socket socket}) : _socket = socket;

  final Socket _socket;
  Stream<ZfaLinkEnvelope>? _incoming;

  @override
  Stream<ZfaLinkEnvelope> get incoming => _incoming ??= _decode();

  Stream<ZfaLinkEnvelope> _decode() => _socket
      .cast<List<int>>()
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .asyncExpand((line) {
        if (line.trim().isEmpty) return const Stream<ZfaLinkEnvelope>.empty();
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, Object?>) {
            return Stream<ZfaLinkEnvelope>.value(
              ZfaLinkEnvelope.fromWire(decoded),
            );
          }
        } catch (_) {
          // A malformed frame is dropped, never crashes the receive loop.
        }
        return const Stream<ZfaLinkEnvelope>.empty();
      });

  @override
  void send(ZfaLinkEnvelope envelope) {
    _socket.writeln(jsonEncode(envelope.toWire()));
  }

  @override
  Future<void> close() => _socket.close();
}
