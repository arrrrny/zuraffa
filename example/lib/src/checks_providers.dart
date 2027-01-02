import 'dart:async';
import 'dart:io';

import 'package:zuraffa/zuraffa.dart';

import 'example_harness.dart';

/// A controllable [ClockService] for the scheduler check: [sleep] parks until
/// [advance] moves simulated time past the sleep's due instant, so a scheduled
/// callback can be shown pending before its deadline and fired only after the
/// clock advances to it. [VirtualClockProvider] is likewise advance-driven
/// (its [sleep] waits for [VirtualClockProvider.advance] rather than completing
/// immediately); [ManualClock] is used here to inspect pending sleeps and to
/// prove a callback stays pending until the clock reaches its deadline.
class _ManualClock implements ClockService {
  _ManualClock(this._nowMillis);

  int _nowMillis;
  final List<_PendingSleep> _pending = <_PendingSleep>[];

  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(_nowMillis);

  @override
  Future<void> sleep(Duration duration) {
    final pending = _PendingSleep(
      _nowMillis + duration.inMilliseconds,
      Completer<void>(),
    );
    _pending.add(pending);
    return pending.completer.future;
  }

  /// Moves simulated time forward, completing every sleep due in the window.
  void advance(Duration duration) {
    final target = _nowMillis + duration.inMilliseconds;
    final due = <_PendingSleep>[];
    _pending.removeWhere((p) {
      if (p.due <= target) {
        due.add(p);
        return true;
      }
      return false;
    });
    _nowMillis = target;
    for (final p in due) {
      p.completer.complete();
    }
  }
}

class _PendingSleep {
  _PendingSleep(this.due, this.completer);

  final int due;
  final Completer<void> completer;
}

