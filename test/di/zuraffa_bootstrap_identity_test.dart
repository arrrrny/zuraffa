import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa/zuraffa_testing.dart';
import 'package:zorphy_annotation/zorphy_annotation.dart'
    show ZorphyBoundedWireEncodable;

/// Whether the kernel boot id is readable: without it the bootstrap's
/// fallback owner suffix is recomputed per call while the owner provider
/// caches one, so owner-equality assertions only hold on procfs hosts.
final bool _hasProcBootId = File('/proc/sys/kernel/random/boot_id')
    .existsSync();

/// A marker-only entity, enough to parameterize [ZfaStoreAdapter].
///
/// `toWire` is not a member of the archetype base (it is deliberately
/// memberless so a part generated before it keeps compiling, zorphy #1041):
/// a part that carries a wire form declares `ZorphyBoundedWireEncodable`, and
/// so does this probe. It carries no field, so its wire form is an empty map.
final class _ProbeEntity
    implements ZorphyEntityBase<Object>, ZorphyBoundedWireEncodable {
  @override
  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) =>
      const <String, Object?>{};
}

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
      addTearDown(callerStore.dispose);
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

    test(
      'the lease owner is <host>-<pid>-<bootId>, not a bare pid, and is '
      'stable across containers',
      () async {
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
          matches(
            RegExp('^${RegExp.escape(Platform.localHostname)}-$pid-.+\$'),
          ),
        );
        expect(firstOwner, isNot('$pid'));
        expect(second.taskRunner.ownerId, firstOwner);
      },
      // Without procfs the bootstrap recomputes its fallback boot id per call
      // while the owner provider caches one, so the owner equality is only
      // meaningful where the kernel boot id is readable.
      skip: _hasProcBootId ? false : 'requires /proc/sys/kernel/random/boot_id',
    );

    test('recovery durations come from the supplied ZfaVirtualClock, with no '
        'wall-clock measurement', () async {
      final clock = ZfaVirtualClock(0);
      final adapter = _HydrationAdapter([_ProbeEntity()], clock: clock);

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
