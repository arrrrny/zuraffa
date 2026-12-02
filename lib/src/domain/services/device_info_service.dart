import 'package:zuraffa/src/device/device.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

/// Pure-Dart behavioral contract for device and environment inspection.
abstract interface class DeviceInfoService {
  /// Returns static device and environment metadata.
  Future<Result<DeviceInfo, AppFailure>> info(ZfaContext ctx);

  /// Returns live connectivity and power status.
  Future<Result<DeviceStatus, AppFailure>> status(ZfaContext ctx);
}
