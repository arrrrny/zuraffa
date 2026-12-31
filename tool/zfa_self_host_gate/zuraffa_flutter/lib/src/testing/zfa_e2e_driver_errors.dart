part of 'zfa_e2e_driver.dart';

/// A wait that did not settle, carrying the live state that explains
/// it.
///
/// Every wait in this API throws this instead of a bare
/// `TimeoutException`: [route], [visibleContractIds] and
/// [pendingTasks] are exactly what a failing E2E test needs to tell
/// "the app is on the wrong screen" from "the app is still busy".
final class ZfaE2eTimeout implements Exception {
  const ZfaE2eTimeout({
    required this.operation,
    required this.timeout,
    this.route,
    this.visibleContractIds = const <String>[],
    this.pendingTasks = const <String>[],
    this.detail,
  });

  /// What was being waited on, e.g. `ui.waitFor(zfa.button.save)`.
  final String operation;

  /// How long it was given.
  final Duration timeout;

  /// The app's current route, when the probe answered one.
  final String? route;

  /// Every visible contract id at the moment of the failure.
  final List<String> visibleContractIds;

  /// The durable tasks still incomplete at the moment of the
  /// failure.
  final List<String> pendingTasks;

  /// Anything else the failing operation knows.
  final String? detail;

  @override
  String toString() {
    final lines = <String>[
      'ZfaE2eTimeout: $operation did not settle within '
          '${timeout.inMilliseconds}ms',
      '  route: ${route ?? '<unknown>'}',
      '  visible contractIds: '
          '${visibleContractIds.isEmpty ? '<none>' : visibleContractIds.join(', ')}',
      '  pending tasks: '
          '${pendingTasks.isEmpty ? '<none>' : pendingTasks.join(', ')}',
      if (detail != null) '  detail: $detail',
    ];
    return lines.join('\n');
  }
}

/// An `ext.zuraffa.*` answer that does not carry its shape.
final class ZfaE2eProtocolError implements Exception {
  const ZfaE2eProtocolError(this.operation, this.answer, {this.detail});

  /// The extension that answered.
  final String operation;

  /// The answer received.
  final Map<String, Object?> answer;

  /// What shape was expected.
  final String? detail;

  @override
  String toString() {
    return 'ZfaE2eProtocolError: $operation answered $answer'
        '${detail == null ? '' : ' ($detail)'}';
  }
}

/// The app under test does not expose the requested operation.
final class ZfaE2eUnavailable implements Exception {
  const ZfaE2eUnavailable(this.operation, this.fixHint);

  /// The probe that is not wired.
  final String operation;

  /// How to wire it.
  final String fixHint;

  @override
  String toString() {
    return 'ZfaE2eUnavailable: $operation is not wired ($fixHint)';
  }
}

/// The app's own structured rejection of one request.
final class ZfaE2eFailure implements Exception {
  const ZfaE2eFailure(this.operation, this.failure);

  /// The extension that rejected.
  final String operation;

  /// The `AppFailure` wire the app answered.
  final Map<String, Object?> failure;

  /// The app's stable failure code, e.g. `xray.task.timeout`.
  String? get code {
    final value = failure['code'];
    return value is String ? value : null;
  }

  /// The app's human-readable message.
  String? get message {
    final value = failure['message'];
    return value is String ? value : null;
  }

  @override
  String toString() {
    return 'ZfaE2eFailure($operation): ${code ?? 'unknown'} '
        '${message ?? failure}';
  }
}
