import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';
import 'package:zuraffa_core/runtime.dart';

/// Measured state of the five #2408 acceptance criteria on the current tree.

final class _ProbeEntity implements ZorphyEntityBase<Object> {}

final class _ProbeDescriptor implements ZorphyEntityDescriptor<_ProbeEntity> {
  const _ProbeDescriptor();

  @override
  String get typeName => 'Probe';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An adapter bound to ONE store: the store a caller's data was hydrated into.
final class _StoreBoundAdapter implements ZfaStoreAdapter<_ProbeEntity> {
  _StoreBoundAdapter(this.store);

  final ZfaStore store;

  @override
  ZorphyEntityDescriptor<_ProbeEntity> get descriptor =>
      const _ProbeDescriptor();

  @override
  Future<Result<List<_ProbeEntity>, AppFailure>> load() async =>
      Result<List<_ProbeEntity>, AppFailure>.ok(const <_ProbeEntity>[]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('repro-2408-');
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  Future<Result<ZuraffaBootstrap, AppFailure>> boot({
    List<ZfaStoreAdapter> storeAdapters = const <ZfaStoreAdapter>[],
    ZfaContext Function()? context,
  }) {
    return ZuraffaBootstrap.run(
      descriptors: const [],
      persistence: FileWalPersistenceDescriptor(directoryPath: dir.path),
      storeAdapters: storeAdapters,
      context: context,
    );
  }

  test(
    '1. run returns a container whose store is the store the adapters were '
    'hydrated into',
    () async {
      final store = ZfaStore(registry: ZfaTypeRegistry());
      final result = await boot(storeAdapters: [_StoreBoundAdapter(store)]);

      expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
      final bootstrap = result.valueOrNull!;
      addTearDown(bootstrap.dispose);

      expect(
        identical(bootstrap.container.store, store),
        isTrue,
        reason:
            'ZfaContainer holds a second ZfaStore, disjoint from the store '
            'the hydrated adapter reads and writes through',
      );
    },
  );

  test('2. the lease owner is <host>-<pid>-<bootId>', () async {
    final result = await boot();

    expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
    final bootstrap = result.valueOrNull!;
    addTearDown(bootstrap.dispose);

    expect(
      bootstrap.taskRunner.ownerId,
      matches(RegExp(r'^.+-' + '$pid' + r'-.+$')),
      reason: 'owner must carry the host, the pid and a boot id',
    );
  });

  test('3. recovery runs under ZfaVirtualClock with no real timer', () async {
    final clock = ZfaVirtualClock(2408);
    final result = await boot(context: () => ZfaContext.root(clock: clock));

    expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
    final bootstrap = result.valueOrNull!;
    addTearDown(bootstrap.dispose);

    final source = File('lib/src/di/zuraffa_bootstrap.dart').readAsStringSync();
    expect(source, contains('effectiveContext.clock.now'));
    expect(source, isNot(contains('Stopwatch()')));
    expect(source, isNot(contains('Timer(')));
  });

  test('4. the task registry is populated from the manifest, and a missing '
      'task is an error', () {
    expect(
      ZuraffaBootstrap.expectedDurableTaskNames,
      isNotEmpty,
      reason: 'the emitted registry is a hardcoded []',
    );
    expect(
      () => ZuraffaBootstrap.verifyTaskRegistryCompleteness(<String>{}),
      throwsA(isA<AppFailure>()),
      reason: 'an empty registration set is never reported incomplete',
    );
  });
}
