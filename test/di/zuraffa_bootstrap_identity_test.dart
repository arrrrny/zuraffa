import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart' show ZfaTypeRegistry;
import 'package:zuraffa_core/runtime.dart' show ZfaContext, ZfaVirtualClock;

/// A marker-only entity, enough to parameterize [ZfaStoreAdapter].
final class _ProbeEntity implements ZorphyEntityBase<Object> {}

/// The descriptor stub the container keys a registered adapter by: it reads
/// only `typeName`, and the probe entity carries no schema of its own.
final class _ProbeDescriptor implements ZorphyEntityDescriptor<_ProbeEntity> {
  const _ProbeDescriptor();

  @override
  String get typeName => 'Probe';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A store adapter that answers a fixed batch, and optionally charges its
/// hydration to a virtual clock instead of waiting the same time for real.
///
/// Only [load] is exercised by the bootstrap's hydration loop; every other
/// member of [ZfaStoreAdapter] is forwarded to [noSuchMethod].
final class _HydrationAdapter implements ZfaStoreAdapter<_ProbeEntity> {
  _HydrationAdapter(this._entities, {this.clock});

  final List<_ProbeEntity> _entities;
  final ZfaVirtualClock? clock;
  int loads = 0;

  @override
  ZorphyEntityDescriptor<_ProbeEntity> get descriptor =>
      const _ProbeDescriptor();

  @override
  Future<Result<List<_ProbeEntity>, AppFailure>> load() async {
    loads++;
    clock?.advance(const Duration(seconds: 5));
    return Result<List<_ProbeEntity>, AppFailure>.ok(_entities);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
      descriptors: const [_ProbeDescriptor()],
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
      final adapter = _HydrationAdapter([_ProbeEntity(), _ProbeEntity()]);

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
        bootstrap.container.storeAdapter(const _ProbeDescriptor()),
        same(adapter),
      );
    });

    test('the lease owner is <host>-<pid>-<bootId>, not a bare pid, and is '
        'stable across containers', () async {
      final first = (await boot()).valueOrNull!;
      final firstOwner = first.taskRunner.ownerId;
      expect(first.idempotencyStore.ownerId, firstOwner);
      await first.dispose();

      final second = (await boot()).valueOrNull!;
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
      final adapter = _HydrationAdapter([_ProbeEntity()], clock: clock);
      final wall = Stopwatch()..start();

      final result = await boot(
        storeAdapters: [adapter],
        context: () => ZfaContext.root(clock: clock),
      );
      wall.stop();

      expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
      final bootstrap = result.valueOrNull!;
      addTearDown(bootstrap.dispose);
      expect(
        bootstrap.startupReport.durationMillis,
        5000,
        reason: 'the report must read the virtual clock, not a Stopwatch',
      );
      expect(wall.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });
}
