import 'dart:io';

import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/device/device.dart';
import 'package:zuraffa/src/domain/services/device_info_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Platform and environment-backed [DeviceInfoService] provider (issue #2304).
///
/// [info] defaults to the platform environment with an `unknown` model (the
/// platform exposes no device-model source). [status] has no live source on
/// this seam: a default-constructed provider returns a typed
/// [AppFailure] (code `unsupported`) rather than a fixed value presented as
/// live. Pass an explicit [status] to supply connectivity/power readings.
final class PlatformEnvDeviceProvider implements DeviceInfoService {
  /// Creates a device info provider with optional [info] and [status] overrides.
  PlatformEnvDeviceProvider({DeviceInfo? info, DeviceStatus? status})
    : _info =
          info ??
          DeviceInfo(
            platform: Platform.operatingSystem,
            osVersion: Platform.operatingSystemVersion,
            model: 'unknown',
            appVersion: const String.fromEnvironment(
              'APP_VERSION',
              defaultValue: '1.0.0',
            ),
            locale: Platform.localeName,
          ),
      _status = status;

  final DeviceInfo _info;
  final DeviceStatus? _status;

  @override
  Future<Result<DeviceInfo, AppFailure>> info(ZfaContext ctx) async {
    try {
      return Result.success(await runGuardedAsync(ctx, () async => _info));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }

  @override
  Future<Result<DeviceStatus, AppFailure>> status(ZfaContext ctx) async {
    try {
      final status = _status;
      if (status == null) {
        return Result.failure(
          await runGuardedAsync(ctx, () async {
            throw AppFailure.unexpected(
              message: 'No live connectivity/power source is available',
              code: 'unsupported',
            );
          }),
        );
      }
      return Result.success(await runGuardedAsync(ctx, () async => status));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