/// REQ-02: Service providers (`ClockSchedulerProvider`, `SystemClockProvider`,
/// `VirtualClockProvider`, `SeededRandomIdProvider`, `UuidRandomIdProvider`,
/// `Sha256CryptoHashProvider`, `MapI18nProvider`, `InMemorySessionProvider`,
/// `PersistedSessionProvider`, `ProcessIdempotencyOwnerProvider`).
Future<void> checkReq02ServiceProviders() async {
  // Clocks & scheduler.
  const systemClock = SystemClockProvider();
  final sysNow = systemClock.now();
  await systemClock.sleep(Duration.zero);
  // Smoke check only: SystemClockProvider returns the wall clock, but the two
  // readings are not asserted ordered — the host clock may step backwards
  // (NTP). Deterministic ordering is asserted on the virtual clock below.
  check(
    sysNow.difference(DateTime.now()).abs() < const Duration(hours: 1),
    'SystemClockProvider.now() returns a plausible wall-clock reading',
  );

  final virtualClock = VirtualClockProvider(1700000000000);
  checkEquals(
    virtualClock.now(),
    DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
    'VirtualClockProvider.now()',
  );
  // The scheduler needs a CONTROLLABLE clock: VirtualClockProvider is
  // advance-driven (sleep waits for advance() rather than completing
  // immediately), so _ManualClock is used here to inspect pending sleeps and
  // to prove a callback stays pending until the clock reaches its deadline.
  final schedClock = _ManualClock(1700000000000);
  final scheduler = ClockSchedulerProvider(schedClock);
  var fired = 0;
  scheduler.schedule(const Duration(seconds: 5), () => fired++);
  final cancelled = scheduler.schedule(
    const Duration(seconds: 5),
    () => fired++,
  );
  cancelled.cancel();
  await Future<void>.delayed(Duration.zero);
  checkEquals(
    fired,
    0,
    'ClockSchedulerProvider callback pending before its deadline',
  );
  checkEquals(
    schedClock.now(),
    DateTime.fromMillisecondsSinceEpoch(1700000000000),
    'clock did not advance while the callback was pending',
  );
  schedClock.advance(const Duration(seconds: 5));
  await Future<void>.delayed(Duration.zero);
  checkEquals(
    fired,
    1,
    'ClockSchedulerProvider fired once the clock reached the deadline',
  );
  checkThrows<ArgumentError>(
    () => scheduler.tick(Duration.zero),
    'ClockSchedulerProvider.tick(Duration.zero)',
  );
  // tick on a fresh controllable clock: it emits the advanced instant.
  final tickClock = _ManualClock(1700000000000);
  final tickScheduler = ClockSchedulerProvider(tickClock);
  final tickFirst = tickScheduler.tick(const Duration(seconds: 10)).first;
  await Future<void>.delayed(Duration.zero); // let the tick register its sleep
  tickClock.advance(const Duration(seconds: 10));
  checkEquals(
    await tickFirst,
    tickClock.now(),
    'ClockSchedulerProvider.tick() emits the advanced instant',
  );

  // Random ID providers.
  final seededA = SeededRandomIdProvider(42);
  final seededB = SeededRandomIdProvider(42);
  final seqA = <String>[seededA.nextId(), seededA.nextId(), seededA.nextId()];
  final seqB = <String>[seededB.nextId(), seededB.nextId(), seededB.nextId()];
  checkEquals(seqA.join(','), seqB.join(','), 'SeededRandomIdProvider parity');

  const uuidProvider = UuidRandomIdProvider();
  final uuid1 = uuidProvider.nextId();
  final uuid2 = uuidProvider.nextId();
  check(uuid1 != uuid2, 'UuidRandomIdProvider produced duplicate IDs');
  final uuidPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );
  check(uuidPattern.hasMatch(uuid1), 'UuidRandomIdProvider invalid v4: $uuid1');

  // SHA-256 hash vector for UTF-8 'zuraffa'.
  const hasher = Sha256CryptoHashProvider();
  checkEquals(
    hasher.sha256('zuraffa'.codeUnits),
    'd6ad7fcd2bf768bf06dbbf84a9663313976107d702e4ab44a3036ed5210f58f0',
    'Sha256CryptoHashProvider vector',
  );

  // MapI18nProvider.
  final i18n = MapI18nProvider(<String, String>{
    'greeting': 'Hello, {name}!',
    'items.one': '{count} item',
    'items.other': '{count} items',
  });
  checkEquals(i18n.activeLocale, 'en', 'MapI18nProvider.activeLocale');
  checkEquals(
    i18n.t('greeting', <String, Object?>{'name': 'Zuraffa'}),
    'Hello, Zuraffa!',
    'MapI18nProvider.t interpolation',
  );
  checkEquals(i18n.t('missing.key'), 'missing.key', 'MapI18nProvider missing');
  checkEquals(i18n.plural('items', 1), '1 item', 'MapI18nProvider plural one');
  checkEquals(
    i18n.plural('items', 3),
    '3 items',
    'MapI18nProvider plural other',
  );
  final overlays = <Map<String, String>>[];
  final sub = i18n.overlayUpdates.listen(overlays.add);
  await i18n.applyOverlay(<String, String>{'greeting': 'Hi, {name}!'});
  await Future<void>.delayed(Duration.zero);
  await sub.cancel();
  checkEquals(
    i18n.t('greeting', <String, Object?>{'name': 'World'}),
    'Hi, World!',
    'MapI18nProvider overlay',
  );
  checkEquals(overlays.length, 1, 'MapI18nProvider overlayUpdates count');

  // InMemorySessionProvider.
  final memSession = InMemorySessionProvider();
  memSession.write('token', 'abc');
  checkEquals(memSession.read('token'), 'abc', 'InMemorySessionProvider read');
  memSession.clear();
  checkEquals(memSession.read('token'), null, 'InMemorySessionProvider clear');

  // PersistedSessionProvider across instances sharing a KeyValueStore.
  final kv = InMemoryKeyValueStoreProvider();
  final seed = <String, Object?>{'token': 'seed-token'};
  final session1 = PersistedSessionProvider(seed, store: kv);
  seed['token'] = 'mutated-outside';
  checkEquals(
    session1.read('token'),
    'seed-token',
    'PersistedSessionProvider copies seed',
  );
  session1.write('token', 'fresh-token');
  await session1.settled;
  checkEquals(session1.takeFailure(), null, 'PersistedSessionProvider failure');

  final session2 = PersistedSessionProvider(<String, Object?>{
    'token': 'stale',
  }, store: kv);
  await session2.hydrate();
  checkEquals(
    session2.read('token'),
    'fresh-token',
    'PersistedSessionProvider hydrate reload',
  );
  session2.clear();
  await session2.settled;
  checkEquals(session2.read('token'), null, 'PersistedSessionProvider clear');
  await session1.dispose();
  await session2.dispose();

  // ProcessIdempotencyOwnerProvider.
  final owner1 = ProcessIdempotencyOwnerProvider();
  final owner2 = ProcessIdempotencyOwnerProvider();
  check(owner1.ownerId.isNotEmpty, 'ProcessIdempotencyOwnerProvider empty id');
  checkEquals(
    owner1.ownerId,
    owner2.ownerId,
    'ProcessIdempotencyOwnerProvider stable ownerId',
  );
  checkEquals(
    ProcessIdempotencyOwnerProvider.resolveBootId(
      isLinux: true,
      isMacOS: false,
      procBootId: 'linux-boot-id',
    ),
    'linux-boot-id',
    'resolveBootId linux branch',
  );
  checkEquals(
    ProcessIdempotencyOwnerProvider.resolveBootId(
      isLinux: false,
      isMacOS: true,
      sysctl: (_, _) => 'macos-boot-id\n',
    ),
    'macos-boot-id',
    'resolveBootId macOS branch',
  );
}

