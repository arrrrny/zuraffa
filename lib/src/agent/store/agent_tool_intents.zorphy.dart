part of 'agent_tool_intents.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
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

double? _boundaryDouble(
  Object? value,
  String path,
  List<FieldViolation> violations,
) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  violations.add(
    FieldViolation(
      path: path,
      expected: 'double',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

class ProductLookupIntent implements ZorphyIntentBase {
  ProductLookupIntent({required this.id, this.limit});

  final String id;

  final int? limit;

  static ZorphyBoundaryResult<ProductLookupIntent> fromWire(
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
      return BoundaryErr<ProductLookupIntent>(
        targetType: 'ProductLookupIntent',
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
        if (!<String>{'id', 'limit'}.contains(key)) {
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
    final Object? raw_id = rawMap['id'];
    final String? _id = _boundaryAs<String>(raw_id, '/id', violations);
    final Object? raw_limit = rawMap['limit'];
    int? _limit;
    if (raw_limit != null) {
      _limit = _boundaryAs<int>(raw_limit, '/limit', violations);
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<ProductLookupIntent>(
        targetType: 'ProductLookupIntent',
        violations: violations,
      );
    }
    return BoundaryOk<ProductLookupIntent>(
      ProductLookupIntent(id: _id!, limit: _limit),
    );
  }

  String get intentName => 'product_lookup_intent';

  bool get replaySafe => true;

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding $intentName',
      );
    }
    return <String, Object?>{
      'kind': intentName,
      'id': this.id,
      'limit': (() {
        final _limit = this.limit;
        return _limit == null ? null : _limit;
      })(),
    };
  }

  String intentDigest() => ZorphyIntentDigest.compute(intentName, {
    'id': this.id,
    'limit': (() {
      final _limit = this.limit;
      return _limit == null ? null : _limit;
    })(),
  });
}

class ReviewsLookupIntent implements ZorphyIntentBase {
  ReviewsLookupIntent({required this.id});

  final String id;

  static ZorphyBoundaryResult<ReviewsLookupIntent> fromWire(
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
      return BoundaryErr<ReviewsLookupIntent>(
        targetType: 'ReviewsLookupIntent',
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
        if (!<String>{'id'}.contains(key)) {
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
    final Object? raw_id = rawMap['id'];
    final String? _id = _boundaryAs<String>(raw_id, '/id', violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<ReviewsLookupIntent>(
        targetType: 'ReviewsLookupIntent',
        violations: violations,
      );
    }
    return BoundaryOk<ReviewsLookupIntent>(ReviewsLookupIntent(id: _id!));
  }

  String get intentName => 'reviews_lookup_intent';

  bool get replaySafe => true;

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding $intentName',
      );
    }
    return <String, Object?>{'kind': intentName, 'id': this.id};
  }

  String intentDigest() =>
      ZorphyIntentDigest.compute(intentName, {'id': this.id});
}

class AlternativesLookupIntent implements ZorphyIntentBase {
  AlternativesLookupIntent({this.maxPrice, this.limit});

  final double? maxPrice;

  final int? limit;

  static ZorphyBoundaryResult<AlternativesLookupIntent> fromWire(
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
      return BoundaryErr<AlternativesLookupIntent>(
        targetType: 'AlternativesLookupIntent',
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
        if (!<String>{'maxPrice', 'limit'}.contains(key)) {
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
    final Object? raw_maxPrice = rawMap['maxPrice'];
    double? _maxPrice;
    if (raw_maxPrice != null) {
      _maxPrice = _boundaryDouble(raw_maxPrice, '/maxPrice', violations);
    }
    final Object? raw_limit = rawMap['limit'];
    int? _limit;
    if (raw_limit != null) {
      _limit = _boundaryAs<int>(raw_limit, '/limit', violations);
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<AlternativesLookupIntent>(
        targetType: 'AlternativesLookupIntent',
        violations: violations,
      );
    }
    return BoundaryOk<AlternativesLookupIntent>(
      AlternativesLookupIntent(maxPrice: _maxPrice, limit: _limit),
    );
  }

  String get intentName => 'alternatives_lookup_intent';

  bool get replaySafe => true;

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding $intentName',
      );
    }
    return <String, Object?>{
      'kind': intentName,
      'maxPrice': (() {
        final _maxPrice = this.maxPrice;
        return _maxPrice == null ? null : _maxPrice;
      })(),
      'limit': (() {
        final _limit = this.limit;
        return _limit == null ? null : _limit;
      })(),
    };
  }

  String intentDigest() => ZorphyIntentDigest.compute(intentName, {
    'maxPrice': (() {
      final _maxPrice = this.maxPrice;
      return _maxPrice == null ? null : _maxPrice;
    })(),
    'limit': (() {
      final _limit = this.limit;
      return _limit == null ? null : _limit;
    })(),
  });
}

