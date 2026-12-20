import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

int _double(int value) => value * 2;

ZfaMarketContext _market({
  String languageTag = 'en',
  String countryCode = 'US',
  String currencyCode = 'USD',
  String timeZoneId = 'America/New_York',
  bool isRtl = false,
}) {
  return ZfaMarketContext(
    languageTag: languageTag,
    countryCode: countryCode,
    currencyCode: currencyCode,
    timeZoneId: timeZoneId,
    isRtl: isRtl,
  );
}

ZfaFlightRecord _record(int sequence) {
  return ZfaFlightRecord(
    sequence: sequence,
    kind: ZfaFlightRecordKind.boot,
    timestamp: DateTime.fromMillisecondsSinceEpoch(sequence),
    traceId: 'trace-$sequence',
    name: 'boot.$sequence',
    data: <String, Object?>{'sequence': sequence},
  );
}

/// A clock pinned to one instant: two exports share a timestamp, so a
/// differing path can only come from the collision suffix.
final class _FixedClock implements ZfaClock {
  const _FixedClock(this.instant);

  final DateTime instant;

  @override
  DateTime get now => instant;

  @override
  int get nowMillis => instant.millisecondsSinceEpoch;

  @override
  Future<void> sleep(Duration by) async {}

  @override
  Timer createTimer(Duration by, void Function() callback) =>
      Timer(by, callback);
}