/// REQ-03: File rows and key-value providers (`FileRowsReader`,
/// `FileRowsWriter`, `FileKeyValueStoreProvider`,
/// `InMemoryKeyValueStoreProvider`).
Future<void> checkReq03FileRowsAndKv() async {
  // In-memory KV checks.
  final memKv = InMemoryKeyValueStoreProvider();
  final memSignal = memKv.watch('theme');
  checkEquals(memSignal.value, null, 'InMemoryKV initial missing key');
  checkEquals(
    (await memKv.read('missing')).valueOrNull,
    null,
    'InMemoryKV read missing',
  );
  check((await memKv.write('theme', 'dark')).isOk, 'InMemoryKV write');
  checkEquals(
    (await memKv.read('theme')).valueOrNull,
    'dark',
    'InMemoryKV read written',
  );
  checkEquals(memSignal.value, 'dark', 'InMemoryKV watch signal');
  check((await memKv.write('absent', null)).isOk, 'InMemoryKV null remove');

  // File rows typedefs + FileKeyValueStoreProvider persistence across reopen.
  await withTempDir((dir) async {
    final walRows = FileWalRows(directoryPath: dir.path);
    final FileRowsReader reader = walRows.rows;
    final FileRowsWriter writer = walRows.put;

    await writer('settings', 'lang', <String, Object?>{
      'key': 'lang',
      'value': 'en',
    });
    final readBack = await reader('settings');
    checkEquals(readBack.length, 1, 'FileRowsReader round-trip count');
    checkEquals(readBack.single['value'], 'en', 'FileRowsReader round-trip');

    final fileKv1 = FileKeyValueStoreProvider(
      rows: reader,
      put: writer,
      collection: 'kv_demo',
    );
    checkEquals(
      (await fileKv1.read('missing')).valueOrNull,
      null,
      'FileKV read missing',
    );
    check(
      (await fileKv1.write('endpoint', 'https://example.invalid')).isOk,
      'FileKV write',
    );
    check((await fileKv1.write('absent', null)).isOk, 'FileKV null tombstone');
    fileKv1.dispose();

    // Fresh instance on the same temp directory.
    final fileKv2 = FileKeyValueStoreProvider(
      rows: FileWalRows(directoryPath: dir.path).rows,
      put: FileWalRows(directoryPath: dir.path).put,
      collection: 'kv_demo',
    );
    checkEquals(
      (await fileKv2.read('endpoint')).valueOrNull,
      'https://example.invalid',
      'FileKV persistence across reopen',
    );

    // Battle-test probe: corrupt backing file must return typed Err.
    File('${dir.path}/kv_demo.wal')
        .writeAsStringSync('{not-json\n', flush: true);
    fileKv2.refresh();
    final corruptRead = await fileKv2.read('endpoint');
    check(
      corruptRead.isErr,
      'FileKV corrupt backing file must return Err, got Ok',
    );
    checkEquals(
      corruptRead.errorOrNull?.code,
      'key_value_store.read.failed',
      'FileKV corrupt backing error code',
    );
    fileKv2.dispose();
  });
}
