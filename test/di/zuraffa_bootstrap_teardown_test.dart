import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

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

/// A store adapter that records its hydration and disposal into a shared log.
///
/// Only [load] and [dispose] are exercised by the bootstrap; every other
/// member of [ZfaStoreAdapter] is forwarded to [noSuchMethod].
final class _HydrationAdapter implements ZfaStoreAdapter<_ProbeEntity> {
  _HydrationAdapter(
    this._entities,
    this._log, {
    this.name = 'adapter',
    this.disposeError,
  });

  final List<_ProbeEntity> _entities;
  final List<String> _log;
  final String name;
  final Object? disposeError;
  int loads = 0;
  int disposes = 0;

  @override
  ZorphyEntityDescriptor<_ProbeEntity> get descriptor =>
      const _ProbeDescriptor();

  @override
  Future<Result<List<_ProbeEntity>, AppFailure>> load() async {
    loads++;
    return Result<List<_ProbeEntity>, AppFailure>.ok(_entities);
  }

  @override
  Future<void> dispose() async {
    disposes++;
    _log.add('dispose:$name');
    final error = disposeError;
    if (error != null) {
      throw error;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A module whose start/stop outcome is scripted and whose lifecycle is
/// recorded into a shared log.
final class _ProbeModule extends ZfaModule {
  _ProbeModule(
    this.id,
    this._log, {
    this.startFailure,
    this.startError,
    this.stopError,
  });

  @override
  final String id;

  final List<String> _log;
  final AppFailure? startFailure;
  final Object? startError;
  final Object? stopError;
  int starts = 0;
  int stops = 0;

  @override
  Future<Result<void, AppFailure>> start(ZfaContext context) async {
    starts++;
    _log.add('start:$id');
    final error = startError;
    if (error != null) {
      throw error;
    }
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
    final error = stopError;
    if (error != null) {
      throw error;
    }
  }
}

/// The STATIC type of [value], as a string.
///
/// `T` is inferred from the argument's declared type, so a member declared
/// `dynamic` reports `dynamic` even though its runtime value is something
/// else — the only way a test can observe a static type at runtime.
String _staticTypeOf<T>(T value) => T.toString();

void main() {
  late Directory dir;
  late List<String> log;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zuraffa-bootstrap-teardown-');
    log = <String>[];
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  File walFile() => File('${dir.path}/zuraffa_durable.jsonl');

  Future<Result<ZuraffaBootstrap, AppFailure>> boot({
    List<ZfaModule> modules = const [],
    List<ZfaStoreAdapter> storeAdapters = const [],
    ZfaSyncTransport<ZorphyEntityBase<Object?>, Object?>? sync,
  }) {
    return ZuraffaBootstrap.run(
      descriptors: const [_ProbeDescriptor()],
      modules: modules,
      persistence: FileWalPersistenceDescriptor(directoryPath: dir.path),
      storeAdapters: storeAdapters,
      sync: sync,
    );
  }

  group('startup rollback over started modules', () {
    test('a module whose start() returns Err is still stopped: stop() is '
        'idempotent and safe after a partial start', () async {
      // The failed module joins the teardown list BEFORE its start result is
      // checked on purpose (zuraffa_codegen#597, zuraffa_core#291): a module
      // that fails mid-start may already hold resources, and ZfaModule.stop()
      // is contracted to tolerate a partial start and a second call.
      final first = _ProbeModule('first', log);
      final failing = _ProbeModule(
        'failing',
        log,
        startFailure: AppFailure.policyDenied(
          message: 'module refused to start',
          code: 'probe.module_refused',
        ),
      );
      final unreached = _ProbeModule('unreached', log);

      final result = await boot(modules: [first, failing, unreached]);

      expect(result.isErr, isTrue);
      expect(result.errorOrNull!.code, 'probe.module_refused');
      expect(failing.starts, 1);
      expect(failing.stops, 1, reason: 'the failed module may hold resources');
      expect(first.stops, 1);
      expect(unreached.starts, 0);
      expect(unreached.stops, 0);
      expect(log, [
        'start:first',
        'start:failing',
        'stop:failing',
        'stop:first',
      ], reason: 'teardown runs in reverse start order');
    });

    test('a module whose start() throws is stopped and the failure is '
        'typed', () async {
      final failing = _ProbeModule(
        'throwing',
        log,
        startError: const FormatException('bad module config'),
      );

      final result = await boot(modules: [failing]);

      expect(result.isErr, isTrue);
      expect(failing.stops, 1);
      expect(log, ['start:throwing', 'stop:throwing']);
    });

    test('a throwing stop() does not skip the rest of the teardown', () async {
      final first = _ProbeModule(
        'first',
        log,
        stopError: Exception('stop boom'),
      );
      final failing = _ProbeModule(
        'failing',
        log,
        startFailure: AppFailure.policyDenied(
          message: 'module refused to start',
          code: 'probe.module_refused',
        ),
      );

      final result = await boot(modules: [first, failing]);

      expect(result.isErr, isTrue);
      expect(first.stops, 1);
      expect(failing.stops, 1);
    });
  });

  group('startup failures after adapter hydration', () {
    test('every hydrated adapter is disposed before Err, in reverse order, '
        'and the storage lock is released', () async {
      final first = _HydrationAdapter(const [], log, name: 'first');
      final second = _HydrationAdapter(const [], log, name: 'second');
      final failing = _ProbeModule(
        'failing',
        log,
        startFailure: AppFailure.policyDenied(
          message: 'module refused to start',
          code: 'probe.module_refused',
        ),
      );

      final result = await boot(
        modules: [failing],
        storeAdapters: [first, second],
      );

      expect(result.isErr, isTrue);
      expect(first.loads, 1);
      expect(second.loads, 1);
      expect(first.disposes, 1);
      expect(second.disposes, 1);
      expect(log.where((entry) => entry.startsWith('dispose:')), [
        'dispose:second',
        'dispose:first',
      ]);
      // The OS lock, not the file, is the ownership token: the reopen proves
      // the failure path released it.
      final reopened = await JsonlDurableStorage.open(walFile());
      await reopened.close();
    });

    test(
      'a throwing adapter dispose() does not skip the other adapters',
      () async {
        final first = _HydrationAdapter(const [], log, name: 'first');
        final second = _HydrationAdapter(
          const [],
          log,
          name: 'second',
          disposeError: Exception('dispose boom'),
        );
        final failing = _ProbeModule(
          'failing',
          log,
          startFailure: AppFailure.policyDenied(
            message: 'module refused to start',
            code: 'probe.module_refused',
          ),
        );

        final result = await boot(
          modules: [failing],
          storeAdapters: [first, second],
        );

        expect(result.isErr, isTrue);
        expect(first.disposes, 1);
        expect(second.disposes, 1);
      },
    );
  });

  group('ZuraffaBootstrap.dispose()', () {
    test('disposes container-registered adapters, including one registered '
        'after boot, exactly once and idempotently', () async {
      final hydrated = _HydrationAdapter(const [], log, name: 'hydrated');
      final result = await boot(storeAdapters: [hydrated]);
      expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
      final bootstrap = result.valueOrNull!;

      // Registered on the container AFTER the bootstrap composed it: only
      // `_container.dispose()` can reach it.
      final late = _HydrationAdapter(const [], log, name: 'late');
      bootstrap.container.registerStoreAdapter(late);

      await bootstrap.dispose();
      await bootstrap.dispose();

      expect(late.disposes, 1);
      expect(hydrated.disposes, 1, reason: 'disposed once, never twice');
      expect(log.where((entry) => entry.startsWith('dispose:')), [
        'dispose:late',
        'dispose:hydrated',
      ]);
    });
  });

  group('syncTransport typing', () {
    test('the public field is ZfaSyncTransport<ZorphyEntityBase<Object?>, '
        'Object?>?, never dynamic', () async {
      final result = await boot();
      expect(result.isOk, isTrue, reason: result.errorOrNull?.message);
      final bootstrap = result.valueOrNull!;
      addTearDown(bootstrap.dispose);

      final staticType = _staticTypeOf(bootstrap.syncTransport);

      expect(staticType, startsWith('ZfaSyncTransport<ZorphyEntityBase<'));
      expect(staticType, contains('Object?>'));
      expect(staticType, isNot(contains('dynamic')));
    });

    test('the emitted field and run() parameter spell Object?', () {
      final source = File('lib/src/di/zuraffa_bootstrap.dart')
          .readAsStringSync();
      final fieldLine = source
          .split('\n')
          .firstWhere(
            (line) => line.trimLeft().startsWith('final ZfaSyncTransport<'),
            orElse: () => '',
          );
      expect(fieldLine, contains('ZorphyEntityBase<Object?>, Object?>?'));
      final start = source.indexOf(
        'static Future<Result<ZuraffaBootstrap, AppFailure>> run({',
      );
      final end = source.indexOf('}) async {', start);
      expect(start, isNonNegative, reason: 'run signature not found');
      expect(end, greaterThan(start), reason: 'run signature not closed');
      expect(
        source.substring(start, end),
        contains('ZfaSyncTransport<ZorphyEntityBase<Object?>, Object?>? sync,'),
      );
      expect(source, isNot(contains('ZorphyEntityBase<dynamic>')));
    });
  });
}
