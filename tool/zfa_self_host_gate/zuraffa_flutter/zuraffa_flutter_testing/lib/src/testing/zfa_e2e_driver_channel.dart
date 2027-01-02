part of 'zfa_e2e_driver.dart';

/// A [ZfaE2eDriver] whose app-side operations travel through [call].
///
/// The widget backend answers [call] from in-process probes; the
/// VM-service backend answers it from the live `ext.zuraffa.*`
/// extensions. Everything above that one primitive is shared, so
/// both backends speak the same protocol by construction.
abstract base class ZfaE2eChannelDriver implements ZfaE2eDriver {
  ZfaE2eChannelDriver();

  ZfaE2eUi? _ui;

  /// One app-side request: [extension] is the `ext.zuraffa.`
  /// suffix (`describe`, `store.seed`, `ui.act`, …) and [request]
  /// its JSON body.
  Future<Map<String, Object?>> call(
    String extension, [
    Map<String, Object?> request = const <String, Object?>{},
  ]);
  @override
  ZfaE2eUi get ui {
    return _ui ??= ZfaE2eExtensionUi(this);
  }

  @override
  Future<Map<String, Object?>> describe() {
    return call('describe');
  }

  @override
  Future<int> seedStore<T>(
    ZfaE2eStore<T> descriptor,
    Iterable<T> entities,
  ) async {
    final records = <Map<String, Object?>>[
      for (final entity in entities) descriptor.encode(entity),
    ];
    final answer = _success(
      'store.seed',
      await call('store.seed', <String, Object?>{
        'store': descriptor.name,
        'records': records,
      }),
    );
    final seeded = answer['seeded'];
    if (seeded is! int) {
      throw ZfaE2eProtocolError(
        'store.seed',
        answer,
        detail: 'expected an int "seeded"',
      );
    }
    return seeded;
  }

  @override
  Future<List<T>> queryStore<T>(
    ZfaE2eStore<T> descriptor, {
    List<Map<String, Object?>> where = const <Map<String, Object?>>[],
    List<Map<String, Object?>> orderBy = const <Map<String, Object?>>[],
    int? limit,
    int? offset,
  }) async {
    final answer = _success(
      'query',
      await call('query', <String, Object?>{
        'store': descriptor.name,
        if (where.isNotEmpty) 'where': where,
        if (orderBy.isNotEmpty) 'orderBy': orderBy,
        'limit': ?limit,
        'offset': ?offset,
      }),
    );
    final records = answer['records'];
    if (records is! List<Object?>) {
      throw ZfaE2eProtocolError(
        'query',
        answer,
        detail: 'expected a "records" list',
      );
    }
    final decoded = <T>[];
    for (final record in records) {
      if (record is! Map<String, Object?>) {
        throw ZfaE2eProtocolError(
          'query',
          answer,
          detail: 'a record is not an object',
        );
      }
      final value = record['value'];
      if (value is! Map<String, Object?>) {
        throw ZfaE2eProtocolError(
          'query',
          answer,
          detail: 'a record carries no "value" object',
        );
      }
      decoded.add(descriptor.decode(value));
    }
    return decoded;
  }

  @override
  Future<Map<String, Object?>> dispatch(
    Object intent, {
    Map<String, Object?> arguments = const <String, Object?>{},
  }) async {
    final Map<String, Object?> request;
    if (intent is Map<String, Object?>) {
      request = intent;
    } else if (intent is String) {
      request = <String, Object?>{'intent': intent, 'arguments': arguments};
    } else {
      throw ArgumentError.value(
        intent,
        'intent',
        'is not an intent name or a wire request map',
      );
    }
    return _success('dispatch', await call('dispatch', request));
  }

  @override
  Future<void> navigate(
    String route, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
  }) async {
    _success(
      'navigate',
      await call('navigate', <String, Object?>{
        'name': route,
        'pathParameters': pathParameters,
        'queryParameters': queryParameters,
      }),
    );
  }

  @override
  Future<void> waitForTaskIdle({
    String? taskName,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final Map<String, Object?> answer;
    try {
      answer = _success(
        'task.waitIdle',
        await call('task.waitIdle', <String, Object?>{
          'taskName': ?taskName,
          'timeoutMs': timeout.inMilliseconds,
        }),
      );
    } on ZfaE2eFailure catch (failure) {
      if (failure.code != 'xray.task.timeout') rethrow;
      throw await _timeout(
        'waitForTaskIdle${taskName == null ? '' : '($taskName)'}',
        timeout,
        detail: failure.message,
      );
    }
    if (answer['idle'] != true) {
      throw await _timeout(
        'waitForTaskIdle${taskName == null ? '' : '($taskName)'}',
        timeout,
        detail: 'the app answered $answer',
      );
    }
  }

  /// Collects the live state a timeout reports.
  ///
  /// Best effort by design: a probe failing while we explain a
  /// failure must never replace the failure itself.
  Future<ZfaE2eTimeout> _timeout(
    String operation,
    Duration timeout, {
    String? detail,
  }) async {
    String? route;
    var pending = const <String>[];
    var visible = const <String>[];
    // Finding 3: a short diagnostic deadline per request, so explaining a
    // timeout can never block the expired wait itself. On expiry the partial
    // fallbacks collected so far are kept and the caller's ZfaE2eTimeout still
    // reaches the caller.
    final deadline = const Duration(milliseconds: 250);
    try {
      final described = await describe().timeout(deadline);
      final value = described['route'];
      if (value is String) route = value;
      pending = _stringList(described['pendingTasks']);
    } on Object {
      // The timeout is the failure; diagnostics are optional, and a diagnostic
      // deadline expiry keeps the fallbacks collected so far.
    }
    try {
      visible = <String>[
        for (final node in (await ui.tree().timeout(deadline)).flattened)
          if (node.visible) node.contractId,
      ];
    } on Object {
      // Same: the tree may be exactly what is broken, and a diagnostic
      // deadline expiry keeps the fallbacks collected so far.
    }
    return ZfaE2eTimeout(
      operation: operation,
      timeout: timeout,
      route: route,
      visibleContractIds: visible,
      pendingTasks: pending,
      detail: detail,
    );
  }

  Map<String, Object?> _success(String operation, Map<String, Object?> answer) {
    final failure = answer['failure'];
    if (failure is Map<String, Object?>) {
      throw ZfaE2eFailure(operation, failure);
    }
    if (answer.isEmpty) {
      throw ZfaE2eUnavailable(
        operation,
        'the adapter returned no acknowledgment (empty answer) for $operation; '
        'the operation outcome is unknown and must be revalidated',
      );
    }
    return answer;
  }
}

