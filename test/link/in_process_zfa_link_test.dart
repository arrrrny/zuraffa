// 1:1 with `lib/src/link/in_process_zfa_link.dart` (ZFA-005, issue #2329).

import 'dart:async';

import 'package:test/test.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import 'link_transport_support.dart';

void main() {
  group('InProcessZfaLink', () {
    test('loops a sent patch back on its own patches stream, with no context '
        'given', () async {
      final link = InProcessZfaLink<int>(decodeCounter);
      final received = <ZorphyPatch<int>>[];
      final subscription = link.patches.listen((patch) => received.add(patch));

      await link.send(CounterPatch(7));
      await waitFor(() => received.isNotEmpty);

      expect(valuesOf(received), <int>[7]);

      await link.close();
      await subscription.cancel();
    });

    test('delivers several sends in send order', () async {
      final link = InProcessZfaLink<int>(decodeCounter);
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
      'rejects a send on a cancelled context before the frame is written',
      () async {
        final cancellation = CancellationToken()..cancel('link cancelled');
        final link = InProcessZfaLink<int>(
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
        // The checkpoint runs before the delegate writes, so nothing looped back.
        await waitFor(() => received.isNotEmpty, attempts: 5);
        expect(received, isEmpty);

        await link.close();
        await subscription.cancel();
      },
    );

    test('rejects a send once the deadline budget has elapsed', () async {
      final link = InProcessZfaLink<int>(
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

    test('forwards the backpressure policy: a paused consumer keeps only the '
        'newest patch (dropOldest)', () async {
      final link = InProcessZfaLink<int>(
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

      subscription.resume();
      await waitFor(() => received.isNotEmpty);
      expect(valuesOf(received), <int>[3]);

      await link.close();
      await subscription.cancel();
    });

    test(
      'close completes the patches stream and makes a later send a no-op',
      () async {
        final link = InProcessZfaLink<int>(decodeCounter);
        final received = <ZorphyPatch<int>>[];
        final done = Completer<void>();
        final subscription = link.patches.listen(
          (patch) => received.add(patch),
          onDone: done.complete,
        );

        await link.send(CounterPatch(1));
        await link.close();
        await done.future;

        await link.send(CounterPatch(2));
        await waitFor(() => received.length > 1, attempts: 5);

        expect(valuesOf(received), <int>[1]);
        await subscription.cancel();
      },
    );
  });
}
