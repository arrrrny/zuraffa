// Issue #2304 — standard behavioral Service -> Provider adapters.
//
// Pins the 7 pure-Dart domain service contracts under
// `lib/src/domain/services/` and the 9 concrete driver providers under
// `lib/src/data/providers/`:
//   1. ClockService -> SystemClockProvider, VirtualClockProvider
//   2. RandomIdService -> UuidV7Provider, DeterministicIdProvider
//   3. CryptoHashService -> Sha256CryptoProvider
//   4. I18nService -> MapI18nProvider
//   5. ClipboardService -> MemoryClipboardProvider
//   6. DeviceInfoService -> PlatformEnvDeviceProvider
//   7. SessionService -> StoreSessionProvider
//
// Every provider enforces cooperative `ctx.cancellation.isCancelled` and
// `ctx.deadline.isExpired` checks and maps platform/system exceptions into
// typed `AppFailure` variants (`CancelledFailure`, `TimeoutFailure`,
// `PolicyDeniedFailure`, `UnexpectedFailure`).
library;

import 'dart:async';

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart' hide ClipboardService, I18nService;
import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/data/providers/virtual_clock_provider.dart';
import 'package:zuraffa/src/domain/services/clipboard_service.dart';
import 'package:zuraffa/src/domain/services/i18n_service.dart';
import 'package:zuraffa/src/testing/zfa_proof_harness.dart'
    hide VirtualClockProvider;

ZfaContext _cancelledCtx([String? reason]) =>
    ZfaContext.root(cancellation: CancellationToken()..cancel(reason));

ZfaContext _expiredDeadlineCtx() => ZfaContext.root(
  deadline: Deadline(DateTime.now().subtract(const Duration(seconds: 5))),
);

ZfaContext _liveDeadlineCtx() =>
    ZfaContext.root(deadline: Deadline.after(const Duration(minutes: 5)));

class _ThrowingPersistence implements SessionPersistence {
  _ThrowingPersistence(this.error);

  final Object error;

  @override
  Future<Map<String, dynamic>?> load() async => throw error;

  @override
  Future<void> save(Map<String, dynamic> envelope) async => throw error;
}

