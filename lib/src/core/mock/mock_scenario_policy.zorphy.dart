part of 'mock_scenario_policy.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
sealed class MockScenarioPolicy implements ZorphyUnionBase {
  const MockScenarioPolicy();

  factory MockScenarioPolicy.nominal() =>
      const MockNominalScenario.fromTrusted();

  factory MockScenarioPolicy.failing() =>
      const MockFailingScenario.fromTrusted();

  factory MockScenarioPolicy.corruptBoundary() =>
      const MockCorruptBoundaryScenario.fromTrusted();

  factory MockScenarioPolicy.crashAfter(int callsBeforeCrash) =>
      MockCrashAfterScenario.fromTrusted(callsBeforeCrash: callsBeforeCrash);

  static ZorphyBoundaryResult<MockScenarioPolicy> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final Object? tag = raw['kind'];
    if (tag is String) {
      switch (tag) {
        case 'mock_nominal_scenario':
          return MockNominalScenario.fromWire(
            raw,
            mode: mode,
            depth: depth,
            maxDepth: maxDepth,
          ).fold<ZorphyBoundaryResult<MockScenarioPolicy>>(
            (value) => BoundaryOk<MockScenarioPolicy>(value),
            (error) => BoundaryErr<MockScenarioPolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
        case 'mock_failing_scenario':
          return MockFailingScenario.fromWire(
            raw,
            mode: mode,
            depth: depth,
            maxDepth: maxDepth,
          ).fold<ZorphyBoundaryResult<MockScenarioPolicy>>(
            (value) => BoundaryOk<MockScenarioPolicy>(value),
            (error) => BoundaryErr<MockScenarioPolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
        case 'mock_corrupt_boundary_scenario':
          return MockCorruptBoundaryScenario.fromWire(
            raw,
            mode: mode,
            depth: depth,
            maxDepth: maxDepth,
          ).fold<ZorphyBoundaryResult<MockScenarioPolicy>>(
            (value) => BoundaryOk<MockScenarioPolicy>(value),
            (error) => BoundaryErr<MockScenarioPolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
        case 'mock_crash_after_scenario':
          return MockCrashAfterScenario.fromWire(
            raw,
            mode: mode,
            depth: depth,
            maxDepth: maxDepth,
          ).fold<ZorphyBoundaryResult<MockScenarioPolicy>>(
            (value) => BoundaryOk<MockScenarioPolicy>(value),
            (error) => BoundaryErr<MockScenarioPolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
      }
    }
    return BoundaryErr<MockScenarioPolicy>(
      targetType: 'MockScenarioPolicy',
      violations: <FieldViolation>[
        FieldViolation(
          path: '/kind',
          expected:
              'String (one of: mock_nominal_scenario, mock_failing_scenario, mock_corrupt_boundary_scenario, mock_crash_after_scenario)',
          actual: _boundaryDescribe(tag),
        ),
      ],
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    final value = this;
    if (value is MockNominalScenario)
      return value.toWire(depth: depth, maxDepth: maxDepth);
    if (value is MockFailingScenario)
      return value.toWire(depth: depth, maxDepth: maxDepth);
    if (value is MockCorruptBoundaryScenario)
      return value.toWire(depth: depth, maxDepth: maxDepth);
    if (value is MockCrashAfterScenario)
      return value.toWire(depth: depth, maxDepth: maxDepth);
    return <String, Object?>{'kind': '$runtimeType'};
  }

  static ZorphyBoundaryResult<MockScenarioPolicy> fromJson(
    Map<String, dynamic> json,
  ) {
    return MockScenarioPolicy.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [MockScenarioPolicy].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<MockScenarioPolicy, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      '/callsBeforeCrash' => ZorphyLens<MockScenarioPolicy, Object?>(
        path: '/callsBeforeCrash',
        get: (root) => switch (root) {
          MockCrashAfterScenario _node => _node.callsBeforeCrash,
          _ => null,
        },
        set: (root, value) => switch (root) {
          MockCrashAfterScenario _node => _node.copyWith(
            callsBeforeCrash: value as int,
          ),
          _ => root,
        },
      ),
      _ => null,
    };
  }
}

final class MockNominalScenario extends MockScenarioPolicy
    implements ZorphyValueBase {
  const MockNominalScenario.fromTrusted();

  const MockNominalScenario();

  MockNominalScenarioCopyWith get copyWith =>
      _MockNominalScenarioCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MockNominalScenario;
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'MockNominalScenario';

  static ZorphyBoundaryResult<MockNominalScenario> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    var rawMap = raw;
    final persistedVersion = rawMap['schemaVersion'] ?? 1;
    if (persistedVersion is! int) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion > 1) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int <= 1',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion < 1) {
      rawMap = rawMap;
    }
    if (rawMap.containsKey('schemaVersion')) {
      rawMap = Map<String, Object?>.of(rawMap)..remove('schemaVersion');
    }
    if (depth > maxDepth) {
      return BoundaryErr<MockNominalScenario>(
        targetType: 'MockNominalScenario',
        violations: <FieldViolation>[
          FieldViolation(
            path: '',
            expected: 'depth <= $maxDepth',
            actual: 'depth $depth',
            code: 'max_depth_exceeded',
          ),
        ],
      );
    }
    if (mode == ZorphyWireMode.strict) {
      for (final key in rawMap.keys) {
        if (!<String>{'kind'}.contains(key)) {
          violations.add(
            FieldViolation(
              path: '/${ZorphyPatchWire.pointerToken(key)}',
              expected: 'a declared field',
              actual: 'unknown key',
              code: 'unknown_field',
            ),
          );
        }
      }
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<MockNominalScenario>(
        targetType: 'MockNominalScenario',
        violations: violations,
      );
    }
    return BoundaryOk<MockNominalScenario>(MockNominalScenario.fromTrusted());
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth 64 while encoding MockNominalScenario',
      );
    }
    final map = <String, Object?>{'kind': 'mock_nominal_scenario'};
    return map;
  }

  static ZorphyBoundaryResult<MockNominalScenario> fromJson(
    Map<String, dynamic> json,
  ) {
    return MockNominalScenario.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [MockNominalScenario].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<MockNominalScenario, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      _ => null,
    };
  }
}

