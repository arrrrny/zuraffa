import 'dart:async';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// A [KeyValueStore] whose writes are released by hand and can be rejected,
/// so the persisted session's queue and tombstone state are observable.
final class _ControlledStore implements KeyValueStore {
  final Map<String, Object?> values = <String, Object?>{};
  final List<_Write> writes = <_Write>[];
  bool rejectNextWrite = false;

  @override
  Future<Result<void, AppFailure>> write(String key, Object? value) {
    if (rejectNextWrite) {
      rejectNextWrite = false;
      return Future<Result<void, AppFailure>>.value(
        Result<void, AppFailure>.err(
          AppFailure.storage(
            message: 'rejected by test',
            code: 'test.rejected',
          ),
        ),
      );
    }
    final write = _Write(key, value);
    writes.add(write);
    return write.completer.future;
  }

  void complete(int index) {
    final write = writes[index];
    values[write.key] = write.value;
    write.completer.complete(const Result<void, AppFailure>.ok(null));
  }

  @override
  Future<Result<Object?, AppFailure>> read(String key) async =>
      Result<Object?, AppFailure>.ok(values[key]);

  @override
  ZfaSignal<Object?> watch(String key) => ZfaSignal<Object?>(this, values[key]);
}

final class _Write {
  _Write(this.key, this.value);

  final String key;
  final Object? value;
  final Completer<Result<void, AppFailure>> completer =
      Completer<Result<void, AppFailure>>();
}

Future<void> _turn() => Future<void>.delayed(Duration.zero);

void main() {
  group('the in-memory capability providers honour their contracts', () {
    test('MapI18nProvider reports its locale and falls back to the key', () {
      final i18n = MapI18nProvider(<String, String>{'hello': 'Hi'});

      expect(i18n.activeLocale, 'en');
      expect(i18n.t('hello'), 'Hi');
      expect(i18n.t('missing'), 'missing');
    });

    test('InMemorySessionProvider reads back, overwrites and clears', () {
      final session = InMemorySessionProvider();

      expect(session.read('token'), isNull);
      session.write('token', 'abc');
      expect(session.read('token'), 'abc');
      session.write('token', 'def');
      expect(session.read('token'), 'def');
      session.clear();
      expect(session.read('token'), isNull);
    });

    test('PersistedSessionProvider copies its seed and persists through '
        'its store', () async {
      final seed = <String, Object?>{'token': 'abc'};
      final store = InMemoryKeyValueStoreProvider();
      final session = PersistedSessionProvider(seed, store: store);

      expect(session.read('token'), 'abc');
      session.write('other', 1);
      await Future<void>.delayed(Duration.zero);
      expect(session.read('other'), 1);
      expect(((await store.read('other')) as Ok<Object?, AppFailure>).value, 1);
      expect(seed, <String, Object?>{
        'token': 'abc',
      }, reason: 'the seed map is copied, never held by reference');
      session.clear();
      await Future<void>.delayed(Duration.zero);
      expect(session.read('token'), isNull);
      expect(
        ((await store.read('token')) as Ok<Object?, AppFailure>).value,
        isNull,
      );
    });

    test('PersistedSessionProvider.dispose drains the queue once and '
        'releases the state', () async {
      final store = _ControlledStore();
      final session = PersistedSessionProvider(
        <String, Object?>{},
        store: store,
      );
      session.write('token', 'value');
      await _turn();

      var disposed = false;
      final first = session.dispose();
      unawaited(first.then((_) => disposed = true));
      await _turn();
      expect(
        disposed,
        isFalse,
        reason: 'dispose completed before the queued write settled',
      );

      store.complete(0);
      await first;
      expect(store.values['token'], 'value');
      expect(
        session.read('token'),
        isNull,
        reason: 'dispose releases the snapshot it drained',
      );

      await session.dispose();
      expect(
        store.writes,
        hasLength(1),
        reason: 'a second dispose re-ran the drained queue',
      );
    });

    test('PersistedSessionProvider.failedTombstones exposes the rejected '
        'tombstones read-only', () async {
      final store = _ControlledStore()..values['token'] = 'seed';
      final session = PersistedSessionProvider(<String, Object?>{
        'token': 'seed',
      }, store: store);

      expect(session.failedTombstones, isEmpty);
      store.rejectNextWrite = true;
      session.clear();
      await _turn();
      expect(session.failedTombstones, <String>{'token'});
      expect(
        () => session.failedTombstones.add('intruder'),
        throwsUnsupportedError,
        reason: 'the view must not let a caller mutate the retry set',
      );

      session.clear();
      await _turn();
      expect(
        session.failedTombstones,
        isEmpty,
        reason: 'a retried tombstone is no longer pending',
      );
      store.complete(0);
      await session.settled;
    });

    test('InMemoryKeyValueStoreProvider stores and publishes writes', () async {
      final store = InMemoryKeyValueStoreProvider();
      final watched = store.watch('k');

      expect(watched.value, isNull);
      expect((await store.read('k')), isA<Ok<Object?, AppFailure>>());
      expect((await store.write('k', 'v')), isA<Ok<void, AppFailure>>());
      expect(watched.value, 'v');
      expect(((await store.read('k')) as Ok<Object?, AppFailure>).value, 'v');
      expect(identical(store.watch('k'), watched), isTrue);
    });

    test('SeededRandomIdProvider is deterministic per seed', () {
      final first = SeededRandomIdProvider(7);
      final sameSeed = SeededRandomIdProvider(7);
      final otherSeed = SeededRandomIdProvider(8);

      final ids = <String>[for (var i = 0; i < 5; i++) first.nextId()];
      final same = <String>[for (var i = 0; i < 5; i++) sameSeed.nextId()];
      final other = <String>[for (var i = 0; i < 5; i++) otherSeed.nextId()];

      expect(ids.every((id) => id.length == 8), isTrue);
      expect(same, ids);
      expect(other, isNot(ids));
    });

    test('the clock providers answer now() and sleep()', () async {
      final before = DateTime.now();
      final system = SystemClockProvider();

      expect(system.now().isBefore(before), isFalse);
      await system.sleep(Duration.zero);

      final virtual = VirtualClockProvider(0);

      expect(virtual.now(), DateTime.fromMillisecondsSinceEpoch(0));
      await virtual.sleep(const Duration(days: 1));
      expect(virtual.now(), DateTime.fromMillisecondsSinceEpoch(0));
    });

    test('ProcessIdempotencyOwnerProvider derives a stable owner id', () {
      final derived = ProcessIdempotencyOwnerProvider();

      expect(derived.ownerId, isNotEmpty);
      expect(ProcessIdempotencyOwnerProvider().ownerId, derived.ownerId);
      expect(ProcessIdempotencyOwnerProvider(ownerId: 'x').ownerId, 'x');
    });
  });
}
