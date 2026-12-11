// Shared fixtures for the `lib/src/link/` transport tests.
//
// A link carries PATCHES, never entities, so a transport test needs only the
// wire round-trip: a hand-rolled [ZorphyPatch] stands in for a generated
// `<Entity>Patch`, and a plain injective `toWire`/decoder pair stands in for
// `<Entity>Patch.fromWire`. Nothing here touches the emitted facade.

import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';

/// A minimal typed patch over [int] — the payload every transport test sends.
final class CounterPatch implements ZorphyPatch<int> {
  CounterPatch(this.value);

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
  ZorphyPatch<int> invert(int before) => CounterPatch(before);

  @override
  Map<String, Object?> toWire() => <String, Object?>{'value': value};

  @override
  Set<String> get changedPaths => <String>{'/value'};
}

/// The wire decoder a transport is built with: the seam a generated
/// `<Entity>Patch.fromWire` supplies in a real consumer.
CounterPatch decodeCounter(Map<String, Object?> wire) =>
    CounterPatch(wire['value']! as int);

/// The [CounterPatch.value]s delivered so far, in arrival order.
List<int> valuesOf(Iterable<ZorphyPatch<int>> patches) =>
    patches.map((patch) => (patch as CounterPatch).value).toList();

/// Lets every pending microtask and timer-zero event run.
///
/// A backpressure policy reacts to a pause through the stream controller's own
/// callbacks, so a test must let those land before it can assert the policy is
/// in force — never a fixed sleep.
Future<void> drainEventQueue([int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Polls [condition] until it holds, or fails after [attempts] rounds.
///
/// Transports are event-driven: an isolate or socket frame arrives on its own
/// schedule, so a test waits for the observable effect instead of racing it.
/// A timeout throws rather than returning silently, so the failure names the
/// condition that never held instead of surfacing as a later `expect`
/// mismatch that points at the assertion rather than the transport.
Future<void> waitFor(bool Function() condition, {int attempts = 200}) async {
  for (var i = 0; i < attempts; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw TimeoutException('condition not met after ${attempts * 10} ms');
}

/// Gives a negative-path assertion a bounded window to be proven wrong.
///
/// There is no positive event to await when asserting that a frame is NOT
/// delivered (a rejected send, a send after close): wait [window] so a leak
/// has every chance to arrive, then let the caller assert absence.
Future<void> settleFor([Duration window = const Duration(milliseconds: 100)]) =>
    Future<void>.delayed(window);