abstract interface class MockNominalScenarioCopyWith {
  MockNominalScenario call();
}

final class _MockNominalScenarioCopyWith
    implements MockNominalScenarioCopyWith {
  const _MockNominalScenarioCopyWith(this._value);

  final MockNominalScenario _value;

  @override
  MockNominalScenario call() {
    _value;
    return MockNominalScenario.fromTrusted();
  }
}

final class MockFailingScenario extends MockScenarioPolicy
    implements ZorphyValueBase {
  const MockFailingScenario.fromTrusted();

  const MockFailingScenario();

  MockFailingScenarioCopyWith get copyWith =>
      _MockFailingScenarioCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MockFailingScenario;
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'MockFailingScenario';

  static ZorphyBoundaryResult<MockFailingScenario> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    var rawMap = raw;
    final persistedVersion = rawMap['schemaVersion'] ?? 1;
    if (persistedVersion is! int) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion > 1) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int <= 1',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion < 1) {
      rawMap = rawMap;
    }
    if (rawMap.containsKey('schemaVersion')) {
      rawMap = Map<String, Object?>.of(rawMap)..remove('schemaVersion');
    }
    if (depth > maxDepth) {
      return BoundaryErr<MockFailingScenario>(
        targetType: 'MockFailingScenario',
        violations: <FieldViolation>[
          FieldViolation(
            path: '',
            expected: 'depth <= $maxDepth',
            actual: 'depth $depth',
            code: 'max_depth_exceeded',
          ),
        ],
      );
    }
    if (mode == ZorphyWireMode.strict) {
      for (final key in rawMap.keys) {
        if (!<String>{'kind'}.contains(key)) {
          violations.add(
            FieldViolation(
              path: '/${ZorphyPatchWire.pointerToken(key)}',
              expected: 'a declared field',
              actual: 'unknown key',
              code: 'unknown_field',
            ),
          );
        }
      }
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<MockFailingScenario>(
        targetType: 'MockFailingScenario',
        violations: violations,
      );
    }
    return BoundaryOk<MockFailingScenario>(MockFailingScenario.fromTrusted());
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth 64 while encoding MockFailingScenario',
      );
    }
    final map = <String, Object?>{'kind': 'mock_failing_scenario'};
    return map;
  }

  static ZorphyBoundaryResult<MockFailingScenario> fromJson(
    Map<String, dynamic> json,
  ) {
    return MockFailingScenario.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [MockFailingScenario].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<MockFailingScenario, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      _ => null,
    };
  }
}

