// 1:1 with `lib/src/link/isolate_zfa_link.dart` (ZFA-005, issue #2329).

import 'dart:async';
import 'dart:isolate';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import 'link_transport_support.dart';

/// The peer isolate: it announces its own inbox on `ports[0]`, mirrors every
/// frame it receives back on `ports[1]`, then acks it on `ports[2]` — the ack is
/// sent after the frame, so a test can await delivery instead of sleeping.
void _mirror(List<SendPort> ports) {
  final handshake = ports[0];
  final reply = ports[1];
  final acknowledgement = ports[2];
  final inbox = ReceivePort();
  handshake.send(inbox.sendPort);
  inbox.listen((frame) {
    reply.send(frame);
    acknowledgement.send(frame);
  });
}

void main() {
  group('IsolateZfaLink', () {
    late ReceivePort incoming;
    late ReceivePort acknowledgements;
    late ReceivePort errors;
    Isolate? worker;
    late SendPort outgoing;
    var acknowledged = 0;

    setUp(() async {
      incoming = ReceivePort();
      acknowledged = 0;
      acknowledgements = ReceivePort()..listen((_) => acknowledged++);
      errors = ReceivePort();
      final handshake = ReceivePort();
      worker = await Isolate.spawn(
        _mirror,
        <SendPort>[
          handshake.sendPort,
          incoming.sendPort,
          acknowledgements.sendPort,
        ],
        // Without an error channel a throwing mirror is dropped on the peer's
        // unhandled-error handler and the handshake below waits out the 30 s
        // test timeout; with it the first error fails the test by name.
        onError: errors.sendPort,
        errorsAreFatal: true,
      );
      outgoing = await Future.any<SendPort>(<Future<SendPort>>[
        handshake.first.then((port) => port as SendPort),
        errors.first.then<SendPort>(
          (error) => throw StateError('peer isolate failed: $error'),
        ),
      ]).timeout(const Duration(seconds: 10));
      handshake.close();
    });

    tearDown(() {
      // `worker` is nullable and the ports are opened before the spawn: a
      // setUp that throws mid-spawn must surface its own error, not a
      // LateInitializationError from this teardown.
      worker?.kill(priority: Isolate.immediate);
      incoming.close();
      acknowledgements.close();
      errors.close();
    });

    test(
      'carries a patch to another isolate and back on its patches stream',
      () async {
        final link = IsolateZfaLinkAdapter<int>(
          outgoing,
          incoming,
          decodeCounter,
        );
        final received = <ZorphyPatch<int>>[];
        final subscription = link.patches.listen(
          (patch) => received.add(patch),
        );

        await link.send(CounterPatch(4));
        await waitFor(() => received.isNotEmpty);

        expect(valuesOf(received), <int>[4]);

        await link.close();
        await subscription.cancel();
      },
    );

    test(
      'delivers several sends in send order across the isolate boundary',
      () async {
        final link = IsolateZfaLinkAdapter<int>(
          outgoing,
          incoming,
          decodeCounter,
        );
        final received = <ZorphyPatch<int>>[];
        final subscription = link.patches.listen(
          (patch) => received.add(patch),
        );

        await link.send(CounterPatch(1));
        await link.send(CounterPatch(2));
        await link.send(CounterPatch(3));
        await waitFor(() => received.length == 3);

        expect(valuesOf(received), <int>[1, 2, 3]);

        await link.close();
        await subscription.cancel();
      },
    );

    test('stops delivering patches once the context is cancelled', () async {
      final cancellation = CancellationToken();
      final link = IsolateZfaLinkAdapter<int>(
        outgoing,
        incoming,
        decodeCounter,
        context: ZfaContext.root(cancellation: cancellation),
      );
      final received = <ZorphyPatch<int>>[];
      final done = Completer<void>();
      final subscription = link.patches.listen(
        (patch) => received.add(patch),
        onDone: done.complete,
      );

      await link.send(CounterPatch(1));
      await waitFor(() => received.isNotEmpty);

      cancellation.cancel('link cancelled');
      await done.future.timeout(const Duration(seconds: 5));

      // A frame still reaches the delegate's inbox, but the cancelled adapter
      // no longer forwards it.
      outgoing.send(<String, Object?>{'value': 9});
      await settleFor();
      expect(valuesOf(received), <int>[1]);

      await link.close();
      await subscription.cancel();
    });

    test(
      'patches on an already-cancelled context delivers nothing and ends',
      () async {
        final cancellation = CancellationToken()..cancel('link cancelled');
        final link = IsolateZfaLinkAdapter<int>(
          outgoing,
          incoming,
          decodeCounter,
          context: ZfaContext.root(cancellation: cancellation),
        );

        await expectLater(link.patches, emitsDone);

        await link.close();
      },
    );

    test('rejects a send on a cancelled context before the frame reaches the '
        'peer isolate', () async {
      final cancellation = CancellationToken()..cancel('link cancelled');
      final link = IsolateZfaLinkAdapter<int>(
        outgoing,
        incoming,
        decodeCounter,
        context: ZfaContext.root(cancellation: cancellation),
      );
      final received = <ZorphyPatch<int>>[];
      final subscription = link.patches.listen((patch) => received.add(patch));

      await expectLater(
        link.send(CounterPatch(1)),
        throwsA(
          isA<ZfaContextAbortedException>().having(
            (abort) => abort.failure.message,
            'failure message',
            'link cancelled',
          ),
        ),
      );
      await settleFor();
      expect(received, isEmpty);

      await link.close();
      await subscription.cancel();
    });

    test('rejects a send once the deadline budget has elapsed', () async {
      final link = IsolateZfaLinkAdapter<int>(
        outgoing,
        incoming,
        decodeCounter,
        context: ZfaContext.root(
          deadline: DateTime.now().subtract(const Duration(seconds: 1)),
        ),
      );
      final received = <ZorphyPatch<int>>[];
      final subscription = link.patches.listen((patch) => received.add(patch));

      await expectLater(
        link.send(CounterPatch(1)),
        throwsA(
          isA<ZfaContextAbortedException>().having(
            (abort) => abort.failure.message,
            'failure message',
            'Deadline exceeded',
          ),
        ),
      );
      await settleFor();
      expect(received, isEmpty);

      await link.close();
      await subscription.cancel();
    });

    test('forwards the backpressure policy across the isolate boundary: a '
        'paused consumer keeps only the newest patch (dropOldest)', () async {
      final link = IsolateZfaLinkAdapter<int>(
        outgoing,
        incoming,
        decodeCounter,
        backpressure: StreamBackpressurePolicy.dropOldest(capacity: 1),
      );
      final received = <ZorphyPatch<int>>[];
      final subscription = link.patches.listen((patch) => received.add(patch));
      subscription.pause();
      await drainEventQueue();

      await link.send(CounterPatch(1));
      await link.send(CounterPatch(2));
      await link.send(CounterPatch(3));
      // The mirror acks each frame after mirroring it, and port messages keep
      // their send order, so once frame 3 is acked the link has already fed it
      // to the paused policy buffer: the buffer holds the newest patch (3).
      await waitFor(() => acknowledged == 3);
      await drainEventQueue();

      subscription.resume();
      await waitFor(() => received.isNotEmpty);
      expect(valuesOf(received), <int>[3]);

      await link.close();
      await subscription.cancel();
    });

    test(
      'close completes the patches stream and makes a later send a no-op',
      () async {
        final link = IsolateZfaLinkAdapter<int>(
          outgoing,
          incoming,
          decodeCounter,
        );
        final received = <ZorphyPatch<int>>[];
        final done = Completer<void>();
        final subscription = link.patches.listen(
          (patch) => received.add(patch),
          onDone: done.complete,
        );

        await link.send(CounterPatch(1));
        await waitFor(() => received.isNotEmpty);
        await link.close();
        await done.future;

        await link.send(CounterPatch(2));
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(valuesOf(received), <int>[1]);
        await subscription.cancel();
      },
    );
  });
}
