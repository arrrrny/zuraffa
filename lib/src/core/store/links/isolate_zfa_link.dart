import 'dart:isolate';

import 'zfa_link.dart';

/// The zero-serialization [ZfaLink] fast path over `SendPort`/`ReceivePort`
/// (ZFA-009).
///
/// An [IsolateZfaLink] pairs the [ReceivePort] it reads with the [SendPort] it
/// writes. Because both ends live in the same Dart isolate graph, the typed
/// [ZfaLinkEnvelope.snapshot] / [ZfaLinkEnvelope.patch] objects cross the link
/// with no wire encoding — the port's object copy is the only cost, which is
/// what makes this the fast path a background isolate's [ZfaStore] mutations
/// propagate through within one event-loop turn.
///
/// Wire the two ends to two real isolates by giving each its own
/// [ReceivePort] and handing the opposite [SendPort] to the spawned isolate:
///
/// ```dart
/// final mainToWorker = ReceivePort();
/// final workerToMain = ReceivePort();
/// final main = IsolateZfaLink(receive: workerToMain, send: mainToWorker.sendPort);
/// final worker = IsolateZfaLink(receive: mainToWorker, send: workerToMain.sendPort);
/// ```
final class IsolateZfaLink implements ZfaLink {
  /// Creates a link that reads [receive] and writes [send].
  IsolateZfaLink({required ReceivePort receive, required SendPort send})
    : _receive = receive,
      _send = send;

  final ReceivePort _receive;
  final SendPort _send;
  Stream<ZfaLinkEnvelope>? _incoming;

  @override
  Stream<ZfaLinkEnvelope> get incoming => _incoming ??= _receive
      .map<ZfaLinkEnvelope?>((m) => m is ZfaLinkEnvelope ? m : null)
      .where((m) => m != null)
      .cast<ZfaLinkEnvelope>();

  @override
  void send(ZfaLinkEnvelope envelope) => _send.send(envelope);

  @override
  Future<void> close() async {
    _receive.close();
  }
}