abstract interface class MockFailingScenarioCopyWith {
  MockFailingScenario call();
}

final class _MockFailingScenarioCopyWith
    implements MockFailingScenarioCopyWith {
  const _MockFailingScenarioCopyWith(this._value);

  final MockFailingScenario _value;

  @override
  MockFailingScenario call() {
    _value;
    return MockFailingScenario.fromTrusted();
  }
}

final class MockCorruptBoundaryScenario extends MockScenarioPolicy
    implements ZorphyValueBase {
  const MockCorruptBoundaryScenario.fromTrusted();

  const MockCorruptBoundaryScenario();

  MockCorruptBoundaryScenarioCopyWith get copyWith =>
      _MockCorruptBoundaryScenarioCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MockCorruptBoundaryScenario;
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'MockCorruptBoundaryScenario';

  static ZorphyBoundaryResult<MockCorruptBoundaryScenario> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    var rawMap = raw;
    final persistedVersion = rawMap['schemaVersion'] ?? 1;
    if (persistedVersion is! int) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion > 1) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int <= 1',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion < 1) {
      rawMap = rawMap;
    }
    if (rawMap.containsKey('schemaVersion')) {
      rawMap = Map<String, Object?>.of(rawMap)..remove('schemaVersion');
    }
    if (depth > maxDepth) {
      return BoundaryErr<MockCorruptBoundaryScenario>(
        targetType: 'MockCorruptBoundaryScenario',
        violations: <FieldViolation>[
          FieldViolation(
            path: '',
            expected: 'depth <= $maxDepth',
            actual: 'depth $depth',
            code: 'max_depth_exceeded',
          ),
        ],
      );
    }
    if (mode == ZorphyWireMode.strict) {
      for (final key in rawMap.keys) {
        if (!<String>{'kind'}.contains(key)) {
          violations.add(
            FieldViolation(
              path: '/${ZorphyPatchWire.pointerToken(key)}',
              expected: 'a declared field',
              actual: 'unknown key',
              code: 'unknown_field',
            ),
          );
        }
      }
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<MockCorruptBoundaryScenario>(
        targetType: 'MockCorruptBoundaryScenario',
        violations: violations,
      );
    }
    return BoundaryOk<MockCorruptBoundaryScenario>(
      MockCorruptBoundaryScenario.fromTrusted(),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth 64 while encoding MockCorruptBoundaryScenario',
      );
    }
    final map = <String, Object?>{'kind': 'mock_corrupt_boundary_scenario'};
    return map;
  }

  static ZorphyBoundaryResult<MockCorruptBoundaryScenario> fromJson(
    Map<String, dynamic> json,
  ) {
    return MockCorruptBoundaryScenario.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [MockCorruptBoundaryScenario].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<MockCorruptBoundaryScenario, Object?>? resolvePath(
    String pointer,
  ) {
    return switch (pointer) {
      _ => null,
    };
  }
}

abstract interface class MockCorruptBoundaryScenarioCopyWith {
  MockCorruptBoundaryScenario call();
}

final class _MockCorruptBoundaryScenarioCopyWith
    implements MockCorruptBoundaryScenarioCopyWith {
  const _MockCorruptBoundaryScenarioCopyWith(this._value);

  final MockCorruptBoundaryScenario _value;

  @override
  MockCorruptBoundaryScenario call() {
    _value;
    return MockCorruptBoundaryScenario.fromTrusted();
  }
}