/// The [ZfaE2eUi] plane that answers through the app's
/// `ext.zuraffa.*` extensions.
final class ZfaE2eExtensionUi implements ZfaE2eUi {
  ZfaE2eExtensionUi(this._driver);

  final ZfaE2eChannelDriver _driver;

  ZfaE2eNode? _lastTree;

  @override
  Future<ZfaE2eNode> tree() async {
    final answer = _answer('tree', await _driver.call('tree'));
    final node = ZfaE2eWireCodec.decodeNode(answer['tree'], fallbackId: 'root');
    return _lastTree = node;
  }

  @override
  Future<ZfaE2eTreeDiff> diff({ZfaE2eNode? before}) async {
    final previous = before ?? _lastTree;
    final current = await tree();
    return ZfaE2eWireCodec.treeDiffBetween(previous ?? current, current);
  }

  @override
  Future<ZfaE2eNode> waitFor(
    String contractId, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    try {
      _answer(
        'ui.act',
        await _driver.call('ui.act', <String, Object?>{
          'action': 'waitFor',
          'target': contractId,
          'timeoutMs': timeout.inMilliseconds,
        }),
      );
    } on ZfaE2eFailure catch (failure) {
      throw await _timeout(
        'ui.waitFor($contractId)',
        timeout,
        detail: failure.message,
      );
    }
    final node = (await tree()).find(contractId);
    if (node == null) {
      throw await _timeout(
        'ui.waitFor($contractId)',
        timeout,
        detail: 'the app reported the wait settled but the node is absent',
      );
    }
    return node;
  }

  @override
  Future<String?> readText(String contractId) async {
    final answer = _answer(
      'ui.query',
      await _driver.call('ui.query', <String, Object?>{
        'contractId': contractId,
      }),
    );
    final result = answer['result'];
    if (result is! Map<String, Object?>) return null;
    // Issue 1927: read the resolved text directly when present, else fall
    // back to the first match of the ui.query envelope (zuraffa_ui answers
    // {'count': N, 'matches': [node.debugJson(), ...]} with resolvedText on
    // each match), else null. The legacy {'text': ...} result still reads.
    final direct = _textOf(result);
    if (direct != null) return direct;
    final matches = result['matches'];
    if (matches is List &&
        matches.isNotEmpty &&
        matches.first is Map<String, Object?>) {
      return _textOf(matches.first as Map<String, Object?>);
    }
    return null;
  }