void main() {
  group('AppVersionGateProvider', () {
    test('fetch delegates to the version-policy transport', () async {
      var calls = 0;
      final provider = AppVersionGateProvider(
        fetchPolicy: () async {
          calls++;
          return const Ok<ZfaAppVersionPolicy?, AppFailure>(
            ZfaAppVersionPolicy(latestVersion: '2.0.0'),
          );
        },
        file: File('${Directory.systemTemp.path}/unused-version.json'),
      );

      final result = await provider.fetch();

      expect(calls, 1);
      expect(result.valueOrNull?.latestVersion, '2.0.0');
    });

    test('write then read round-trips and leaves no temp file behind', () {
      final directory = Directory.systemTemp.createTempSync('zfa-version-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/nested/version.json');
      final provider = AppVersionGateProvider(
        fetchPolicy: () async =>
            const Ok<ZfaAppVersionPolicy?, AppFailure>(null),
        file: file,
      );

      expect(provider.read(), isNull);

      const policy = ZfaAppVersionPolicy(
        minimumSupportedVersion: '1.2.0',
        latestVersion: '1.3.0',
      );
      provider.write(policy);

      expect(file.existsSync(), isTrue);
      expect(File('${file.path}.tmp').existsSync(), isFalse);
      expect(provider.read(), policy);
    });

    test('a corrupt, non-map or wire-invalid cache reads as absent', () {
      final directory = Directory.systemTemp.createTempSync('zfa-version-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/version.json');
      final provider = AppVersionGateProvider(
        fetchPolicy: () async =>
            const Ok<ZfaAppVersionPolicy?, AppFailure>(null),
        file: file,
      );

      for (final contents in <String>[
        'not json',
        '[]',
        '{"minimumSupportedVersion": 1}',
      ]) {
        file.writeAsStringSync(contents);
        expect(provider.read(), isNull, reason: contents);
      }
    });
  });

  group('IsolateComputePool', () {
    test('runs work on an isolate and returns each result', () async {
      final pool = IsolateComputePool(maxConcurrency: 1);
      addTearDown(pool.close);

      final results = await Future.wait(<Future<Result<int, AppFailure>>>[
        pool.run<int, int>(21, _double),
        pool.run<int, int>(4, _double),
      ]);

      expect(results.map((result) => result.valueOrNull), <int>[42, 8]);
    });

    test('an aborted context answers a typed Err, not a result', () async {
      final pool = IsolateComputePool();
      addTearDown(pool.close);
      final token = CancellationToken();
      final context = ZfaContext.root(cancellation: token);
      token.cancel('operator stopped the task');

      final result = await pool.run<int, int>(21, _double, context: context);

      expect(result, isA<Err<int, AppFailure>>());
      expect(result.errorOrNull, isNotNull);
    });
  });

  group('ZfaConnectivityProvider', () {
    test('reports state, fans out transitions, resolves whenOnline', () async {
      final provider = ZfaConnectivityProvider(
        initial: ZfaConnectivityState.offline,
      );
      final transitions = <String>[];
      final stop = provider.onChange((previous, next) {
        transitions.add('${previous.name}->${next.name}');
      });
      addTearDown(stop);

      expect(provider.current, ZfaConnectivityState.offline);
      expect(provider.state.value, ZfaConnectivityState.offline);
      expect(provider.isOnline, isFalse);
      expect(provider.isMetered, isFalse);

      final online = provider.whenOnline;
      provider.update(ZfaConnectivityState.wifi);
      await online;

      expect(transitions, <String>['offline->wifi']);
      expect(provider.isOnline, isTrue);
      expect(provider.isMetered, isFalse);

      provider.update(ZfaConnectivityState.cellular);
      expect(provider.isMetered, isTrue);
      expect(transitions, hasLength(2));

      stop();
      provider.update(ZfaConnectivityState.offline);
      expect(transitions, hasLength(2));
    });

    test('whenOnline resolves immediately on a live link', () async {
      final provider = ZfaConnectivityProvider();

      await provider.whenOnline;

      expect(provider.isOnline, isTrue);
    });

    test('a repeated report notifies nobody', () {
      final provider = ZfaConnectivityProvider(
        initial: ZfaConnectivityState.wifi,
      );
      var calls = 0;
      provider.onChange((_, _) => calls++);

      provider.update(ZfaConnectivityState.wifi);

      expect(calls, 0);
    });
  });

  group('FeatureFlagProvider', () {
    test('fetch delegates to the snapshot transport', () async {
      final provider = FeatureFlagProvider(
        fetchSnapshot: () async =>
            const Ok<List<ZfaFeatureFlag>, AppFailure>(<ZfaFeatureFlag>[]),
        file: File('${Directory.systemTemp.path}/unused-flags.json'),
      );

      final result = await provider.fetch();

      expect(result.valueOrNull, isEmpty);
    });

    test('write then read round-trips flags and skips unreadable entries', () {
      final directory = Directory.systemTemp.createTempSync('zfa-flags-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/nested/flags.json');
      final provider = FeatureFlagProvider(
        fetchSnapshot: () async =>
            const Ok<List<ZfaFeatureFlag>, AppFailure>(<ZfaFeatureFlag>[]),
        file: file,
      );

      expect(provider.read(), isNull);

      const flags = <ZfaFeatureFlag>[
        ZfaFeatureFlag(key: 'a', boolValue: true),
        ZfaFeatureFlag(key: 'b', rolloutPercentage: 50),
      ];
      provider.write(flags);

      expect(File('${file.path}.tmp').existsSync(), isFalse);
      expect(provider.read(), flags);

      file.writeAsStringSync('[1, {"unknown": true}]');
      expect(provider.read(), isEmpty);

      file.writeAsStringSync('{}');
      expect(provider.read(), isNull);

      file.writeAsStringSync('not json');
      expect(provider.read(), isNull);
    });
  });

  group('FileFlightRecorderArchive', () {
    test('write then read round-trips oldest first and clear deletes', () {
      final directory = Directory.systemTemp.createTempSync('zfa-archive-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/nested/records.jsonl');
      final archive = FileFlightRecorderArchive(file: file);

      expect(archive.read(), isEmpty);

      archive.write(<ZfaFlightRecord>[_record(1), _record(2)]);

      expect(archive.read(), <ZfaFlightRecord>[_record(1), _record(2)]);
      expect(file.readAsLinesSync(), hasLength(2));

      archive.clear();

      expect(file.existsSync(), isFalse);
      expect(archive.read(), isEmpty);
    });

    test(
      'the byte cap keeps the newest records and never drops the newest',
      () {
        final directory = Directory.systemTemp.createTempSync('zfa-archive-');
        addTearDown(() => directory.deleteSync(recursive: true));
        final file = File('${directory.path}/records.jsonl');
        final archive = FileFlightRecorderArchive(file: file, maxBytes: 1);

        archive.write(<ZfaFlightRecord>[
          for (var sequence = 1; sequence <= 10; sequence++) _record(sequence),
        ]);

        final kept = archive.read();
        expect(kept, hasLength(1));
        expect(kept.single.sequence, 10);
      },
    );

    test('blank lines and lines that no longer decode are skipped', () {
      final directory = Directory.systemTemp.createTempSync('zfa-archive-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/records.jsonl');
      final archive = FileFlightRecorderArchive(file: file);

      file.writeAsStringSync(
        '\nnot json\n{"unknown": true}\n${jsonEncode(_record(7).toWire())}\n',
      );

      expect(archive.read(), <ZfaFlightRecord>[_record(7)]);
    });
  });

  group('ZfaFlightRecorderProvider', () {
    test('records context and exports bundles without overwriting', () {
      final directory = Directory.systemTemp.createTempSync('zfa-recorder-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final provider = ZfaFlightRecorderProvider(
        // Fixed time: both exports share one instant, so the second path can
        // only differ through the collision suffix, never through wall time.
        clock: _FixedClock(DateTime.fromMillisecondsSinceEpoch(0)),
        directory: Directory('${directory.path}/nested'),
        maxEntries: 8,
        maxBytes: 4096,
      );
      final recorder = provider.recorder;

      recorder.recordMarketContext(_market(countryCode: 'TR'));
      recorder.recordConnectivity(ZfaConnectivityState.wifi);
      recorder.recordStoreRevision('tasks', 'rev-1');

      final first = provider.exportBundle(
        appVersion: '1.0.0',
        bootId: 'boot-1',
      );
      final second = provider.exportBundle(appVersion: '1.0.0');

      expect(first.existsSync(), isTrue);
      expect(second.existsSync(), isTrue);
      expect(first.path, isNot(second.path));

      final bundle = zfaIncidentBundleFromTraceJson(first.readAsStringSync());
      final stamp = bundle.createdAt.millisecondsSinceEpoch;
      expect(first.path, endsWith('zfa-$stamp.zfa.trace.json'));
      expect(second.path, endsWith('zfa-$stamp-1.zfa.trace.json'));
      expect(bundle.appVersion, '1.0.0');
      expect(bundle.bootId, 'boot-1');
      expect(bundle.marketContext?.countryCode, 'TR');
      expect(bundle.connectivity, ZfaConnectivityState.wifi.name);
      expect(bundle.storeRevisions['tasks'], 'rev-1');

      final archive = File('${directory.path}/nested/zfa_flight_records.jsonl');
      expect(
        archive.existsSync(),
        isTrue,
        reason: 'an export flushes the archive mirror',
      );
      expect(
        archive.readAsLinesSync(),
        hasLength(3),
        reason: 'the archive mirror carries every recorded entry',
      );
    });
  });

  group('ZfaMarketContextProvider', () {
    test('exposes the market and re-targets bound services on update', () {
      final initial = _market();
      final flags = FeatureFlagService(market: initial);
      final gate = AppVersionGateService(market: initial);
      final recorder = ZfaFlightRecorder(
        clock: const ZfaSystemClock(),
        maxEntries: 8,
        maxBytes: 4096,
      );
      final provider = ZfaMarketContextProvider(
        initial,
        featureFlags: flags,
        versionGate: gate,
        flightRecorder: recorder,
      );

      expect(provider.current, initial);
      expect(provider.market.value, initial);
      expect(provider.languageTag, 'en');
      expect(provider.countryCode, 'US');
      expect(provider.currencyCode, 'USD');
      expect(provider.timeZoneId, 'America/New_York');
      expect(provider.isRtl, isFalse);

      final next = _market(
        languageTag: 'tr',
        countryCode: 'TR',
        currencyCode: 'TRY',
        timeZoneId: 'Europe/Istanbul',
        isRtl: true,
      );
      provider.update(next);

      expect(provider.current, next);
      expect(provider.isRtl, isTrue);
      expect(flags.market, next);
      expect(gate.market, next);
      expect(recorder.marketContext, next);
    });

    test('works without bound services', () {
      final provider = ZfaMarketContextProvider(_market());

      provider.update(_market(countryCode: 'DE'));

      expect(provider.countryCode, 'DE');
    });
  });
}
