import 'dart:async';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

/// A [KeyValueStore] whose writes can be gated or made to fail.
final class _RecordingStore implements KeyValueStore {
  _RecordingStore({this.failures = 0, this.gate});

  final List<(String, Object?)> writes = <(String, Object?)>[];
  final Map<String, Object?> values = <String, Object?>{};
  int failures;
  final Future<void>? gate;

  @override
  Future<Result<Object?, AppFailure>> read(String key) async {
    return Ok<Object?, AppFailure>(values[key]);
  }

  @override
  Future<Result<void, AppFailure>> write(String key, Object? value) async {
    final gate = this.gate;
    if (gate != null) await gate;
    writes.add((key, value));
    if (failures > 0) {
      failures--;
      return Err<void, AppFailure>(
        AppFailure.from(StateError('store rejected $key'), StackTrace.current),
      );
    }
    values[key] = value;
    return const Ok<void, AppFailure>(null);
  }

  @override
  ZfaSignal<Object?> watch(String key) => ZfaSignal<Object?>(this, values[key]);
}

void main() {
  group('MapI18nProvider beyond the happy path', () {
    test('interpolates, pluralizes and applies overlays', () async {
      final i18n = MapI18nProvider(<String, String>{
        'greet': 'Hello {name}',
        'items.one': 'One item for {count}',
        'items.other': '{count} items',
        'bare': 'Bare',
      });

      expect(i18n.defaultLocale, 'en');
      expect(i18n.fallbackChain, <String>['en']);
      expect(i18n.resolve('greet'), 'Hello {name}');
      expect(i18n.resolve('missing'), isNull);
      expect(i18n.t('greet', <String, Object?>{'name': 'Ada'}), 'Hello Ada');
      expect(i18n.plural('items', 1), 'One item for 1');
      expect(i18n.plural('items', 3), '3 items');
      expect(i18n.plural('bare', 2), 'Bare');
      expect(i18n.plural('missing', 2), 'missing');

      final updates = <Map<String, String>>[];
      final subscription = i18n.overlayUpdates.listen(updates.add);
      addTearDown(subscription.cancel);
      await i18n.applyOverlay(<String, String>{'greet': 'Hi {name}'});
      await Future<void>.delayed(Duration.zero);

      expect(i18n.t('greet', <String, Object?>{'name': 'Ada'}), 'Hi Ada');
      expect(updates, <Map<String, String>>[
        <String, String>{'greet': 'Hi {name}'},
      ]);
    });
  });

  group('FileKeyValueStoreProvider', () {
    test('reads rows once, writes through and refreshes', () async {
      final rows = <Map<String, Object?>>[
        <String, Object?>{'key': 'a', 'value': 1},
        <String, Object?>{'key': 7, 'value': 'ignored'},
      ];
      var rowReads = 0;
      final puts = <String>[];
      final store = FileKeyValueStoreProvider(
        rows: (collection) async {
          rowReads++;
          return rows.map(Map<String, Object?>.of).toList();
        },
        put: (collection, key, row) async {
          puts.add('$collection:$key=${row['value']}');
          rows.removeWhere((existing) => existing['key'] == key);
          rows.add(Map<String, Object?>.of(row));
        },
      );

      expect(((await store.read('a')) as Ok<Object?, AppFailure>).value, 1);
      expect(((await store.read('a')) as Ok<Object?, AppFailure>).value, 1);
      expect(rowReads, 1, reason: 'the replayed rows are cached');

      expect(await store.write('b', 2), isA<Ok<void, AppFailure>>());
      expect(puts, <String>['key_value_store:b=2']);
      expect(((await store.read('b')) as Ok<Object?, AppFailure>).value, 2);
      expect(rowReads, 2, reason: 'a write drops the cache');

      store.refresh();
      await store.read('a');
      expect(rowReads, 3);

      final watcher = store.watch('b');
      await Future<void>.delayed(Duration.zero);
      expect(watcher.value, 2, reason: 'watch hydrates from the rows');
    });

    test('the watcher bound evicts the least-recently-watched key', () async {
      final store = FileKeyValueStoreProvider(
        rows: (_) async => <Map<String, Object?>>[],
        put: (_, _, _) async {},
      );

      final first = store.watch('k0');
      for (var i = 1; i < 65; i++) {
        store.watch('k$i');
      }

      expect(identical(store.watch('k0'), first), isFalse);
    });

    test('store failures surface as typed Err', () async {
      final readFail = FileKeyValueStoreProvider(
        rows: (_) async => throw StateError('boom'),
        put: (_, _, _) async {},
      );
      expect(await readFail.read('a'), isA<Err<Object?, AppFailure>>());

      final writeFail = FileKeyValueStoreProvider(
        rows: (_) async => <Map<String, Object?>>[],
        put: (_, _, _) async => throw StateError('boom'),
      );
      expect(await writeFail.write('a', 1), isA<Err<void, AppFailure>>());
    });
  });

  group('ClockSchedulerProvider', () {
    test('fires on the clock and honours a cancelled token', () async {
      final scheduler = ClockSchedulerProvider(
        const VirtualClockProvider(1000),
      );
      var fired = 0;

      scheduler.schedule(Duration.zero, () => fired++);
      await Future<void>.delayed(Duration.zero);
      expect(fired, 1);

      final cancelled = scheduler.schedule(Duration.zero, () => fired++);
      cancelled.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(fired, 1);

      final tick = await scheduler.tick(const Duration(seconds: 1)).first;
      expect(tick, DateTime.fromMillisecondsSinceEpoch(1000));
    });
  });

  group('PersistedSessionProvider edge paths', () {
    test('hydrate reloads seeds and treats a stored null as absent', () async {
      final store = _RecordingStore()
        ..values['token'] = 'xyz'
        ..values['gone'] = null;
      final session = PersistedSessionProvider(<String, Object?>{
        'token': 'abc',
        'gone': 'here',
        'kept': 'k',
      }, store: store);

      await session.hydrate();

      expect(session.read('token'), 'xyz');
      expect(session.read('gone'), isNull);
      expect(
        session.read('kept'),
        isNull,
        reason: 'Ok(null) is a tombstone: the store has no delete',
      );
    });

    test('a rejected write is recorded and never publishes', () async {
      final store = _RecordingStore(failures: 1);
      final session = PersistedSessionProvider(<String, Object?>{
        'token': 'abc',
      }, store: store);

      session.write('token', 'def');
      await session.settled;

      expect(session.read('token'), 'abc');
      expect(session.takeFailure(), isNotNull);
      expect(session.takeFailure(), isNull);
    });

    test(
      'clear tombstones the snapshot and retries a failed tombstone',
      () async {
        final store = _RecordingStore(failures: 1);
        final session = PersistedSessionProvider(<String, Object?>{
          'token': 'abc',
        }, store: store);

        session.clear();
        await session.settled;
        expect(session.takeFailure(), isNotNull);

        session.clear();
        await session.settled;

        expect(session.takeFailure(), isNull);
        expect(
          store.writes.where((write) => write.$1 == 'token'),
          hasLength(2),
        );
      },
    );

    test('a write superseded by clear cannot resurrect the value', () async {
      final gate = Completer<void>();
      final store = _RecordingStore(gate: gate.future);
      final session = PersistedSessionProvider(
        <String, Object?>{},
        store: store,
      );

      session.write('token', 'abc');
      session.clear();
      gate.complete();
      await session.settled;

      expect(session.read('token'), isNull);
      expect(store.values['token'], isNull);
    });

    test('without a store the session is memory-only', () async {
      final session = PersistedSessionProvider(<String, Object?>{'a': 1});

      session.write('b', 2);
      expect(session.read('b'), 2);

      await session.hydrate();
      await session.settled;

      expect(session.takeFailure(), isNull);
      session.clear();
      expect(session.read('a'), isNull);
    });
  });
}
