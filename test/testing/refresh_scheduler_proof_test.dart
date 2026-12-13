// Proofs for the refresh-scheduler seams the emitted facade exposes: the
// virtual-clock refresh harness (`RefreshCycleProof`) and the kernel guards a
// refresh loop is choreographed on (`ZfaReactionBus` retryKey/maxDepth,
// `ZfaTaskRetryPolicy` backoff). The full scheduler composition is generated
// by `zuraffa_codegen`; this suite pins the half the Layer 3 facade owns.

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';
import 'package:zuraffa_core/runtime.dart';

void main() {
  test('the refresh harness ticks cadence under the virtual clock', () async {
    final clock = ZfaVirtualClock(0);
    final proof = RefreshCycleProof(
      clock: clock,
      interval: const Duration(hours: 1),
    );
    const sellers = <String>['seller-a', 'seller-b', 'seller-c'];
    final intents = <String>[];

    await proof.run(3, (clock) async {
      for (final seller in sellers) {
        intents.add('$seller@${clock.nowMillis}');
      }
    });

    // One cadence tick per hour of simulated time, never the wall clock.
    expect(
      proof.firedAtMillis.map(
        (millis) => millis - clock.epoch.millisecondsSinceEpoch,
      ),
      <int>[3600000, 7200000, 10800000],
    );
    proof.expectFired(3);
    // The instant observed INSIDE the callback is the tick's instant, not the
    // previous one: three sellers fan out per hour, at hours 1, 2 and 3.
    final epoch = clock.epoch.millisecondsSinceEpoch;
    const hour = Duration.millisecondsPerHour;
    expect(intents, <String>[
      for (final tick in <int>[1, 2, 3])
        for (final seller in sellers) '$seller@${epoch + tick * hour}',
    ]);
    expect(clock.elapsed, const Duration(hours: 3));
  });

  test('a retry-keyed refresh reaction recurses to maxDepth, then halts with '
      'the typed cycleDepth failure', () async {
    final bus = ZfaReactionBus(maxCascadeDepth: 8);
    var attempt = 0;
    bus.onSuccess<String, int>(
      // The next refresh intent is value-equal to the one just consumed: a
      // plain request, which the bus would otherwise halt as a cycle.
      (run, out) => run,
      reactionId: 'ScheduleNextRefresh',
      maxDepth: 3,
      retryKey: (run, out) => out,
    );

    final result = await bus.run(
      'refresh',
      ZfaContext.root(),
      handler: (intent, context) async =>
          Result<Object?, AppFailure>.ok(++attempt),
    );

    // A guard halt is reported as the run's own typed failure, not as an Err:
    // the bus completes with the hops it fired beside the policy failure.
    final failure = result.fold((run) => run.failure, (failure) => failure);
    expect(failure, isNotNull);
    expect(failure!.code, 'reaction.cycleDepth');
    expect(failure.message, contains('ScheduleNextRefresh'));
    expect(failure.message, contains('maxDepth 3'));
    // The handler's first run is never refused: initial dispatch + 3 hops.
    expect(attempt, 4);
  });

  test('without a retryKey the same value-equal reaction halts as a cycle '
      'on its second firing', () async {
    final bus = ZfaReactionBus(maxCascadeDepth: 8);
    var attempt = 0;
    bus.onSuccess<String, int>(
      (run, out) => run,
      reactionId: 'ScheduleNextRefresh',
    );

    final result = await bus.run(
      'refresh',
      ZfaContext.root(),
      handler: (intent, context) async =>
          Result<Object?, AppFailure>.ok(++attempt),
    );

    final failure = result.fold((run) => run.failure, (failure) => failure);
    expect(failure, isNotNull);
    expect(failure!.code, 'reaction.cycle');
    expect(failure.message, contains('ScheduleNextRefresh'));
    expect(attempt, 2);
  });

  test('the durable retry policy answers the backoff instant, and the virtual '
      'clock reaches it exactly', () {
    final policy = ZfaTaskRetryPolicy.linear(
      maxAttempts: 3,
      retryBackoff: Duration(seconds: 1),
      maxRetryDelay: Duration(milliseconds: 2500),
    );
    final clock = ZfaVirtualClock(0);

    // Linear backoff, capped: 1s, 2s, then the 2.5s ceiling.
    expect(
      policy.delayFor(attempt: 1, taskId: 'seller-a'),
      const Duration(seconds: 1),
    );
    expect(
      policy.delayFor(attempt: 2, taskId: 'seller-a'),
      const Duration(seconds: 2),
    );
    expect(
      policy.delayFor(attempt: 3, taskId: 'seller-a'),
      const Duration(milliseconds: 2500),
    );

    final retryAt = clock.now.add(
      policy.delayFor(attempt: 2, taskId: 'seller-a'),
    );
    clock.advance(const Duration(milliseconds: 1999));
    expect(
      clock.now.isBefore(retryAt),
      isTrue,
      reason: 'not due before the instant',
    );
    clock.advance(const Duration(milliseconds: 1));
    expect(clock.now, retryAt);
  });
}
