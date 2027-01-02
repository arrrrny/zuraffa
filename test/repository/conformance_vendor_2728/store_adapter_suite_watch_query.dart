part of 'store_adapter_suite.dart';

/// Registers the store-adapter suite's WATCH-QUERY tests: the current window
/// on listen, coalescing while paused, debounce of a burst, dropping an
/// unchanged re-evaluation, completion after dispose, and idempotent dispose.
///
/// Registration only: the assertions live in the tests, so the same callbacks
/// serve any runner. Split from [runStoreAdapterConformanceSuite] so this
/// phase's mutant mass stays inside a mutation shard's ideal slice.
void _registerStoreAdapterWatchQueryTests<T extends ZorphyEntityBase<Object?>>({
  required ZfaConformanceHarness harness,
  required ZfaStoreAdapter<T> Function() createAdapter,
  required T Function(int seed) buildEntity,
}) {
  // watchQuery (#345): the reactive query stream must emit the current
  // window, coalesce while the consumer is paused (backpressure), fold a
  // burst under debounce, and stay silent when a mutation does not change the
  // window.
  harness.test(
    'watchQuery emits the window and coalesces while paused',
    () async {
      final adapter = _createAdapter(harness, createAdapter);
      await adapter.upsert(buildEntity(0));
      final events = <List<T>>[];
      final subscription = adapter
          .watchQuery(adapter.query())
          .listen(events.add);
      await Future<void>.delayed(Duration.zero);
      harness.expectEqual(
        events.length,
        1,
        reason: 'watchQuery must emit the current window on listen',
      );
      harness.expectEqual(
        events.single.length,
        1,
        reason: 'the initial window must hold the seeded entity',
      );

      subscription.pause();
      await adapter.upsert(buildEntity(1));
      await adapter.upsert(buildEntity(2));
      await Future<void>.delayed(Duration.zero);
      harness.expectEqual(
        events.length,
        1,
        reason: 'a paused subscription must buffer nothing',
      );

      subscription.resume();
      await Future<void>.delayed(Duration.zero);
      harness.expectEqual(
        events.length,
        2,
        reason: 'resume must flush exactly one pending re-evaluation',
      );
      harness.expectEqual(
        events.last.length,
        3,
        reason: 'the flushed window must hold every entity',
      );
      await subscription.cancel();
    },
  );

  harness.test('watchQuery debounces a burst into one emission', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final events = <List<T>>[];
    final subscription = adapter
        .watchQuery(adapter.query(), debounce: const Duration(milliseconds: 10))
        .listen(events.add);
    await Future<void>.delayed(Duration.zero);
    await adapter.upsert(buildEntity(0));
    await adapter.upsert(buildEntity(1));
    await adapter.upsert(buildEntity(2));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    harness.expectEqual(
      events.length,
      2,
      reason: 'a burst inside the debounce window must emit once',
    );
    harness.expectEqual(
      events.last.length,
      3,
      reason: 'the debounced emission must be the final window',
    );
    await subscription.cancel();
  });

  harness.test('watchQuery drops an unchanged re-evaluation', () async {
    final adapter = _createAdapter(harness, createAdapter);
    final entity = buildEntity(0);
    await adapter.upsert(entity);
    final events = <List<T>>[];
    final subscription = adapter.watchQuery(adapter.query()).listen(events.add);
    await Future<void>.delayed(Duration.zero);
    await adapter.upsert(entity);
    await Future<void>.delayed(Duration.zero);
    harness.expectEqual(
      events.length,
      1,
      reason: 'a mutation that leaves the window unchanged must not re-emit',
    );
    await subscription.cancel();
  });

  harness.test('watchQuery after dispose completes at once', () async {
    final adapter = _createAdapter(harness, createAdapter);
    await adapter.dispose();
    var done = false;
    final subscription = adapter
        .watchQuery(adapter.query())
        .listen((_) {}, onDone: () => done = true);
    await Future<void>.delayed(Duration.zero);
    harness.expectEqual(
      done,
      true,
      reason: 'a disposed adapter must complete a new watchQuery',
    );
    await subscription.cancel();
  });

  harness.test('dispose completes and is idempotent', () async {
    final adapter = _createAdapter(harness, createAdapter);
    await adapter.dispose();
    await adapter.dispose();
  });
}
