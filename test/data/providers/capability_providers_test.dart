import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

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
      final before = DateTime.utc(2026, 1, 15, 12, 0, 0);
      final system = SystemClockProvider();

      expect(system.now().isBefore(before), isFalse);
      await system.sleep(Duration.zero);

      final virtual = VirtualClockProvider(0);

      // dev.77 VirtualClockProvider is a real virtual clock: now() is UTC and
      // sleep() blocks until advance() moves the clock (it no longer returns
      // immediately or self-advances).
      expect(virtual.now().isUtc, isTrue);
      expect(virtual.now().millisecondsSinceEpoch, 0);
      final pending = virtual.sleep(const Duration(days: 1));
      expect(
        virtual.now().millisecondsSinceEpoch,
        0,
        reason: 'sleep alone does not advance the virtual clock',
      );
      virtual.advance(const Duration(days: 1));
      await pending;
      expect(virtual.now().isUtc, isTrue);
      expect(virtual.now().millisecondsSinceEpoch, 86400000);
    });

    test('ProcessIdempotencyOwnerProvider derives a stable owner id', () {
      final derived = ProcessIdempotencyOwnerProvider();

      expect(derived.ownerId, isNotEmpty);
      expect(ProcessIdempotencyOwnerProvider().ownerId, derived.ownerId);
      expect(ProcessIdempotencyOwnerProvider(ownerId: 'x').ownerId, 'x');
    });
  });
}