final class MockCrashAfterScenario extends MockScenarioPolicy
    implements ZorphyValueBase {
  const MockCrashAfterScenario.fromTrusted({required this.callsBeforeCrash});

  final int callsBeforeCrash;

  static const MockCrashAfterScenarioLenses lenses =
      MockCrashAfterScenarioLenses();

  MockCrashAfterScenarioCopyWith get copyWith =>
      _MockCrashAfterScenarioCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MockCrashAfterScenario &&
        this.callsBeforeCrash == other.callsBeforeCrash;
  }

  @override
  int get hashCode => Object.hashAll([callsBeforeCrash]);

  @override
  String toString() =>
      'MockCrashAfterScenario(callsBeforeCrash: ${callsBeforeCrash})';

  static ZorphyBoundaryResult<MockCrashAfterScenario> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    var rawMap = raw;
    final persistedVersion = rawMap['schemaVersion'] ?? 1;
    if (persistedVersion is! int) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion > 1) {
      violations.add(
        FieldViolation(
          path: '/schemaVersion',
          expected: 'int <= 1',
          actual: _boundaryDescribe(persistedVersion),
        ),
      );
    } else if (persistedVersion < 1) {
      rawMap = rawMap;
    }
    if (rawMap.containsKey('schemaVersion')) {
      rawMap = Map<String, Object?>.of(rawMap)..remove('schemaVersion');
    }
    if (depth > maxDepth) {
      return BoundaryErr<MockCrashAfterScenario>(
        targetType: 'MockCrashAfterScenario',
        violations: <FieldViolation>[
          FieldViolation(
            path: '',
            expected: 'depth <= $maxDepth',
            actual: 'depth $depth',
            code: 'max_depth_exceeded',
          ),
        ],
      );
    }
    if (mode == ZorphyWireMode.strict) {
      for (final key in rawMap.keys) {
        if (!<String>{'callsBeforeCrash', 'kind'}.contains(key)) {
          violations.add(
            FieldViolation(
              path: '/${ZorphyPatchWire.pointerToken(key)}',
              expected: 'a declared field',
              actual: 'unknown key',
              code: 'unknown_field',
            ),
          );
        }
      }
    }
    final Object? raw_callsBeforeCrash = rawMap['callsBeforeCrash'];
    final int? _callsBeforeCrash = _boundaryAs<int>(
      raw_callsBeforeCrash,
      '/callsBeforeCrash',
      violations,
    );
    if (violations.isNotEmpty) {
      return BoundaryErr<MockCrashAfterScenario>(
        targetType: 'MockCrashAfterScenario',
        violations: violations,
      );
    }
    return BoundaryOk<MockCrashAfterScenario>(
      MockCrashAfterScenario.fromTrusted(callsBeforeCrash: _callsBeforeCrash!),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth 64 while encoding MockCrashAfterScenario',
      );
    }
    final map = <String, Object?>{'kind': 'mock_crash_after_scenario'};
    map['callsBeforeCrash'] = this.callsBeforeCrash;
    return map;
  }

  static ZorphyBoundaryResult<MockCrashAfterScenario> fromJson(
    Map<String, dynamic> json,
  ) {
    return MockCrashAfterScenario.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [MockCrashAfterScenario].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<MockCrashAfterScenario, Object?>? resolvePath(
    String pointer,
  ) {
    return switch (pointer) {
      '/callsBeforeCrash' => ZorphyLens<MockCrashAfterScenario, Object?>(
        path: '/callsBeforeCrash',
        get: (root) => root.callsBeforeCrash,
        set: (root, value) => root.copyWith(callsBeforeCrash: value as int),
      ),
      _ => null,
    };
  }
}

abstract interface class MockCrashAfterScenarioCopyWith {
  MockCrashAfterScenario call({int? callsBeforeCrash});
}

final class _MockCrashAfterScenarioCopyWith
    implements MockCrashAfterScenarioCopyWith {
  const _MockCrashAfterScenarioCopyWith(this._value);

  final MockCrashAfterScenario _value;

  @override
  MockCrashAfterScenario call({Object? callsBeforeCrash}) {
    _value;
    return MockCrashAfterScenario.fromTrusted(
      callsBeforeCrash: callsBeforeCrash == null
          ? _value.callsBeforeCrash
          : callsBeforeCrash as int,
    );
  }
}

