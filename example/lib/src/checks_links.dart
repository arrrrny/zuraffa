import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:zuraffa/zuraffa.dart';

import 'example_harness.dart';

final class ExampleCounterPatch implements ZorphyPatch<int> {
  const ExampleCounterPatch(this.value);

  final int value;

  @override
  bool get isEmpty => false;

  @override
  bool get isNotEmpty => true;

  @override
  int apply(int target) => value;

  @override
  ZorphyPatch<int> compose(ZorphyPatch<int> next) => next;

  @override
  ZorphyPatch<int> invert(int before) => ExampleCounterPatch(before);

  @override
  Map<String, Object?> toWire() => <String, Object?>{'value': value};

  @override
  Set<String> get changedPaths => const <String>{'/value'};
}

ExampleCounterPatch _decodeCounter(Map<String, Object?> wire) =>
    ExampleCounterPatch(wire['value']! as int);

void _echoIsolate(SendPort hostPort) {
  final inbox = ReceivePort();
  hostPort.send(inbox.sendPort);
  inbox.listen((message) {
    if (message == 'stop') {
      inbox.close();
      return;
    }
    hostPort.send(message);
  });
}

Future<void> _waitFor(bool Function() predicate, String label) async {
  for (var i = 0; i < 200; i++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw ExampleAssertionError('Timed out waiting for: $label');
}

/// REQ-06: Cross-boundary link adapters (`InProcessZfaLink`,
/// `IsolateZfaLinkAdapter`, `SocketZfaLinkAdapter`).
Future<void> checkReq06LinkAdapters() async {
  // 1. InProcessZfaLink.
  final inProcess = InProcessZfaLink<int>(_decodeCounter);
  final inProcessReceived = <int>[];
  final inProcessSub = inProcess.patches.listen(
    (patch) => inProcessReceived.add((patch as ExampleCounterPatch).value),
  );
  await inProcess.send(const ExampleCounterPatch(1));
  await inProcess.send(const ExampleCounterPatch(2));
  await inProcess.send(const ExampleCounterPatch(3));
  await _waitFor(() => inProcessReceived.length == 3, 'InProcessZfaLink FIFO');
  checkEquals(
    inProcessReceived.join(','),
    '1,2,3',
    'InProcessZfaLink FIFO delivery order',
  );
  await inProcessSub.cancel();
  await inProcess.close();
  await inProcess.close();
  await inProcess.send(const ExampleCounterPatch(99));

  // 2. IsolateZfaLinkAdapter.
  final hostInbox = ReceivePort();
  final workerPortCompleter = Completer<SendPort>();
  final isolateInbox = ReceivePort();
  final hostSub = hostInbox.listen((message) {
    if (message is SendPort && !workerPortCompleter.isCompleted) {
      workerPortCompleter.complete(message);
      return;
    }
    isolateInbox.sendPort.send(message);
  });
  final isolate = await Isolate.spawn<SendPort>(
    _echoIsolate,
    hostInbox.sendPort,
  );
  final workerPort = await workerPortCompleter.future;
  final isolateLink = IsolateZfaLinkAdapter<int>(
    workerPort,
    isolateInbox,
    _decodeCounter,
  );
  final isolateReceived = <int>[];
  final isolateSub = isolateLink.patches.listen(
    (patch) => isolateReceived.add((patch as ExampleCounterPatch).value),
  );
  try {
    await isolateLink.send(const ExampleCounterPatch(10));
    await isolateLink.send(const ExampleCounterPatch(20));
    await isolateLink.send(const ExampleCounterPatch(30));
    await _waitFor(
      () => isolateReceived.length == 3,
      'IsolateZfaLinkAdapter FIFO',
    );
    checkEquals(
      isolateReceived.join(','),
      '10,20,30',
      'IsolateZfaLinkAdapter FIFO delivery order',
    );
  } finally {
    await isolateSub.cancel();
    await isolateLink.close();
    await isolateLink.close();
    await isolateLink.send(const ExampleCounterPatch(99));
    workerPort.send('stop');
    await hostSub.cancel();
    hostInbox.close();
    isolateInbox.close();
    isolate.kill(priority: Isolate.immediate);
  }

  // 3. SocketZfaLinkAdapter on loopback 127.0.0.1:0.
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final serverLinkCompleter = Completer<SocketZfaLinkAdapter<int>>();
  final serverSub = server.listen((accepted) {
    serverLinkCompleter.complete(
      SocketZfaLinkAdapter<int>(accepted, _decodeCounter),
    );
  });
  final clientSocket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    server.port,
  );
  final clientLink = SocketZfaLinkAdapter<int>(clientSocket, _decodeCounter);
  final serverLink = await serverLinkCompleter.future;
  final socketReceived = <int>[];
  final socketSub = serverLink.patches.listen(
    (patch) => socketReceived.add((patch as ExampleCounterPatch).value),
  );
  try {
    await clientLink.send(const ExampleCounterPatch(100));
    await clientLink.send(const ExampleCounterPatch(200));
    await clientLink.send(const ExampleCounterPatch(300));
    await _waitFor(
      () => socketReceived.length == 3,
      'SocketZfaLinkAdapter FIFO',
    );
    checkEquals(
      socketReceived.join(','),
      '100,200,300',
      'SocketZfaLinkAdapter FIFO delivery order',
    );
  } finally {
    await socketSub.cancel();
    await clientLink.close();
    await clientLink.close();
    await clientSocket.close();
    await serverLink.close();
    await serverLink.close();
    await serverSub.cancel();
    await server.close();
  }
  await clientLink.send(const ExampleCounterPatch(999));
}
