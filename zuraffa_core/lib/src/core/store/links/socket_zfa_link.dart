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
/// Two receive-boundary guards keep a hostile or buggy peer from taking the
/// link down: a configurable [maxFrameLength] caps how much an unterminated
/// line may accumulate before the connection is resynchronized (the input is
/// rejected, the receive loop stays alive), and decoder/socket error events are
/// handled at the boundary instead of escaping as unhandled async errors.
///
/// The socket is caller-owned for its lifetime; [close] closes it.
final class SocketZfaLink implements ZfaLink {
  /// Creates a link over [socket].
  ///
  /// [maxFrameLength] bounds a single NDJSON frame (an unterminated line) so a
  /// peer that streams bytes without a newline cannot grow the buffer without
  /// limit; an oversized frame is rejected and the buffer reset. It defaults to
  /// [defaultMaxFrameLength] bytes.
  SocketZfaLink({
    required Socket socket,
    this.maxFrameLength = defaultMaxFrameLength,
  }) : _socket = socket;

  /// The default maximum frame length (1 MiB) for an NDJSON envelope line.
  static const int defaultMaxFrameLength = 1024 * 1024;

  final Socket _socket;

  /// The maximum number of bytes an unterminated frame may accumulate.
  final int maxFrameLength;

  /// The decoded envelope stream, built once as a broadcast stream so a
  /// [ZfaLinkBinding] that `close()`s and `start()`s again can re-listen. The
  /// socket itself is single-subscription; this view fans its decoded envelopes
  /// out to whatever listener is current.
  late final Stream<ZfaLinkEnvelope> _incoming = _decode().asBroadcastStream();

  @override
  Stream<ZfaLinkEnvelope> get incoming => _incoming;

  Stream<ZfaLinkEnvelope> _decode() {
    var buffer = '';
    return _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .handleError((Object _) {
          // A decoder error (invalid UTF-8) or socket error is dropped here so
          // it never escapes as an unhandled async error in
          // ZfaLinkBinding.start(). Valid chunked UTF-8 still decodes.
        })
        .asyncExpand((chunk) {
          buffer += chunk;
          final text = buffer;
          final lastNewline = text.lastIndexOf('\n');
          final String complete;
          if (lastNewline == -1) {
            complete = '';
          } else {
            complete = text.substring(0, lastNewline);
            buffer = text.substring(lastNewline + 1);
          }
          // Bound the unterminated remainder before it can grow without limit:
          // an oversized frame is rejected and the buffer reset, resynchronizing
          // on the next newline.
          if (buffer.length > maxFrameLength) buffer = '';
          if (complete.isEmpty) {
            return const Stream<ZfaLinkEnvelope>.empty();
          }
          return Stream.fromIterable(complete.split('\n'))
              .map((line) {
                if (line.trim().isEmpty) return null;
                try {
                  final decoded = jsonDecode(line);
                  if (decoded is Map<String, Object?>) {
                    return ZfaLinkEnvelope.fromWire(decoded);
                  }
                } on Object catch (_) {
                  // A malformed frame is dropped, never crashes the receive loop.
                }
                return null;
              })
              .where((e) => e != null)
              .cast<ZfaLinkEnvelope>();
        });
  }

  /// Sends [envelope] as one NDJSON line.
  ///
  /// The write is buffered and fire-and-forget: a write error on a dead socket
  /// surfaces on the socket's stream, not from this call. A link that only
  /// sends must therefore keep [incoming] subscribed (e.g. via a
  /// [ZfaLinkBinding]) so a send failure is observed rather than escaping as an
  /// unhandled async error.
  @override
  void send(ZfaLinkEnvelope envelope) {
    _socket.writeln(jsonEncode(envelope.toWire()));
  }

  /// Destroys the socket, shutting down BOTH directions.
  ///
  /// [Socket.close] only half-closes the write direction; a peer that keeps its
  /// sending direction open would leave [incoming] delivering and retain the
  /// socket. [Socket.destroy] tears down both directions so reception ends and
  /// the resource is released.
  @override
  Future<void> close() async {
    _socket.destroy();
  }
}
