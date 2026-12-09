// Shared fixtures for the `lib/src/link/` transport tests.
//
// A link carries PATCHES, never entities, so a transport test needs only the
// wire round-trip: a hand-rolled [ZorphyPatch] stands in for a generated
// `<Entity>Patch`, and a plain injective `toWire`/decoder pair stands in for
// `<Entity>Patch.fromWire`. Nothing here touches the emitted facade.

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

/// Polls [condition] until it holds, or gives up after [attempts] rounds.
///
/// Transports are event-driven: an isolate or socket frame arrives on its own
/// schedule, so a test waits for the observable effect instead of racing it.
Future<void> waitFor(bool Function() condition, {int attempts = 200}) async {
  for (var i = 0; i < attempts && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
