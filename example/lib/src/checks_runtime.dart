import 'dart:async';
import 'dart:io';

import 'package:zuraffa/zuraffa.dart';

import 'example_harness.dart';

int _triple(int input) => input * 3;

final class _FixedZfaClock implements ZfaClock {
  const _FixedZfaClock(this._instant);

  final DateTime _instant;

  @override
  DateTime get now => _instant;

  @override
  int get nowMillis => _instant.millisecondsSinceEpoch;

  @override
  Future<void> sleep(Duration by) async {}

  @override
  Timer createTimer(Duration by, void Function() callback) =>
      Timer(by, callback);
}

ZfaMarketContext _exampleMarket({
  String languageTag = 'en',
  String countryCode = 'US',
  String currencyCode = 'USD',
  String timeZoneId = 'UTC',
  bool isRtl = false,
}) => ZfaMarketContext(
  languageTag: languageTag,
  countryCode: countryCode,
  currencyCode: currencyCode,
  timeZoneId: timeZoneId,
  isRtl: isRtl,
);

ZfaFlightRecord _flightRecord(int seq) => ZfaFlightRecord(
  sequence: seq,
  kind: ZfaFlightRecordKind.boot,
  timestamp: DateTime.fromMillisecondsSinceEpoch(1700000000000 + seq),
  traceId: 'trace-$seq',
  name: 'example.boot.$seq',
  data: <String, Object?>{'seq': seq},
);

/// REQ-07: Runtime providers and isolate compute pool
/// (`AppVersionGateProvider`, `FeatureFlagProvider`,
/// `ZfaConnectivityProvider`, `ZfaMarketContextProvider`,
/// `IsolateComputePool`, `FileFlightRecorderArchive`,
/// `ZfaFlightRecorderProvider`).
Future<void> checkReq07RuntimeProviders() async {
  await withTempDir((dir) async {
    // 1. AppVersionGateProvider.
    final versionFile = File('${dir.path}/version_policy.json');
    const policy = ZfaAppVersionPolicy(
      minimumSupportedVersion: '1.0.0',
      latestVersion: '1.4.0',
    );
    final versionGate = AppVersionGateProvider(
      fetchPolicy: () async =>
          const Ok<ZfaAppVersionPolicy?, AppFailure>(policy),
      file: versionFile,
    );
    checkEquals(versionGate.read(), null, 'AppVersionGateProvider initial');
    checkEquals(
      (await versionGate.fetch()).valueOrNull?.latestVersion,
      '1.4.0',
      'AppVersionGateProvider fetch',
    );
    versionGate.write(policy);
    checkEquals(
      versionGate.read(),
      policy,
      'AppVersionGateProvider round-trip',
    );

    // 2. FeatureFlagProvider.
    final flagsFile = File('${dir.path}/flags.json');
    const flags = <ZfaFeatureFlag>[
      ZfaFeatureFlag(key: 'offline_sync', boolValue: true),
      ZfaFeatureFlag(key: 'canary_ui', rolloutPercentage: 25),
    ];
    final flagProvider = FeatureFlagProvider(
      fetchSnapshot: () async =>
          const Ok<List<ZfaFeatureFlag>, AppFailure>(flags),
      file: flagsFile,
    );
    checkEquals(flagProvider.read(), null, 'FeatureFlagProvider initial');
    checkEquals(
      (await flagProvider.fetch()).valueOrNull?.length,
      2,
      'FeatureFlagProvider fetch',
    );
    flagProvider.write(flags);
    checkListEquals(
      flagProvider.read() ?? const <ZfaFeatureFlag>[],
      flags,
      'FeatureFlagProvider round-trip',
    );

    // 3. ZfaConnectivityProvider.
    final connectivity = ZfaConnectivityProvider(
      initial: ZfaConnectivityState.offline,
    );
    final transitions = <String>[];
    final stopConnectivity = connectivity.onChange(
      (prev, next) => transitions.add('${prev.name}->${next.name}'),
    );
    final onlineFuture = connectivity.whenOnline;
    connectivity.update(ZfaConnectivityState.wifi);
    await onlineFuture;
    check(connectivity.isOnline, 'ZfaConnectivityProvider online');
    check(!connectivity.isMetered, 'ZfaConnectivityProvider wifi unmetered');
    connectivity.update(ZfaConnectivityState.cellular);
    check(connectivity.isMetered, 'ZfaConnectivityProvider cellular metered');
    stopConnectivity();
    checkEquals(
      transitions.join(','),
      'offline->wifi,wifi->cellular',
      'ZfaConnectivityProvider transitions',
    );

    // 4. FileFlightRecorderArchive + ZfaFlightRecorderProvider.
    final archiveFile = File('${dir.path}/archive.jsonl');
    final archive = FileFlightRecorderArchive(file: archiveFile);
    archive.write(<ZfaFlightRecord>[_flightRecord(1), _flightRecord(2)]);
    final archiveReload = FileFlightRecorderArchive(file: archiveFile);
    checkEquals(
      archiveReload.read().map((r) => r.sequence).toList().join(','),
      '1,2',
      'FileFlightRecorderArchive reload',
    );

    final recorderProvider = ZfaFlightRecorderProvider(
      clock: _FixedZfaClock(DateTime.fromMillisecondsSinceEpoch(1700000000000)),
      directory: Directory('${dir.path}/flight'),
    );

    // 5. ZfaMarketContextProvider fanning updates out to bound services.
    final initialMarket = _exampleMarket();
    final flagService = FeatureFlagService(market: initialMarket);
    final gateService = AppVersionGateService(market: initialMarket);
    final marketProvider = ZfaMarketContextProvider(
      initialMarket,
      featureFlags: flagService,
      versionGate: gateService,
      flightRecorder: recorderProvider.recorder,
    );
    final trMarket = _exampleMarket(
      languageTag: 'tr',
      countryCode: 'TR',
      currencyCode: 'TRY',
      timeZoneId: 'Europe/Istanbul',
    );
    marketProvider.update(trMarket);
    checkEquals(marketProvider.countryCode, 'TR', 'ZfaMarketContextProvider');
    checkEquals(flagService.market, trMarket, 'market fanout to featureFlags');
    checkEquals(gateService.market, trMarket, 'market fanout to versionGate');
    checkEquals(
      recorderProvider.recorder.marketContext,
      trMarket,
      'market fanout to flightRecorder',
    );

    final bundle1 = recorderProvider.exportBundle(
      appVersion: version,
      bootId: 'boot-example',
    );
    final bundle2 = recorderProvider.exportBundle(
      appVersion: version,
      bootId: 'boot-example',
    );
    check(bundle1.existsSync(), 'flight bundle 1 exists');
    check(bundle2.existsSync(), 'flight bundle 2 exists');
    check(bundle1.path != bundle2.path, 'flight bundles do not overwrite');

    // 6. IsolateComputePool.
    final pool = IsolateComputePool(maxConcurrency: 2);
    final computeResult = await pool.run<int, int>(14, _triple);
    checkEquals(computeResult.valueOrNull, 42, 'IsolateComputePool run');
    await pool.close();
    final afterClose = await pool.run<int, int>(1, _triple);
    check(afterClose.isErr, 'IsolateComputePool run after close must Err');
  });
}
