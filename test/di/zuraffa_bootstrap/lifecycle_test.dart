import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../support/bootstrap_probes.dart';

/// A module that records its start/stop into a shared log.
final class _LogModule extends ZfaModule {
  _LogModule(this.id, this._log);

  @override
  final String id;

  final List<String> _log;
  int stops = 0;

  @override
  Future<Result<void, AppFailure>> start(ZfaContext context) async {
    _log.add('start:$id');
    return const Ok<void, AppFailure>(null);
  }

  @override
  Future<void> stop() async {
    stops++;
    _log.add('stop:$id');
  }
}

/// A store adapter that owns a broadcast stream and closes it in [dispose],
/// recording the stream close (and its completion) before its own entry.
final class _StreamAdapter implements ZfaStoreAdapter<ProbeEntity> {
  _StreamAdapter(this._log, this._name) {
    _controller = StreamController<List<ProbeEntity>>.broadcast();
    _subscription = _controller.stream.listen(
      (_) {},
      onDone: () {
        _log.add('stream-done:$_name');
        if (!_done.isCompleted) _done.complete();
      },
    );
  }

  final List<String> _log;
  final String _name;
  final Completer<void> _done = Completer<void>();
  late final StreamController<List<ProbeEntity>> _controller;
  late final StreamSubscription<List<ProbeEntity>> _subscription;
  int disposes = 0;

  bool get streamClosed => _controller.isClosed;

  @override
  ZorphyEntityDescriptor<ProbeEntity> get descriptor => const ProbeDescriptor();

  @override
  Future<Result<List<ProbeEntity>, AppFailure>> load() async =>
      Result.ok(const <ProbeEntity>[]);

  @override
  Future<void> dispose() async {
    disposes++;
    _log.add('stream-close:$_name');
    await _controller.close();
    await _done.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw StateError('stream $_name did not close'),
    );
    await _subscription.cancel();
    _log.add('dispose:$_name');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;
  late List<String> log;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zuraffa-bootstrap-lifecycle-');
    log = <String>[];
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  File walFile() => File('${dir.path}/zuraffa_durable.jsonl');

  test('dispose closes streams and storage handles in reverse registration '
      'order and tolerates repeated dispose', () async {
    final first = _LogModule('first', log);
    final second = _LogModule('second', log);
    final adapterA = _StreamAdapter(log, 'adapterA');
    final adapterB = _StreamAdapter(log, 'adapterB');

    final bootstrap = await ZuraffaBootstrap.run(
      descriptors: const [ProbeDescriptor()],
      modules: [first, second],
      persistence: FileWalPersistenceDescriptor(directoryPath: dir.path),
      storeAdapters: [adapterA, adapterB],
      closeSyncTransport: () async {
        log.add('closeSync');
      },
      closeStorageOverride: () async {
        // The override runs after the real storage close; reopening the WAL
        // here proves the single-owner lock was released before it ran.
        final reopened = await JsonlDurableStorage.open(walFile());
        await reopened.close();
        log.add('closeStorage:reopened');
      },
    );
    expect(bootstrap.isOk, isTrue, reason: bootstrap.errorOrNull?.message);
    final boot = bootstrap.valueOrNull!;

    await boot.dispose();

    // Modules stop in reverse start order; the sync transport closes before
    // the container; adapters dispose in reverse registration order, each
    // closing its stream first; the storage lock is released last.
    expect(log.indexOf('stop:second'), lessThan(log.indexOf('stop:first')));
    expect(
      log.indexOf('closeSync'),
      lessThan(log.indexOf('stream-close:adapterB')),
    );
    expect(
      log.indexOf('stream-close:adapterB'),
      lessThan(log.indexOf('stream-close:adapterA')),
    );
    expect(
      log.indexOf('stream-done:adapterB'),
      lessThan(log.indexOf('dispose:adapterA')),
    );
    expect(
      log.indexOf('dispose:adapterA'),
      lessThan(log.indexOf('closeStorage:reopened')),
    );
    expect(adapterA.disposes, 1);
    expect(adapterB.disposes, 1);
    expect(adapterA.streamClosed, isTrue);
    expect(adapterB.streamClosed, isTrue);
    expect(first.stops, 1);
    expect(second.stops, 1);

    // The complete disposal log, in order: modules start in registration order
    // and stop in reverse, the sync transport closes after the module stops
    // and before the adapters, adapters dispose in reverse registration order
    // each closing its stream first, and the storage lock is released last.
    // Requiring the full sequence — and every event exactly once — rejects a
    // skipped transport close, an out-of-order teardown, or a doubled close.
    expect(log, hasLength(12));
    expect(
      log,
      equals(<String>[
        'start:first',
        'start:second',
        'stop:second',
        'stop:first',
        'closeSync',
        'stream-close:adapterB',
        'stream-done:adapterB',
        'dispose:adapterB',
        'stream-close:adapterA',
        'stream-done:adapterA',
        'dispose:adapterA',
        'closeStorage:reopened',
      ]),
    );

    // Repeated dispose is a no-op: nothing disposes twice and the storage
    // close override runs only on the first dispose.
    await boot.dispose();
    await boot.dispose();
    expect(adapterA.disposes, 1);
    expect(adapterB.disposes, 1);
    expect(first.stops, 1);
    expect(second.stops, 1);
    expect(
      log.where((entry) => entry == 'closeStorage:reopened'),
      hasLength(1),
    );

    // The storage handle was released: the WAL reopens independently.
    final reopened = await JsonlDurableStorage.open(walFile());
    await reopened.close();
  });
}