class AgentPromptIntent implements ZorphyIntentBase {
  AgentPromptIntent({required this.prompt});

  final String prompt;

  static ZorphyBoundaryResult<AgentPromptIntent> fromWire(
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
      return BoundaryErr<AgentPromptIntent>(
        targetType: 'AgentPromptIntent',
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
        if (!<String>{'prompt'}.contains(key)) {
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
    final Object? raw_prompt = rawMap['prompt'];
    final String? _prompt = _boundaryAs<String>(
      raw_prompt,
      '/prompt',
      violations,
    );
    if (violations.isNotEmpty) {
      return BoundaryErr<AgentPromptIntent>(
        targetType: 'AgentPromptIntent',
        violations: violations,
      );
    }
    return BoundaryOk<AgentPromptIntent>(AgentPromptIntent(prompt: _prompt!));
  }

  String get intentName => 'agent_prompt_intent';

  bool get replaySafe => true;

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding $intentName',
      );
    }
    return <String, Object?>{'kind': intentName, 'prompt': this.prompt};
  }

  String intentDigest() =>
      ZorphyIntentDigest.compute(intentName, {'prompt': this.prompt});
}

class ProductLookupIntentMockData {
  ProductLookupIntentMockData._();

  static ProductLookupIntent single({int seed = 0}) {
    return ProductLookupIntent(id: 'id-${seed}', limit: seed % 97 + 443);
  }

  static List<ProductLookupIntent> list({int count = 10}) {
    return List<ProductLookupIntent>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class ProductLookupIntentWireFixtures {
  ProductLookupIntentWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return ProductLookupIntentMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    maps.add(Map<String, Object?>.of(base)..['limit'] = 'not-an-int');
    return maps;
  }
}

class ReviewsLookupIntentMockData {
  ReviewsLookupIntentMockData._();

  static ReviewsLookupIntent single({int seed = 0}) {
    return ReviewsLookupIntent(id: 'id-${seed}');
  }

  static List<ReviewsLookupIntent> list({int count = 10}) {
    return List<ReviewsLookupIntent>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class ReviewsLookupIntentWireFixtures {
  ReviewsLookupIntentWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return ReviewsLookupIntentMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    return maps;
  }
}

class AlternativesLookupIntentMockData {
  AlternativesLookupIntentMockData._();

  static AlternativesLookupIntent single({int seed = 0}) {
    return AlternativesLookupIntent(
      maxPrice: (seed % 97 + 205).toDouble() + 0.5,
      limit: seed % 97 + 443,
    );
  }

  static List<AlternativesLookupIntent> list({int count = 10}) {
    return List<AlternativesLookupIntent>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class AlternativesLookupIntentWireFixtures {
  AlternativesLookupIntentWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return AlternativesLookupIntentMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..['maxPrice'] = 'not-a-number');
    maps.add(Map<String, Object?>.of(base)..['limit'] = 'not-an-int');
    return maps;
  }
}

class AgentPromptIntentMockData {
  AgentPromptIntentMockData._();

  static AgentPromptIntent single({int seed = 0}) {
    return AgentPromptIntent(prompt: 'prompt-${seed}');
  }

  static List<AgentPromptIntent> list({int count = 10}) {
    return List<AgentPromptIntent>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class AgentPromptIntentWireFixtures {
  AgentPromptIntentWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return AgentPromptIntentMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('prompt'));
    maps.add(Map<String, Object?>.of(base)..['prompt'] = 12345);
    return maps;
  }
}