  @override
  Future<void> tap(String contractId) {
    return _act('tap', contractId, const <String, Object?>{});
  }

  @override
  Future<void> enterText(String contractId, String text) {
    return _act('enterText', contractId, <String, Object?>{'text': text});
  }

  @override
  Future<void> toggle(String contractId) {
    return _act('toggle', contractId, const <String, Object?>{});
  }

  @override
  Future<void> select(String contractId, String option) {
    return _act('select', contractId, <String, Object?>{'option': option});
  }

  @override
  Future<void> scrollTo(String contractId) {
    return _act('scrollIntoView', contractId, const <String, Object?>{});
  }

  @override
  Future<void> waitIdle() async {
    _answer(
      'ui.act',
      await _driver.call('ui.act', const <String, Object?>{
        'action': 'waitIdle',
      }),
    );
  }

  Future<void> _act(
    String action,
    String contractId,
    Map<String, Object?> payload,
  ) async {
    _answer(
      'ui.act',
      await _driver.call('ui.act', <String, Object?>{
        'action': action,
        'target': contractId,
        ...payload,
      }),
    );
  }

  Map<String, Object?> _answer(String operation, Map<String, Object?> answer) {
    final failure = answer['failure'];
    if (failure is Map<String, Object?>) {
      throw ZfaE2eFailure(operation, failure);
    }
    // Issue 1445 finding 6: a reply that reaches the adapter without JSON
    // becomes an empty map. That is an ABSENT acknowledgment, not a successful
    // result — returning it made tap/waitIdle report completion with no
    // evidence the action ran. Throw an unknown outcome instead. (A refusal
    // nested under `result`, e.g. {ok:false,error}, is a separate
    // wire-contract question the reviewer left unverified; it is not changed
    // here.)
    if (answer.isEmpty) {
      throw ZfaE2eUnavailable(
        operation,
        'the adapter returned no acknowledgment (empty answer) for $operation; '
        'the operation outcome is unknown and must be revalidated',
      );
    }
    return answer;
  }

  Future<ZfaE2eTimeout> _timeout(
    String operation,
    Duration timeout, {
    String? detail,
  }) async {
    String? route;
    var pending = const <String>[];
    var visible = const <String>[];
    // Finding 3: a short diagnostic deadline per request, so explaining a
    // timeout can never block the expired wait itself. On expiry the partial
    // fallbacks collected so far are kept and the caller's ZfaE2eTimeout still
    // reaches the caller.
    final deadline = const Duration(milliseconds: 250);
    try {
      final described = await _driver.describe().timeout(deadline);
      final value = described['route'];
      if (value is String) route = value;
      pending = _stringList(described['pendingTasks']);
    } on Object {
      // Diagnostics are best effort; a diagnostic deadline expiry keeps the
      // fallbacks collected so far.
    }
    try {
      visible = <String>[
        for (final node in (await tree().timeout(deadline)).flattened)
          if (node.visible) node.contractId,
      ];
    } on Object {
      // Same; a diagnostic deadline expiry keeps the fallbacks collected so
      // far.
    }
    return ZfaE2eTimeout(
      operation: operation,
      timeout: timeout,
      route: route,
      visibleContractIds: visible,
      pendingTasks: pending,
      detail: detail,
    );
  }
}

String? _textOf(Map<String, Object?> json) {
  // Issue 1927: prefer a non-empty resolvedText (zuraffa_ui writes reactive
  // bound values there) over the static text/label/title, while still
  // preserving '' when nothing non-empty exists.
  for (final key in const <String>['resolvedText', 'text', 'label', 'title']) {
    final value = json[key];
    if (value is String && value.isNotEmpty) return value;
  }
  for (final key in const <String>['resolvedText', 'text', 'label', 'title']) {
    final value = json[key];
    if (value is String) return value;
  }
  return null;
}

List<String> _stringList(Object? value) {
  return value is List<Object?>
      ? <String>[
          for (final item in value)
            if (item is String) item,
        ]
      : const <String>[];
}