class MockScenarioPolicyMockData {
  MockScenarioPolicyMockData._();

  static MockScenarioPolicy single({int seed = 0}) {
    return switch (seed % 4) {
      0 => MockNominalScenarioMockData.single(seed: seed),
      1 => MockFailingScenarioMockData.single(seed: seed),
      2 => MockCorruptBoundaryScenarioMockData.single(seed: seed),
      3 => MockCrashAfterScenarioMockData.single(seed: seed),
      _ => throw StateError('seed outside the rotation'),
    };
  }

  static List<MockScenarioPolicy> list({int count = 10}) {
    return List<MockScenarioPolicy>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class MockNominalScenarioMockData {
  MockNominalScenarioMockData._();

  static MockNominalScenario single({int seed = 0}) {
    return const MockNominalScenario();
  }

  static List<MockNominalScenario> list({int count = 10}) {
    return List<MockNominalScenario>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class MockFailingScenarioMockData {
  MockFailingScenarioMockData._();

  static MockFailingScenario single({int seed = 0}) {
    return const MockFailingScenario();
  }

  static List<MockFailingScenario> list({int count = 10}) {
    return List<MockFailingScenario>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class MockCorruptBoundaryScenarioMockData {
  MockCorruptBoundaryScenarioMockData._();

  static MockCorruptBoundaryScenario single({int seed = 0}) {
    return const MockCorruptBoundaryScenario();
  }

  static List<MockCorruptBoundaryScenario> list({int count = 10}) {
    return List<MockCorruptBoundaryScenario>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class MockCrashAfterScenarioMockData {
  MockCrashAfterScenarioMockData._();

  static MockCrashAfterScenario single({int seed = 0}) {
    return MockCrashAfterScenario.fromTrusted(
      callsBeforeCrash: seed % 97 + 659,
    );
  }

  static List<MockCrashAfterScenario> list({int count = 10}) {
    return List<MockCrashAfterScenario>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

String _boundaryDescribe(Object? value) {
  if (value == null) return 'null';
  final text = value.toString();
  final clipped = text.length > 60 ? '${text.substring(0, 60)}…' : text;
  return '${value.runtimeType} ("$clipped")';
}

T? _boundaryAs<T>(Object? value, String path, List<FieldViolation> violations) {
  if (value is T) return value;
  violations.add(
    FieldViolation(
      path: path,
      expected: '$T',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

/// Typed lenses over [MockCrashAfterScenario] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `MockCrashAfterScenario.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class MockCrashAfterScenarioLenses {
  const MockCrashAfterScenarioLenses();

  ZorphyLens<MockCrashAfterScenario, int> get callsBeforeCrash =>
      const ZorphyLens<MockCrashAfterScenario, int>(
        path: '/callsBeforeCrash',
        get: _getCallsBeforeCrash,
        set: _setCallsBeforeCrash,
      );

  static int _getCallsBeforeCrash(MockCrashAfterScenario root) =>
      root.callsBeforeCrash;

  static MockCrashAfterScenario _setCallsBeforeCrash(
    MockCrashAfterScenario root,
    int value,
  ) => root.copyWith(callsBeforeCrash: value);
}

/// Typed field descriptors over [MockCrashAfterScenario] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `MockCrashAfterScenarioFields.all`.
abstract final class MockCrashAfterScenarioFields {
  static const ZorphyField<MockCrashAfterScenario, int> callsBeforeCrash =
      ZorphyField<MockCrashAfterScenario, int>(
        name: 'callsBeforeCrash',
        jsonKey: 'callsBeforeCrash',
        pointer: '/callsBeforeCrash',
        get: _getCallsBeforeCrash,
        set: _setCallsBeforeCrash,
      );

  static final List<ZorphyField<MockCrashAfterScenario, Object?>> all =
      List.unmodifiable([callsBeforeCrash.asObject]);

  static int _getCallsBeforeCrash(MockCrashAfterScenario root) =>
      root.callsBeforeCrash;

  static MockCrashAfterScenario _setCallsBeforeCrash(
    MockCrashAfterScenario root,
    int value,
  ) => root.copyWith(callsBeforeCrash: value);
}

extension MockScenarioPolicyWhenE on MockScenarioPolicy {
  T when<T>({
    required T Function(MockNominalScenario) mockNominalScenario,
    required T Function(MockFailingScenario) mockFailingScenario,
    required T Function(MockCorruptBoundaryScenario)
    mockCorruptBoundaryScenario,
    required T Function(MockCrashAfterScenario) mockCrashAfterScenario,
  }) {
    return switch (this) {
      MockNominalScenario value => mockNominalScenario(value),
      MockFailingScenario value => mockFailingScenario(value),
      MockCorruptBoundaryScenario value => mockCorruptBoundaryScenario(value),
      MockCrashAfterScenario value => mockCrashAfterScenario(value),
    };
  }

  T maybeWhen<T>({
    T Function(MockNominalScenario)? mockNominalScenario,
    T Function(MockFailingScenario)? mockFailingScenario,
    T Function(MockCorruptBoundaryScenario)? mockCorruptBoundaryScenario,
    T Function(MockCrashAfterScenario)? mockCrashAfterScenario,
    required T Function() orElse,
  }) {
    final self = this;
    if (self is MockNominalScenario) {
      final callback = mockNominalScenario;
      return callback == null ? orElse() : callback(self);
    }
    if (self is MockFailingScenario) {
      final callback = mockFailingScenario;
      return callback == null ? orElse() : callback(self);
    }
    if (self is MockCorruptBoundaryScenario) {
      final callback = mockCorruptBoundaryScenario;
      return callback == null ? orElse() : callback(self);
    }
    if (self is MockCrashAfterScenario) {
      final callback = mockCrashAfterScenario;
      return callback == null ? orElse() : callback(self);
    }
    return orElse();
  }
}

extension MockNominalScenarioMorphing on MockNominalScenario {
  MockFailingScenario changeToMockFailingScenario() {
    return MockFailingScenario.fromTrusted();
  }

  MockCorruptBoundaryScenario changeToMockCorruptBoundaryScenario() {
    return MockCorruptBoundaryScenario.fromTrusted();
  }

  MockCrashAfterScenario changeToMockCrashAfterScenario({
    required int callsBeforeCrash,
  }) {
    return MockCrashAfterScenario.fromTrusted(
      callsBeforeCrash: callsBeforeCrash,
    );
  }
}

extension MockFailingScenarioMorphing on MockFailingScenario {
  MockNominalScenario changeToMockNominalScenario() {
    return MockNominalScenario.fromTrusted();
  }

  MockCorruptBoundaryScenario changeToMockCorruptBoundaryScenario() {
    return MockCorruptBoundaryScenario.fromTrusted();
  }

  MockCrashAfterScenario changeToMockCrashAfterScenario({
    required int callsBeforeCrash,
  }) {
    return MockCrashAfterScenario.fromTrusted(
      callsBeforeCrash: callsBeforeCrash,
    );
  }
}

extension MockCorruptBoundaryScenarioMorphing on MockCorruptBoundaryScenario {
  MockNominalScenario changeToMockNominalScenario() {
    return MockNominalScenario.fromTrusted();
  }

  MockFailingScenario changeToMockFailingScenario() {
    return MockFailingScenario.fromTrusted();
  }

  MockCrashAfterScenario changeToMockCrashAfterScenario({
    required int callsBeforeCrash,
  }) {
    return MockCrashAfterScenario.fromTrusted(
      callsBeforeCrash: callsBeforeCrash,
    );
  }
}

extension MockCrashAfterScenarioMorphing on MockCrashAfterScenario {
  MockNominalScenario changeToMockNominalScenario() {
    return MockNominalScenario.fromTrusted();
  }

  MockFailingScenario changeToMockFailingScenario() {
    return MockFailingScenario.fromTrusted();
  }

  MockCorruptBoundaryScenario changeToMockCorruptBoundaryScenario() {
    return MockCorruptBoundaryScenario.fromTrusted();
  }
}
