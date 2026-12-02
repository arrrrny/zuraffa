import 'dart:io';

import 'package:zuraffa/src/data/providers/provider_context_guard.dart';
import 'package:zuraffa/src/device/device.dart';
import 'package:zuraffa/src/domain/services/device_info_service.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Platform and environment-backed [DeviceInfoService] provider (issue #2304).
final class PlatformEnvDeviceProvider implements DeviceInfoService {
  /// Creates a device info provider with optional [info] and [status] overrides.
  PlatformEnvDeviceProvider({DeviceInfo? info, DeviceStatus? status})
    : _info =
          info ??
          DeviceInfo(
            platform: Platform.operatingSystem,
            osVersion: Platform.operatingSystemVersion,
            model: Platform.localHostname,
            appVersion: const String.fromEnvironment(
              'APP_VERSION',
              defaultValue: '1.0.0',
            ),
            locale: Platform.localeName,
          ),
      _status =
          status ?? const DeviceStatus(connectivity: ConnectivityState.unknown);

  final DeviceInfo _info;
  final DeviceStatus _status;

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
      return Result.success(await runGuardedAsync(ctx, () async => _status));
    } on AppFailure catch (failure) {
      return Result.failure(failure);
    }
  }
}
