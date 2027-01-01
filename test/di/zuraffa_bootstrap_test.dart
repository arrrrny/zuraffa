import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import 'support/bootstrap_probes.dart';

/// A module whose start/stop outcome is scripted and recorded in a shared log.
final class _LogModule extends ZfaModule {
  _LogModule(this.id, this._log, {this.startFailure});

  @override
  final String id;

  final List<String> _log;
  final AppFailure? startFailure;
  int starts = 0;
  int stops = 0;

  @override
  Future<Result<void, AppFailure>> start(ZfaContext context) async {
    starts++;
    _log.add('start:$id');
    final failure = startFailure;
    if (failure != null) {
      return Err<void, AppFailure>(failure);
    }
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<void> stop() async {
    stops++;
    _log.add('stop:$id');
  }
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zuraffa-bootstrap-test-');
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  File walFile() => File('${dir.path}/zuraffa_durable.jsonl');

  Future<Result<ZuraffaBootstrap, AppFailure>> boot({
    List<ZfaModule> modules = const [],
    List<ZfaStoreAdapter> storeAdapters = const [],
    ZfaStore? store,
  }) {
    return ZuraffaBootstrap.run(
      descriptors: const [ProbeDescriptor()],
      modules: modules,
      persistence: FileWalPersistenceDescriptor(directoryPath: dir.path),
      storeAdapters: storeAdapters,
      store: store,
    );
  }

  group('bootstrap registration and double-init', () {
    test('bootstrap registers required services once and is idempotent or '
        'rejects double-init per contract', () async {
      final callerStore = ZfaStore(registry: ZfaTypeRegistry());
      addTearDown(callerStore.dispose);
      final adapter = ProbeHydrationAdapter([ProbeEntity(), ProbeEntity()]);

      final first = await boot(store: callerStore, storeAdapters: [adapter]);
      expect(first.isOk, isTrue, reason: first.errorOrNull?.message);
      final bootstrap = first.valueOrNull!;
      addTearDown(bootstrap.dispose);

      // One store, not a duplicate: the container holds the caller's store by
      // identity and the hydrated adapter is registered once, by identity.
      expect(identical(bootstrap.container.store, callerStore), isTrue);
      expect(bootstrap.container.requireStore(), same(callerStore));
      expect(
        bootstrap.container.storeAdapter(const ProbeDescriptor()),
        same(adapter),
      );
      expect(bootstrap.startupReport.hydratedEntities, 2);
      expect(bootstrap.startupReport.recoveredTasks, 0);

      // Double-init on the same single-owner storage while the first owner is
      // alive is rejected with a typed failure, not a silent second owner.
      final second = await boot();
      expect(second.isErr, isTrue);
      expect(second.errorOrNull!.code, 'storage.lock_held');
      expect(second.valueOrNull, isNull);

      // Once the first owner releases the lock, a fresh init succeeds: the
      // lifecycle is idempotent across restarts, not permanently locked.
      await bootstrap.dispose();
      final third = await boot();
      expect(third.isOk, isTrue, reason: third.errorOrNull?.message);
      addTearDown(third.valueOrNull!.dispose);
      expect(third.valueOrNull!.startupReport.hydratedEntities, 0);
    });
  });

  group('startup rollback over started resources', () {
    test('failed initializer rolls back already-started resources in reverse '
        'order', () async {
      final log = <String>[];
      final first = _LogModule('first', log);
      final failing = _LogModule(
        'failing',
        log,
        startFailure: AppFailure.policyDenied(
          message: 'module refused to start',
          code: 'probe.module_refused',
        ),
      );
      final unreached = _LogModule('unreached', log);
      final adapterA = ProbeHydrationAdapter(
        const [],
        log: log,
        name: 'adapterA',
      );
      final adapterB = ProbeHydrationAdapter(
        const [],
        log: log,
        name: 'adapterB',
      );

      final result = await boot(
        modules: [first, failing, unreached],
        storeAdapters: [adapterA, adapterB],
      );

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'probe.module_refused');

      // Started modules stop in reverse start order, hydrated adapters are
      // disposed in reverse registration order, and the never-started module
      // is untouched.
      expect(log, [
        'start:first',
        'start:failing',
        'stop:failing',
        'stop:first',
        'dispose:adapterB',
        'dispose:adapterA',
      ]);
      expect(first.stops, 1);
      expect(failing.stops, 1, reason: 'a failed module may hold resources');
      expect(unreached.starts, 0);
      expect(unreached.stops, 0);
      expect(adapterA.disposes, 1);
      expect(adapterB.disposes, 1);

      // The single-owner storage lock was released by the rollback: the same
      // WAL file reopens, which only succeeds once the handle was closed.
      final reopened = await JsonlDurableStorage.open(walFile());
      await reopened.close();
    });
  });
}
