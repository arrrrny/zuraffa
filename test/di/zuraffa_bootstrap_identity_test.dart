import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import 'support/bootstrap_probes.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zuraffa-bootstrap-identity-');
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  Future<Result<ZuraffaBootstrap, AppFailure>> boot({
    ZfaStore? store,
    List<ZfaStoreAdapter> storeAdapters = const [],
    ZfaContext Function()? context,
  }) {
    return ZuraffaBootstrap.run(
      descriptors: const [ProbeDescriptor()],
      persistence: FileWalPersistenceDescriptor(directoryPath: dir.path),
      store: store,
      storeAdapters: storeAdapters,
      context: context,
    );
  }

  group('one process identity and one store', () {
    test('the container holds the caller store, with the hydrated adapter '
        'registered on it', () async {
      final callerStore = ZfaStore(registry: ZfaTypeRegistry());
      addTearDown(callerStore.dispose);
      final adapter = ProbeHydrationAdapter([ProbeEntity(), ProbeEntity()]);

      final result = await boot(store: callerStore, storeAdapters: [adapter]);

      expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
      final bootstrap = result.valueOrNull!;
      addTearDown(bootstrap.dispose);
      expect(adapter.loads, 1);
      expect(bootstrap.startupReport.hydratedEntities, 2);
      expect(
        identical(bootstrap.container.store, callerStore),
        isTrue,
        reason: 'the container must not hold a second ZfaStore',
      );
      expect(
        identical(bootstrap.container.requireStore(), callerStore),
        isTrue,
      );
      expect(
        bootstrap.container.storeAdapter(const ProbeDescriptor()),
        same(adapter),
      );
    });

    test('the lease owner is <host>-<pid>-<bootId>, not a bare pid, and is '
        'stable across containers', () async {
      final firstResult = await boot();
      expect(
        firstResult.isOk,
        isTrue,
        reason: firstResult.errorOrNull?.message,
      );
      final first = firstResult.valueOrNull!;
      addTearDown(first.dispose);
      final firstOwner = first.taskRunner.ownerId;
      expect(first.idempotencyStore.ownerId, firstOwner);
      // Release the single-owner durable lock before the second bootstrap
      // opens the same file; the registered teardown is a no-op after this.
      await first.dispose();

      final secondResult = await boot();
      expect(
        secondResult.isOk,
        isTrue,
        reason: secondResult.errorOrNull?.message,
      );
      final second = secondResult.valueOrNull!;
      addTearDown(second.dispose);

      expect(
        firstOwner,
        ProcessIdempotencyOwnerProvider().ownerId,
        reason: 'the bootstrap must lease under the process owner provider',
      );
      expect(
        firstOwner,
        matches(RegExp('^${RegExp.escape(Platform.localHostname)}-$pid-.+\$')),
      );
      expect(firstOwner, isNot('$pid'));
      expect(second.taskRunner.ownerId, firstOwner);
    });

    test('recovery durations come from the supplied ZfaVirtualClock, with no '
        'wall-clock measurement', () async {
      final clock = ZfaVirtualClock(0);
      final adapter = ProbeHydrationAdapter([ProbeEntity()], clock: clock);

      final result = await boot(
        storeAdapters: [adapter],
        context: () => ZfaContext.root(clock: clock),
      );

      expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
      final bootstrap = result.valueOrNull!;
      addTearDown(bootstrap.dispose);
      expect(
        bootstrap.startupReport.durationMillis,
        5000,
        reason: 'the report must read the virtual clock, not a Stopwatch',
      );
    });
  });
}
