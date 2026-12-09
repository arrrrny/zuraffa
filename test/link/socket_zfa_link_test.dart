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
    final peers = <Socket>[];

    setUp(() async {
      peers.clear();
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      // The peer process end of the link: echo every received byte back, so the
      // newline-delimited JSON frames the link writes come home to decode.
      server.listen((Socket peer) {
        peers.add(peer);
        peer.listen(peer.add);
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
        await waitFor(() => received.isNotEmpty, attempts: 5);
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
      await waitFor(() => received.isNotEmpty, attempts: 5);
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
      // Let every echoed frame land in the policy's buffer while paused.
      await Future<void>.delayed(const Duration(milliseconds: 200));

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
