// 1:1 with `lib/src/link/isolate_zfa_link.dart` (ZFA-005, issue #2329).

import 'dart:async';
import 'dart:isolate';

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';
// The kernel ships its own `IsolateZfaLink` plumbing class; these tests are
// about the emitted Layer 3 adapter of the same name, so the kernel's is
// hidden rather than shadowed.
import 'package:zuraffa_core/zuraffa_core.dart' hide IsolateZfaLink;

import 'link_transport_support.dart';

/// The peer isolate: it announces its own inbox on [ports]`[0]`, then mirrors
/// every frame it receives back on [ports]`[1]` — the far side of the link.
void _mirror(List<SendPort> ports) {
  final handshake = ports[0];
  final reply = ports[1];
  final inbox = ReceivePort();
  handshake.send(inbox.sendPort);
  inbox.listen(reply.send);
}

void main() {
  group('IsolateZfaLink', () {
    late ReceivePort incoming;
    late Isolate worker;
    late SendPort outgoing;

    setUp(() async {
      incoming = ReceivePort();
      final handshake = ReceivePort();
      worker = await Isolate.spawn(_mirror, <SendPort>[
        handshake.sendPort,
        incoming.sendPort,
      ]);
      outgoing = await handshake.first as SendPort;
      handshake.close();
    });

    tearDown(() {
      worker.kill(priority: Isolate.immediate);
      incoming.close();
    });

    test(
      'carries a patch to another isolate and back on its patches stream',
      () async {
        final link = IsolateZfaLink<int>(outgoing, incoming, decodeCounter);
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
        final link = IsolateZfaLink<int>(outgoing, incoming, decodeCounter);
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

    test('rejects a send on a cancelled context before the frame reaches the '
        'peer isolate', () async {
      final cancellation = CancellationToken()..cancel('link cancelled');
      final link = IsolateZfaLink<int>(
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
      await waitFor(() => received.isNotEmpty, attempts: 5);
      expect(received, isEmpty);

      await link.close();
      await subscription.cancel();
    });

    test('rejects a send once the deadline budget has elapsed', () async {
      final link = IsolateZfaLink<int>(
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
      await waitFor(() => received.isNotEmpty, attempts: 5);
      expect(received, isEmpty);

      await link.close();
      await subscription.cancel();
    });

    test('forwards the backpressure policy across the isolate boundary: a '
        'paused consumer keeps only the newest patch (dropOldest)', () async {
      final link = IsolateZfaLink<int>(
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
      await waitFor(() => received.isEmpty);
      await link.send(CounterPatch(3));
      await drainEventQueue();
      // Let every mirrored frame land in the policy's buffer while paused.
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
        final link = IsolateZfaLink<int>(outgoing, incoming, decodeCounter);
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
