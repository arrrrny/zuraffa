// 1:1 with `lib/src/link/socket_zfa_link.dart` (ZFA-005, issue #2329).

import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';
// The kernel ships its own `SocketZfaLink` plumbing class; these tests are
// about the emitted Layer 3 adapter of the same name, so the kernel's is
// hidden rather than shadowed.
import 'package:zuraffa_core/zuraffa_core.dart' hide SocketZfaLink;

import 'link_transport_support.dart';

void main() {
  group('SocketZfaLink', () {
    late ServerSocket server;
    late Completer<void> thirdEcho;
    final peers = <Socket>[];
    var echoedFrames = 0;

    setUp(() async {
      peers.clear();
      echoedFrames = 0;
      thirdEcho = Completer<void>();
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      // The peer process end of the link: echo every received byte back, so the
      // newline-delimited JSON frames the link writes come home to decode. Each
      // echoed frame is counted and flushed, and the third one completes
      // [thirdEcho] so a test can await the echo instead of racing a sleep.
      server.listen((Socket peer) async {
        peers.add(peer);
        // Consume the peer's frames SEQUENTIALLY: `listen` never awaits an
        // async callback, so a chunk arriving while an echo `flush()` is
        // pending would `add` to a bound `IOSink` and throw `StateError`.
        // `await for` pauses the subscription until each echo is written and
        // flushed, then processes the next chunk.
        try {
          await for (final chunk in peer) {
            peer.add(chunk);
            echoedFrames += chunk.where((byte) => byte == 0x0A).length;
            await peer.flush();
            if (echoedFrames >= 3 && !thirdEcho.isCompleted) {
              thirdEcho.complete();
            }
          }
        } on Object {
          // The peer is destroyed in tearDown; a pending echo on a closed
          // socket is the end of the test, not a failure.
        }
      });
    });

    tearDown(() async {
      for (final peer in peers) {
        peer.destroy();
      }
      await server.close();
    });

    Future<SocketZfaLink<int>> connect() async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      return SocketZfaLink<int>(socket, decodeCounter);
    }

    test(
      'carries a patch across a socket and back on its patches stream',
      () async {
        final link = await connect();
        final received = <ZorphyPatch<int>>[];
        final subscription = link.patches.listen(
          (patch) => received.add(patch),
        );

        await link.send(CounterPatch(9));
        await waitFor(() => received.isNotEmpty);

        expect(valuesOf(received), <int>[9]);

        await link.close();
        await subscription.cancel();
      },
    );

    test('delivers several sends in send order across the socket', () async {
      final link = await connect();
      final received = <ZorphyPatch<int>>[];
      final subscription = link.patches.listen((patch) => received.add(patch));

      await link.send(CounterPatch(1));
      await link.send(CounterPatch(2));
      await link.send(CounterPatch(3));
      await waitFor(() => received.length == 3);

      expect(valuesOf(received), <int>[1, 2, 3]);

      await link.close();
      await subscription.cancel();
    });

    test(
      'rejects a send on a cancelled context before the frame hits the wire',
      () async {
        final cancellation = CancellationToken()..cancel('link cancelled');
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          server.port,
        );
        final link = SocketZfaLink<int>(
          socket,
          decodeCounter,
          context: ZfaContext.root(cancellation: cancellation),
        );
        final received = <ZorphyPatch<int>>[];
        final subscription = link.patches.listen(
          (patch) => received.add(patch),
        );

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
      },
    );

    test('rejects a send once the deadline budget has elapsed', () async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final link = SocketZfaLink<int>(
        socket,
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

    test('forwards the backpressure policy across the socket: a paused '
        'consumer keeps only the newest patch (dropOldest)', () async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final link = SocketZfaLink<int>(
        socket,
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
      // The echo peer signals the third frame written back and flushed; one
      // more event-queue drain lets the client read it into the paused policy
      // buffer, so the buffer holds the newest patch (3) before resume.
      await thirdEcho.future.timeout(const Duration(seconds: 10));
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
        final link = await connect();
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