void main() {
  group('ZfaCapabilityDescriptor metadata (2304)', () {
    test('describes all 9 standard capability drivers deterministically', () {
      const descriptors = <ZfaCapabilityDescriptor>[
        ZfaCapabilityDescriptor(
          name: 'clock.system',
          serviceType: ClockService,
          providerType: SystemClockProvider,
          driver: 'system',
        ),
        ZfaCapabilityDescriptor(
          name: 'clock.virtual',
          serviceType: ClockService,
          providerType: VirtualClockProvider,
          driver: 'virtual',
        ),
        ZfaCapabilityDescriptor(
          name: 'random_id.uuid_v7',
          serviceType: RandomIdService,
          providerType: UuidV7Provider,
          driver: 'uuid_v7',
        ),
        ZfaCapabilityDescriptor(
          name: 'random_id.deterministic',
          serviceType: RandomIdService,
          providerType: DeterministicIdProvider,
          driver: 'deterministic',
        ),
        ZfaCapabilityDescriptor(
          name: 'crypto_hash.sha256',
          serviceType: CryptoHashService,
          providerType: Sha256CryptoProvider,
          driver: 'sha256',
        ),
        ZfaCapabilityDescriptor(
          name: 'i18n.map',
          serviceType: I18nService,
          providerType: MapI18nProvider,
          driver: 'map',
        ),
        ZfaCapabilityDescriptor(
          name: 'clipboard.memory',
          serviceType: ClipboardService,
          providerType: MemoryClipboardProvider,
          driver: 'memory',
        ),
        ZfaCapabilityDescriptor(
          name: 'device_info.platform_env',
          serviceType: DeviceInfoService,
          providerType: PlatformEnvDeviceProvider,
          driver: 'platform_env',
        ),
        ZfaCapabilityDescriptor(
          name: 'session.store',
          serviceType: SessionService,
          providerType: StoreSessionProvider,
          driver: 'store',
        ),
      ];
      expect(descriptors, hasLength(9));
      expect(descriptors.map((d) => d.name).toSet(), hasLength(9));
      expect(
        descriptors.first,
        const ZfaCapabilityDescriptor(
          name: 'clock.system',
          serviceType: ClockService,
          providerType: SystemClockProvider,
          driver: 'system',
        ),
      );
      expect(descriptors.first.toString(), contains('clock.system'));
    });
  });

  group('provider_context_guard cooperative checks & error mapping (2304)', () {
    test('sync guard passes through success value', () {
      final ctx = ZfaContext.root();
      expect(runGuarded(ctx, () => 42), 42);
    });

    test('sync guard rejects cancelled context with and without reason', () {
      expect(
        () => runGuarded<int>(_cancelledCtx('user-stop'), () => 1),
        throwsA(
          isA<CancelledFailure>()
              .having((f) => f.message, 'message', 'user-stop')
              .having((f) => f.code, 'code', 'CANCELLED'),
        ),
      );

      expect(
        () => runGuarded<int>(_cancelledCtx(), () => 1),
        throwsA(
          isA<CancelledFailure>().having(
            (f) => f.message,
            'message',
            'Operation cancelled',
          ),
        ),
      );
    });

    test('sync guard rejects expired deadline and allows live deadline', () {
      expect(runGuarded<int>(_liveDeadlineCtx(), () => 7), 7);
      expect(
        () => runGuarded<int>(_expiredDeadlineCtx(), () => 7),
        throwsA(
          isA<TimeoutFailure>()
              .having((f) => f.timeout?.isNegative, 'neg', isFalse)
              .having((f) => f.code, 'code', 'TIMEOUT'),
        ),
      );
    });

    test(
      'sync guard maps thrown exceptions into typed AppFailure variants',
      () {
        final ctx = ZfaContext.root();
        expect(
          () => runGuarded<int>(
            ctx,
            () => throw AppFailure.policyDenied(message: 'no-access'),
          ),
          throwsA(
            isA<PolicyDeniedFailure>().having(
              (f) => f.message,
              'message',
              'no-access',
            ),
          ),
        );
        expect(
          () => runGuarded<int>(
            ctx,
            () => throw const CancellationTokenException('ct-reason'),
          ),
          throwsA(
            isA<CancelledFailure>().having(
              (f) => f.message,
              'message',
              'ct-reason',
            ),
          ),
        );
        expect(
          () => runGuarded<int>(
            ctx,
            () => throw const CancellationTokenException(),
          ),
          throwsA(
            isA<CancelledFailure>().having(
              (f) => f.message,
              'message',
              'Operation cancelled',
            ),
          ),
        );
        expect(
          () => runGuarded<int>(ctx, () => throw TimeoutException('slow-sync')),
          throwsA(
            isA<TimeoutFailure>().having(
              (f) => f.message,
              'message',
              'slow-sync',
            ),
          ),
        );
        expect(
          () => runGuarded<int>(ctx, () => throw TimeoutException(null)),
          throwsA(
            isA<TimeoutFailure>().having(
              (f) => f.message,
              'message',
              'Operation timed out',
            ),
          ),
        );
        expect(
          () => runGuarded<int>(ctx, () => throw StateError('boom-sync')),
          throwsA(
            isA<UnexpectedFailure>().having(
              (f) => f.cause,
              'cause',
              contains('boom-sync'),
            ),
          ),
        );
        expect(
          () => runGuarded<int>(ctx, () => throw StateError('forbidden-sync')),
          throwsA(isA<PolicyDeniedFailure>()),
        );
      },
    );

    test('async guard passes through success value', () async {
      final ctx = ZfaContext.root();
      expect(await runGuardedAsync(ctx, () async => 99), 99);
    });

    test(
      'async guard rejects cancelled context with and without reason',
      () async {
        await expectLater(
          runGuardedAsync<int>(_cancelledCtx('async-stop'), () async => 1),
          throwsA(
            isA<CancelledFailure>().having(
              (f) => f.message,
              'message',
              'async-stop',
            ),
          ),
        );
        await expectLater(
          runGuardedAsync<int>(_cancelledCtx(), () async => 1),
          throwsA(
            isA<CancelledFailure>().having(
              (f) => f.message,
              'message',
              'Operation cancelled',
            ),
          ),
        );
      },
    );

    test(
      'async guard rejects expired deadline and allows live deadline',
      () async {
        expect(
          await runGuardedAsync<int>(_liveDeadlineCtx(), () async => 8),
          8,
        );
        await expectLater(
          runGuardedAsync<int>(_expiredDeadlineCtx(), () async => 8),
          throwsA(
            isA<TimeoutFailure>().having((f) => f.code, 'code', 'TIMEOUT'),
          ),
        );
      },
    );

    test(
      'async guard maps thrown exceptions into typed AppFailure variants',
      () async {
        final ctx = ZfaContext.root();
        await expectLater(
          runGuardedAsync<int>(
            ctx,
            () async => throw AppFailure.policyDenied(message: 'no-async'),
          ),
          throwsA(
            isA<PolicyDeniedFailure>().having(
              (f) => f.message,
              'message',
              'no-async',
            ),
          ),
        );
        await expectLater(
          runGuardedAsync<int>(
            ctx,
            () async => throw const CancellationTokenException('ct-async'),
          ),
          throwsA(
            isA<CancelledFailure>().having(
              (f) => f.message,
              'message',
              'ct-async',
            ),
          ),
        );
        await expectLater(
          runGuardedAsync<int>(
            ctx,
            () async => throw const CancellationTokenException(),
          ),
          throwsA(
            isA<CancelledFailure>().having(
              (f) => f.message,
              'message',
              'Operation cancelled',
            ),
          ),
        );
        await expectLater(
          runGuardedAsync<int>(
            ctx,
            () async => throw TimeoutException('slow-async'),
          ),
          throwsA(
            isA<TimeoutFailure>().having(
              (f) => f.message,
              'message',
              'slow-async',
            ),
          ),
        );
        await expectLater(
          runGuardedAsync<int>(ctx, () async => throw TimeoutException(null)),
          throwsA(
            isA<TimeoutFailure>().having(
              (f) => f.message,
              'message',
              'Operation timed out',
            ),
          ),
        );
        await expectLater(
          runGuardedAsync<int>(ctx, () async => throw StateError('boom-async')),
          throwsA(
            isA<UnexpectedFailure>().having(
              (f) => f.cause,
              'cause',
              contains('boom-async'),
            ),
          ),
        );
        await expectLater(
          runGuardedAsync<int>(
            ctx,
            () async => throw StateError('denied-async'),
          ),
          throwsA(
            isA<UnexpectedFailure>().having(
              (f) => f.cause,
              'cause',
              contains('denied-async'),
            ),
          ),
        );
      },
    );
  });

  group('ClockService providers — normal, cancellation, error (2304)', () {
    test(
      'SystemClockProvider returns wall-clock time and elapsed duration',
      () {
        final fixed = DateTime.utc(2026, 5, 1, 12, 0, 0);
        var current = fixed;
        var elapsed = Duration.zero;
        final provider = SystemClockProvider(
          nowSource: () => current,
          elapsedSource: () => elapsed,
        );
        final ctx = ZfaContext.root();

        // now/nowMs read the wall clock.
        final startRes = provider.now(ctx);
        expect(startRes.isSuccess, isTrue);
        expect(startRes.getOrNull(), fixed);

        current = fixed.add(const Duration(seconds: 3));

        final nowRes = provider.now(ctx);
        expect(nowRes.isSuccess, isTrue);
        expect(nowRes.getOrNull(), fixed.add(const Duration(seconds: 3)));

        final nowMsRes = provider.nowMs(ctx);
        expect(
          nowMsRes.getOrNull(),
          fixed.add(const Duration(seconds: 3)).millisecondsSinceEpoch,
        );

        // elapsed reads the monotonic source, independent of the wall clock.
        elapsed = const Duration(seconds: 3);
        final elapsedRes = provider.elapsed(ctx);
        expect(elapsedRes.getOrNull(), const Duration(seconds: 3));

        // A backward wall-clock move cannot make elapsed negative.
        current = fixed.subtract(const Duration(seconds: 30));
        expect(provider.elapsed(ctx).getOrNull(), const Duration(seconds: 3));

        final defaultProvider = SystemClockProvider();
        expect(defaultProvider.now(ctx).getOrNull(), isNotNull);
        expect(
          defaultProvider.elapsed(ctx).getOrNull()?.inMicroseconds,
          greaterThanOrEqualTo(0),
        );
      },
    );

    test(
      'SystemClockProvider maps cancellation, deadline, and source errors',
      () {
        final provider = SystemClockProvider(nowSource: () => DateTime.now());
        expect(
          provider.now(_cancelledCtx()).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
        expect(
          provider.nowMs(_expiredDeadlineCtx()).getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
        expect(
          provider.elapsed(_cancelledCtx()).getFailureOrNull(),
          isA<CancelledFailure>(),
        );

        final denied = SystemClockProvider(
          nowSource: () => throw StateError('forbidden-clock'),
          elapsedSource: () => throw StateError('forbidden-clock'),
        );
        expect(
          denied.now(ZfaContext.root()).getFailureOrNull(),
          isA<PolicyDeniedFailure>(),
        );
        expect(
          denied.nowMs(ZfaContext.root()).getFailureOrNull(),
          isA<PolicyDeniedFailure>(),
        );
        expect(
          denied.elapsed(ZfaContext.root()).getFailureOrNull(),
          isA<PolicyDeniedFailure>(),
        );

        final timedOut = SystemClockProvider(
          nowSource: () => throw TimeoutException('clock-timeout'),
          elapsedSource: () => throw TimeoutException('clock-timeout'),
        );
        expect(
          timedOut.now(ZfaContext.root()).getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
        expect(
          timedOut.elapsed(ZfaContext.root()).getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
      },
    );

    test('VirtualClockProvider advances deterministically and guards ctx', () {
      final defaultClock = VirtualClockProvider();
      final seededA = VirtualClockProvider(42);
      final seededB = VirtualClockProvider(42);
      final atEpoch = VirtualClockProvider.atEpoch(0);
      final ctx = ZfaContext.root();

      expect(defaultClock.now(ctx).getOrNull(), isNotNull);
      expect(defaultClock.now(ctx).getOrNull()?.isUtc, isTrue);
      expect(atEpoch.nowMs(ctx).getOrNull(), 0);
      expect(atEpoch.elapsed(ctx).getOrNull(), Duration.zero);

      expect(seededA.now(ctx).getOrNull(), seededB.now(ctx).getOrNull());
      seededA.advance(const Duration(milliseconds: 250));
      expect(
        seededA.elapsed(ctx).getOrNull(),
        const Duration(milliseconds: 250),
      );
      final seededBMs = seededB.nowMs(ctx).getOrNull()!;
      expect(seededA.nowMs(ctx).getOrNull(), seededBMs + 250);

      expect(
        defaultClock.now(_cancelledCtx()).getFailureOrNull(),
        isA<CancelledFailure>(),
      );
      expect(
        defaultClock.nowMs(_expiredDeadlineCtx()).getFailureOrNull(),
        isA<TimeoutFailure>(),
      );
      expect(
        defaultClock.elapsed(_cancelledCtx()).getFailureOrNull(),
        isA<CancelledFailure>(),
      );
    });
  });

  group('RandomIdService providers — normal, cancellation, error (2304)', () {
    test(
      'UuidV7Provider generates valid unique v7 UUIDs with optional prefix',
      () {
        final provider = UuidV7Provider();
        final ctx = ZfaContext.root();

        final id1 = provider.generate(ctx).getOrNull()!;
        final id2 = provider.generate(ctx).getOrNull()!;
        expect(id1, hasLength(36));
        expect(id1, isNot(id2));
        expect(id1[14], '7');
        expect(['8', '9', 'a', 'b'], contains(id1[19]));

        final emptyPrefix = provider.generateWithPrefix('', ctx).getOrNull()!;
        expect(emptyPrefix, hasLength(36));
        final prefixed = provider.generateWithPrefix('req', ctx).getOrNull()!;
        expect(prefixed, startsWith('req-'));
        expect(prefixed, hasLength(40));

        expect(
          provider.generate(_cancelledCtx()).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
        expect(
          provider
              .generateWithPrefix('req', _expiredDeadlineCtx())
              .getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
      },
    );

    test(
      'DeterministicIdProvider yields seed-deterministic sequence with optional prefix',
      () {
        final defaultProvider = DeterministicIdProvider();
        final seeded = DeterministicIdProvider(seed: 7, initialCounter: 10);
        final ctx = ZfaContext.root();

        expect(defaultProvider.generate(ctx).getOrNull(), 'id-0-0');
        expect(defaultProvider.generate(ctx).getOrNull(), 'id-0-1');
        expect(seeded.generate(ctx).getOrNull(), 'id-7-10');
        expect(seeded.generateWithPrefix('', ctx).getOrNull(), 'id-7-11');
        expect(seeded.generateWithPrefix('job', ctx).getOrNull(), 'job-7-12');

        expect(
          defaultProvider.generate(_cancelledCtx()).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
        expect(
          defaultProvider
              .generateWithPrefix('job', _expiredDeadlineCtx())
              .getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
      },
    );
  });

  group('CryptoHashService provider — normal, cancellation, error (2304)', () {
    test('Sha256CryptoProvider computes hex and base64 SHA-256 digests', () {
      final provider = Sha256CryptoProvider();
      final ctx = ZfaContext.root();

      final emptyHex = provider.sha256Hex('', ctx).getOrNull()!;
      expect(
        emptyHex,
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );

      final helloHex = provider.sha256Hex('hello', ctx).getOrNull()!;
      expect(
        helloHex,
        '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
      );

      final helloB64 = provider.sha256Base64('hello', ctx).getOrNull()!;
      expect(helloB64, 'LPJNul+wow4m6DsqxbninhsWHlwfp0JecwQzYpOLmCQ=');

      expect(
        provider.sha256Hex('x', _cancelledCtx()).getFailureOrNull(),
        isA<CancelledFailure>(),
      );
      expect(
        provider.sha256Base64('x', _expiredDeadlineCtx()).getFailureOrNull(),
        isA<TimeoutFailure>(),
      );
    });
  });

  group('I18nService provider — normal, cancellation, error (2304)', () {
    test(
      'MapI18nProvider translates, pluralizes, switches locale, and guards ctx',
      () async {
        final table = <String, Map<String, String>>{
          'en': {
            'app.title': 'Zuraffa',
            'welcome.title': 'Hello {name}!',
            'cart.items.one': '{count} item',
            'cart.items.other': '{count} items',
          },
          'en_US': {'welcome.title': 'Howdy {name}!'},
          'tr': {
            'app.title': 'Zuraffa TR',
            'cart.items.one': '{count} urun',
            'cart.items.other': '{count} urun',
          },
        };

        final defaultProvider = MapI18nProvider();
        final provider = MapI18nProvider(
          table: table,
          initialLocale: const AppLocale('en', 'US'),
        );
        final trProvider = MapI18nProvider(
          table: table,
          initialLocale: const AppLocale('tr'),
        );
        final ctx = ZfaContext.root();

        expect(defaultProvider.locale(ctx).getOrNull(), const AppLocale('en'));
        expect(
          defaultProvider.translate('missing.key', ctx).getOrNull(),
          'missing.key',
        );

        expect(provider.locale(ctx).getOrNull(), const AppLocale('en', 'US'));
        expect(
          provider
              .translate('welcome.title', ctx, params: {'name': 'Ada'})
              .getOrNull(),
          'Howdy Ada!',
        );
        expect(
          provider.translate('cart.items', ctx, pluralCount: 1).getOrNull(),
          '1 item',
        );
        expect(
          provider.translate('cart.items', ctx, pluralCount: 5).getOrNull(),
          '5 items',
        );
        expect(provider.translate('cart.items', ctx).getOrNull(), 'cart.items');

        // Fallback to English table when key missing in 'tr'
        expect(
          trProvider.translate('welcome.title', ctx).getOrNull(),
          'Hello {name}!',
        );

        final setRes = await provider.setLocale(const AppLocale('tr'), ctx);
        expect(setRes.isSuccess, isTrue);
        expect(provider.locale(ctx).getOrNull(), const AppLocale('tr'));
        expect(
          provider.translate('cart.items', ctx, pluralCount: 2).getOrNull(),
          '2 urun',
        );

        expect(
          provider.locale(_cancelledCtx()).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
        expect(
          (await provider.setLocale(
            const AppLocale('en'),
            _expiredDeadlineCtx(),
          )).getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
        expect(
          provider.translate('app.title', _cancelledCtx()).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
      },
    );
  });

  group('ClipboardService provider — normal, cancellation, error (2304)', () {
    test(
      'MemoryClipboardProvider copies, pastes, clears, and guards ctx',
      () async {
        final provider = MemoryClipboardProvider();
        final ctx = ZfaContext.root();

        expect((await provider.paste(ctx)).getOrNull(), isNull);
        expect((await provider.copy('secret', ctx)).isSuccess, isTrue);
        expect((await provider.paste(ctx)).getOrNull(), 'secret');
        expect((await provider.clear(ctx)).isSuccess, isTrue);
        expect((await provider.paste(ctx)).getOrNull(), isNull);

        expect(
          (await provider.copy('x', _cancelledCtx())).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
        expect(
          (await provider.paste(_expiredDeadlineCtx())).getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
        expect(
          (await provider.clear(_cancelledCtx())).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
      },
    );
  });

  group('DeviceInfoService provider — normal, cancellation, error (2304)', () {
    test(
      'PlatformEnvDeviceProvider reads platform env info and guards ctx',
      () async {
        final defaultProvider = PlatformEnvDeviceProvider();
        final customInfo = const DeviceInfo(
          platform: 'linux',
          osVersion: '6.1',
          model: 'vm',
          appVersion: '2.0.0',
          locale: 'en_US',
        );
        final customStatus = const DeviceStatus(
          connectivity: ConnectivityState.wifi,
          metered: false,
          batteryLevel: 0.9,
          battery: BatteryState.charging,
        );
        final customProvider = PlatformEnvDeviceProvider(
          info: customInfo,
          status: customStatus,
        );
        final ctx = ZfaContext.root();

        final defaultInfo = (await defaultProvider.info(ctx)).getOrNull()!;
        expect(defaultInfo.platform, isNotEmpty);
        // No live connectivity/power source: status is a typed failure, not a
        // fixed value presented as live.
        final defaultStatus = (await defaultProvider.status(
          ctx,
        )).getFailureOrNull();
        expect(defaultStatus, isA<UnexpectedFailure>());
        expect((defaultStatus! as UnexpectedFailure).code, 'unsupported');

        expect((await customProvider.info(ctx)).getOrNull(), customInfo);
        expect((await customProvider.status(ctx)).getOrNull(), customStatus);

        expect(
          (await customProvider.info(_cancelledCtx())).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
        expect(
          (await customProvider.status(
            _expiredDeadlineCtx(),
          )).getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
        // The default (no-source) status still honors cancellation/deadline.
        expect(
          (await defaultProvider.status(_cancelledCtx())).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
      },
    );
  });

  group('SessionService provider — normal, cancellation, error (2304)', () {
    test(
      'StoreSessionProvider persists, retrieves, clears sessions, and guards ctx',
      () async {
        final persistence = InMemorySessionPersistence();
        final provider = StoreSessionProvider(persistence: persistence);
        final noPersistProvider = StoreSessionProvider(persistence: null);
        final failingProvider = StoreSessionProvider(
          persistence: _ThrowingPersistence(StateError('store-boom')),
        );
        final ctx = ZfaContext.root();

        // Normal create + get + clear with persistence
        final createRes = await provider.create(
          'anonymous',
          'k1',
          {'role': 'guest'},
          ctx,
          id: 'sess-1',
        );
        expect(createRes.isSuccess, isTrue);
        expect(createRes.getOrNull()?.key, 'k1');
        expect(persistence.stored, isNotNull);

        // Restore from persistence on get when container is fresh
        final restoredProvider = StoreSessionProvider(persistence: persistence);
        final getRes = await restoredProvider.get('anonymous', 'k1', ctx);
        expect(getRes.isSuccess, isTrue);
        expect(getRes.getOrNull()?.id, 'sess-1');
        expect(
          (await restoredProvider.get('anonymous', 'missing', ctx)).getOrNull(),
          isNull,
        );

        final clearRes = await restoredProvider.clear('anonymous', 'k1', ctx);
        expect(clearRes.getOrNull(), isTrue);
        expect(
          (await restoredProvider.clear('anonymous', 'k1', ctx)).getOrNull(),
          isFalse,
        );

        // No-persistence branch: `persistence: null` truly skips persistence
        // (no in-memory default), so create/get operate on the live container
        // only and nothing is written to a backend.
        expect(
          (await noPersistProvider.create(
            'anonymous',
            'k2',
            {},
            ctx,
            scope: 'sc1',
          )).isSuccess,
          isTrue,
        );
        expect(
          (await noPersistProvider.get(
            'anonymous',
            'k2',
            ctx,
            scope: 'sc1',
          )).getOrNull()?.key,
          'k2',
        );

        // Unknown preset maps to PolicyDeniedFailure
        final unknownRes = await provider.create(
          'does_not_exist',
          'k3',
          {},
          ctx,
        );
        expect(unknownRes.getFailureOrNull(), isA<PolicyDeniedFailure>());
        expect(
          (unknownRes.getFailureOrNull()! as PolicyDeniedFailure).code,
          'unknown_preset',
        );

        // Throwing persistence maps to PolicyDeniedFailure / UnexpectedFailure
        final deniedRes = await failingProvider.create(
          'anonymous',
          'k4',
          {},
          ctx,
        );
        expect(deniedRes.getFailureOrNull(), isA<UnexpectedFailure>());
        final deniedGet = await failingProvider.get('anonymous', 'k1', ctx);
        expect(deniedGet.getFailureOrNull(), isA<UnexpectedFailure>());
        final deniedClear = await failingProvider.clear('anonymous', 'k1', ctx);
        expect(deniedClear.getFailureOrNull(), isA<UnexpectedFailure>());

        // Cancellation & deadline checks
        expect(
          (await provider.create(
            'anonymous',
            'k5',
            {},
            _cancelledCtx(),
          )).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
        expect(
          (await provider.get(
            'anonymous',
            'k1',
            _expiredDeadlineCtx(),
          )).getFailureOrNull(),
          isA<TimeoutFailure>(),
        );
        expect(
          (await provider.clear(
            'anonymous',
            'k1',
            _cancelledCtx(),
          )).getFailureOrNull(),
          isA<CancelledFailure>(),
        );
      },
    );

    test(
      'StoreSessionProvider works with ZfaProofHarness store context',
      () async {
        final harness = ZfaProofHarness(seed: 3);
        final provider = StoreSessionProvider();
        final res = await provider.create('authToken', 'tok-1', {
          'token': 'abc',
        }, harness.context);
        expect(res.isSuccess, isTrue);
        expect(res.getOrNull()?.payload['token'], 'abc');
      },
    );
  });
}
