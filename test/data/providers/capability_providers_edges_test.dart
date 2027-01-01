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
  final Completer<void> _entered = Completer<void>();

  /// Completes when the first [write] enters the store, before it waits on
  /// [gate]: a caller can hold an outstanding write across another mutation.
  Future<void> get entered => _entered.future;

  @override
  Future<Result<Object?, AppFailure>> read(String key) async {
    return Ok<Object?, AppFailure>(values[key]);
  }

  @override
  Future<Result<void, AppFailure>> write(String key, Object? value) async {
    if (!_entered.isCompleted) _entered.complete();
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

/// A [ClockService] that records every requested sleep and never elapses.
final class _RecordingClock implements ClockService {
  _RecordingClock(this.nowMs);

  final int nowMs;
  final List<Duration> sleeps = <Duration>[];

  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(nowMs);

  @override
  Future<void> sleep(Duration duration) async {
    sleeps.add(duration);
  }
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
      expect(
        rowReads,
        1,
        reason: "this instance's write updates the cache in place",
      );

      store.refresh();
      await store.read('a');
      expect(rowReads, 2, reason: 'refresh drops the cache');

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
      final second = store.watch('k1');
      for (var i = 2; i < 64; i++) {
        store.watch('k$i');
      }
      store.watch('k0'); // refresh: k0 is now the most recent
      store.watch('k64'); // over the bound: evicts k1, not k0

      expect(identical(store.watch('k0'), first), isTrue);
      expect(identical(store.watch('k1'), second), isFalse);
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

    test(
      'concurrent writes serialize: disk, cache and watcher agree',
      () async {
        final rows = <Map<String, Object?>>[];
        final commits = <Object?>[];
        final store = FileKeyValueStoreProvider(
          rows: (_) async => rows.map(Map<String, Object?>.of).toList(),
          put: (collection, key, row) async {
            // Only the first write is slow, keyed by identity rather than
            // shared state: `commits.isEmpty` is read at entry, so on an
            // unserialized store both writes would enter before either
            // commits and both delays would be scheduled. With this guard an
            // unserialized second write commits first and the disk ends on
            // the older value.
            if (row['value'] == 'v1') {
              await Future<void>.delayed(const Duration(milliseconds: 30));
            }
            commits.add(row['value']);
            rows.removeWhere((existing) => existing['key'] == key);
            rows.add(Map<String, Object?>.of(row));
          },
        );
        final watcher = store.watch('k');

        final first = store.write('k', 'v1');
        final second = store.write('k', 'v2');
        await first;
        await second;

        expect(commits, <Object?>[
          'v1',
          'v2',
        ], reason: 'writes commit in call order');
        expect(
          rows.single['value'],
          'v2',
          reason: 'the last write wins on disk',
        );
        expect(
          watcher.value,
          'v2',
          reason: 'the watcher sees the same last write',
        );
        expect(
          ((await store.read('k')) as Ok<Object?, AppFailure>).value,
          'v2',
          reason: 'the cache agrees with disk',
        );
      },
    );

    test(
      'a write keeps the cache warm: no rows replay on the next read',
      () async {
        var rowReads = 0;
        final rows = <Map<String, Object?>>[
          <String, Object?>{'key': 'a', 'value': 1},
        ];
        final store = FileKeyValueStoreProvider(
          rows: (collection) async {
            rowReads++;
            return rows.map(Map<String, Object?>.of).toList();
          },
          put: (collection, key, row) async {
            rows.removeWhere((existing) => existing['key'] == key);
            rows.add(Map<String, Object?>.of(row));
          },
        );

        expect(((await store.read('a')) as Ok<Object?, AppFailure>).value, 1);
        expect(rowReads, 1);

        for (var i = 0; i < 5; i++) {
          expect(await store.write('k$i', i), isA<Ok<void, AppFailure>>());
          expect(
            ((await store.read('k$i')) as Ok<Object?, AppFailure>).value,
            i,
          );
        }
        expect(
          rowReads,
          1,
          reason: "this instance's writes update the cache in place",
        );
      },
    );

    test('a warm watch seeds synchronously and reads no rows', () async {
      var rowReads = 0;
      final store = FileKeyValueStoreProvider(
        rows: (_) async {
          rowReads++;
          return <Map<String, Object?>>[
            <String, Object?>{'key': 'a', 'value': 7},
          ];
        },
        put: (_, _, _) async {},
      );

      expect(((await store.read('a')) as Ok<Object?, AppFailure>).value, 7);
      expect(rowReads, 1);

      final watcher = store.watch('a');
      expect(
        watcher.value,
        7,
        reason: 'seeded from the cache, before any await',
      );
      await Future<void>.delayed(Duration.zero);
      expect(rowReads, 1, reason: 'a warm watch hydrates nothing');
    });

    test('dispose releases the watchers and fences late updates', () async {
      final rowsGate = Completer<List<Map<String, Object?>>>();
      final rows = <Map<String, Object?>>[];
      final store = FileKeyValueStoreProvider(
        rows: (_) async {
          if (!rowsGate.isCompleted) await rowsGate.future;
          return rows.map(Map<String, Object?>.of).toList();
        },
        put: (collection, key, row) async {
          rows.removeWhere((existing) => existing['key'] == key);
          rows.add(Map<String, Object?>.of(row));
        },
      );
      final watcher = store.watch('k'); // its hydration is held by the gate
      final other = store.watch('other');

      store.dispose();

      // Reading a disposed ZfaSignal throws StateError (the signal, not the
      // provider, is what is disposed); watch() on a disposed provider is the
      // one that throws ZfaMisuseError (file_key_value_store_provider.dart:140).
      expect(() => watcher.value, throwsStateError);
      expect(() => other.value, throwsStateError);
      expect(() => store.watch('k'), throwsA(isA<ZfaMisuseError>()));

      rowsGate.complete(<Map<String, Object?>>[]);
      await Future<void>.delayed(Duration.zero);
      expect(
        () => watcher.value,
        throwsStateError,
        reason: 'a late hydration never touches a released signal',
      );

      // The re-emit fences writes after dispose: a late write is a typed Err
      // and never reaches the store (the "late updates" this test fences).
      final write = await store.write('k', 1);
      expect(write.isErr, isTrue, reason: 'a late write is refused');
      expect(
        write.errorOrNull!.code,
        'key_value_store.disposed',
        reason: 'the refusal names the disposed store',
      );
      expect(rows, isEmpty, reason: 'a fenced write must not reach the store');
    });
  });

  group('ClockSchedulerProvider', () {
    test('fires on the clock and honours a cancelled token', () async {
      final clock = _RecordingClock(1000);
      final scheduler = ClockSchedulerProvider(clock);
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
      expect(clock.sleeps.last, const Duration(seconds: 1));
    });

    test('rejects a non-positive period synchronously', () {
      final scheduler = ClockSchedulerProvider(_RecordingClock(1000));

      // The guard runs before the generator: calling tick throws here, so no
      // subscription can start an unbounded loop.
      expect(() => scheduler.tick(Duration.zero), throwsArgumentError);
      expect(
        () => scheduler.tick(const Duration(seconds: -1)),
        throwsArgumentError,
      );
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
        final store = _RecordingStore(failures: 1)
          ..values['token'] = '[REDACTED]';
        final session = PersistedSessionProvider(<String, Object?>{
          'token': 'abc',
        }, store: store);

        session.clear();
        await session.settled;
        expect(session.takeFailure(), isNotNull);
        expect(session.read('token'), isNull);
        expect(
          store.values['token'],
          '[REDACTED]',
          reason: 'the rejected tombstone never reached the store',
        );

        session.clear();
        await session.settled;

        expect(session.takeFailure(), isNull);
        expect(
          store.writes.where((write) => write.$1 == 'token'),
          <(String, Object?)>[('token', null), ('token', null)],
        );
        expect(store.values['token'], isNull);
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
      await store.entered; // the write is inside the store, held by the gate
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
