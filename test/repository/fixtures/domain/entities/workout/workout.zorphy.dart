// dart format width=80
part of 'workout.dart';

// ignore_for_file: type=lint
final class Workout
    implements ZorphyEntityBase<String>, ZorphyBoundedWireEncodable {
  const Workout.fromTrusted({required this.id});

  final String id;

  static const WorkoutLenses lenses = WorkoutLenses();

  static const ZorphySingleKeyDescriptor<Workout> descriptor =
      _WorkoutDescriptor._();

  static const String idPointer = '/id';

  WorkoutCopyWith get copyWith => _WorkoutCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Workout && this.id == other.id;
  }

  @override
  int get hashCode => Object.hashAll([id]);

  @override
  String toString() => 'Workout(id: ${id})';

  String get principalKey => id;

  static ZorphyBoundaryResult<Workout> fromWire(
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
      return BoundaryErr<Workout>(
        targetType: 'Workout',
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
    final String? _id = _boundaryAs<String>(raw_id, idPointer, violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<Workout>(
        targetType: 'Workout',
        violations: violations,
      );
    }
    return BoundaryOk<Workout>(Workout.fromTrusted(id: _id!));
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding Workout',
      );
    }
    final map = <String, Object?>{};
    map['id'] = this.id;
    return map;
  }

  static ZorphyBoundaryResult<Workout> fromJson(Map<String, dynamic> json) {
    return Workout.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [Workout].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<Workout, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      idPointer => ZorphyLens<Workout, Object?>(
        path: idPointer,
        get: (root) => root.id,
        set: (root, value) => root.copyWith(id: value as String),
      ),
      _ => null,
    };
  }
}

abstract interface class WorkoutCopyWith {
  Workout call({String? id});
}

final class _WorkoutCopyWith implements WorkoutCopyWith {
  const _WorkoutCopyWith(this._value);

  final Workout _value;

  @override
  Workout call({Object? id}) {
    _value;
    return Workout.fromTrusted(id: id == null ? _value.id : id as String);
  }
}

final class WorkoutPatch implements ZorphyPatch<Workout> {
  WorkoutPatch({PatchValue<String> id = const PatchValue.unchanged()})
    : id = id;

  final PatchValue<String> id;

  WorkoutPatch withId(String value) {
    return WorkoutPatch(id: PatchValue.set(value));
  }

  @override
  bool get isEmpty {
    return id.isUnchanged;
  }

  @override
  bool get isNotEmpty {
    return !isEmpty;
  }

  @override
  Set<String> get changedPaths {
    final paths = <String>{};
    for (final pointer in this.id.changedPaths) {
      paths.add(
        pointer.isEmpty ? Workout.idPointer : '${Workout.idPointer}$pointer',
      );
    }
    return paths;
  }

  @override
  Workout apply(covariant Workout target) {
    if (isEmpty) return target;
    return target.copyWith(
      id: this.id.isUnchanged ? target.id : this.id.valueOrNull,
    );
  }

  @override
  WorkoutPatch compose(ZorphyPatch<Workout> next) {
    if (next.isEmpty) return this;
    if (next is! WorkoutPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'WorkoutPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return WorkoutPatch(id: next.id.isUnchanged ? this.id : next.id);
  }

  @override
  WorkoutPatch invert(Workout before) {
    return WorkoutPatch(
      id: this.id.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.id),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.id.isSet) wire['id'] = this.id.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'Workout',
      'patchKind': 'Workout',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static WorkoutPatch diff(Workout previous, Workout next) {
    if (identical(previous, next)) return WorkoutPatch();
    final patch_id = previous.id != next.id
        ? PatchValue<String>.set(next.id)
        : const PatchValue<String>.unchanged();
    return WorkoutPatch(id: patch_id);
  }

  static ZorphyBoundaryResult<WorkoutPatch> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
    int depth = 0,
    int maxDepth = 64,
  }) {
    final violations = <FieldViolation>[];
    final ops = ZorphyPatchWire.opsOf(raw, '', violations);
    final prefix = ZorphyPatchWire.opsPathOf(raw);
    PatchValue<String>? idValue;
    if (ops != null && ops.containsKey('id')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['id'],
        '$prefix/id',
        violations,
      );
      idValue = (() {
        final idDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/id',
          violations,
        );
        return idDecoded == null ? null : PatchValue<String>.set(idDecoded);
      })();
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<WorkoutPatch>(
        targetType: 'WorkoutPatch',
        violations: violations,
      );
    }
    return BoundaryOk<WorkoutPatch>(
      WorkoutPatch(id: idValue ?? const PatchValue<String>.unchanged()),
    );
  }
}

class WorkoutMockData {
  WorkoutMockData._();

  static Workout single({int seed = 0, int depth = 0}) {
    return Workout.fromTrusted(id: 'id-${seed}');
  }

  static Workout? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<Workout> list({int count = 10}) {
    return List<Workout>.generate(count, (index) => single(seed: index));
  }

  static WorkoutPatch samplePatch() {
    var patch = WorkoutPatch();
    patch = patch.withId('id-${0}');
    return patch;
  }
}

class WorkoutWireFixtures {
  WorkoutWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return WorkoutMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    return maps;
  }
}

String _boundaryDescribe(Object? value) {
  if (value == null) {
    return 'null';
  }
  final text = value.toString();
  final clipped = text.length > 60 ? '${text.substring(0, 60)}…' : text;
  return '${value.runtimeType} ("$clipped")';
}

T? _boundaryAs<T>(Object? value, String path, List<FieldViolation> violations) {
  if (value is T) {
    return value;
  }
  violations.add(
    FieldViolation(
      path: path,
      expected: '$T',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}

/// Typed lenses over [Workout] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `Workout.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class WorkoutLenses {
  const WorkoutLenses();

  ZorphyLens<Workout, String> get id => const ZorphyLens<Workout, String>(
    path: Workout.idPointer,
    get: _getId,
    set: _setId,
  );

  static String _getId(Workout root) => root.id;

  static Workout _setId(Workout root, String value) => root.copyWith(id: value);
}

/// Typed field descriptors over [Workout] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `WorkoutFields.all`.
abstract final class WorkoutFields {
  static const ZorphyField<Workout, String> id = ZorphyField<Workout, String>(
    name: 'id',
    jsonKey: 'id',
    pointer: Workout.idPointer,
    get: _getId,
    set: _setId,
  );

  static final List<ZorphyField<Workout, Object?>> all = List.unmodifiable([
    id.asObject,
  ]);

  static String _getId(Workout root) => root.id;

  static Workout _setId(Workout root, String value) => root.copyWith(id: value);
}

/// The reflection-free descriptor for [Workout] (issue #251).
final class _WorkoutDescriptor
    implements
        ZorphySingleKeyDescriptor<Workout>,
        ZorphyPatchWireDecodable<Workout>,
        ZorphyKeyMapDigestible<Workout>,
        ZorphySingleKeyDigestible<Workout> {
  const _WorkoutDescriptor._();

  static final List<ZorphyDescriptorField<Workout, Object?>>
  _descriptorAllFields = [
    (ZorphyDescriptorField<Workout, Object?>(
      'id',
      (entity) => entity.id,
      (entity, value) => entity.copyWith(id: value as String),
    )),
  ];

  static final List<String> _descriptorPointers = [Workout.idPointer];

  static final List<String> _descriptorWirePointers = [Workout.idPointer];

  String get typeName {
    return 'Workout';
  }

  int get schemaVersion {
    return 1;
  }

  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire {
    return null;
  }

  List<ZorphyDescriptorField<Workout, Object?>> get principalKeyFields {
    return [
      ZorphyDescriptorField<Workout, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
    ];
  }

  ZorphyDescriptorField<Workout, Object?> get principalKeyField {
    return principalKeyFields.single;
  }

  Map<String, Object?> encodeKey(Workout entity) {
    return <String, Object?>{'id': entity.id};
  }

  ZorphyBoundaryResult<void> validateKey(Workout entity) {
    final violations = <FieldViolation>[];
    if (violations.isEmpty) return const BoundaryOk<void>(null);
    return BoundaryErr<void>(
      targetType: 'Workout',
      violations: List<FieldViolation>.unmodifiable(violations),
    );
  }

  String keyDigest(Workout entity) {
    return _keySegment('id', entity.id);
  }

  static String _keySegment(String field, Object? value) {
    final text = value == null ? '' : value.toString();
    final tag = value == null ? '~' : '=';
    return '${field.length}:$field^@$tag${text.length}:$text|';
  }

  String keyDigestOf(Object key) {
    if (key is! String) {
      throw ArgumentError.value(key, 'id', 'expected String');
    }
    return _keySegment('id', key);
  }

  Object? keyComponent(Workout entity, String field) {
    switch (field) {
      case 'id':
        return entity.id;
    }
    return null;
  }

  ZorphyBoundaryResult<String> decodeKey(Map<String, Object?> key) {
    final violations = <FieldViolation>[];
    final c0 = key['id'];
    if (c0 is! String) {
      violations.add(
        FieldViolation(
          path: Workout.idPointer,
          expected: 'String',
          actual: c0 == null ? 'null' : c0.runtimeType.toString(),
          code: c0 == null ? 'missing_principal_key' : 'invalid_principal_key',
        ),
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr(
        targetType: 'Workout',
        violations: List<FieldViolation>.unmodifiable(violations),
      );
    }
    return BoundaryOk(c0 as String);
  }

  List<ZorphyDescriptorField<Workout, Object?>> get fields {
    return [
      ZorphyDescriptorField<Workout, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
    ];
  }

  List<ZorphyIndex<Workout>> get indexes {
    return const <ZorphyIndex<Workout>>[];
  }

  ZorphyPatch<Workout> diff(Workout previous, Workout next) {
    return WorkoutPatch.diff(previous, next);
  }

  Workout applyPatch(Workout entity, ZorphyPatch<Workout> patch) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(Workout entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<Workout> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return Workout.fromWire(raw, mode: mode);
  }

  ZorphyBoundaryResult<ZorphyPatch<Workout>> patchFromWire(
    Map<String, Object?> raw,
  ) {
    return WorkoutPatch.fromWire(raw)
        .fold<ZorphyBoundaryResult<ZorphyPatch<Workout>>>(
          (value) => BoundaryOk<ZorphyPatch<Workout>>(value),
          (error) => BoundaryErr<ZorphyPatch<Workout>>(
            targetType: error.targetType,
            violations: error.violations,
          ),
        );
  }

  ZorphyBoundaryResult<String> keyDigestFromMap(Map<String, Object?> key) {
    final decoded = decodeKey(key);
    return decoded.fold<ZorphyBoundaryResult<String>>(
      (value) => BoundaryOk<String>(_keySegment('id', value)),
      (error) => BoundaryErr<String>(
        targetType: error.targetType,
        violations: error.violations,
      ),
    );
  }

  Object principalKeyOf(Workout entity) {
    return entity.id;
  }

  ZorphyDescriptorField<Workout, Object?>? fieldByPath(String jsonPointer) {
    return _descriptorByPointer(jsonPointer);
  }

  Set<String> conflictingPaths(ZorphyPatch<Workout> a, ZorphyPatch<Workout> b) {
    return a.conflictingPaths(b);
  }

  ZorphyPatch<Workout> composePatches(
    ZorphyPatch<Workout> base,
    ZorphyPatch<Workout> next,
  ) {
    return base.compose(next);
  }

  static ZorphyDescriptorField<Workout, Object?>? _descriptorByPointer(
    String pointer,
  ) {
    final trimmed = pointer.startsWith('/') ? pointer.substring(1) : pointer;
    final tokens = trimmed
        .split('/')
        .map((t) => t.replaceAll('~1', '/').replaceAll('~0', '~'))
        .toList();
    final canonical = '/${tokens.join('/')}';
    for (var i = 0; i < _descriptorAllFields.length; i++) {
      if (_descriptorPointers[i] == canonical ||
          _descriptorWirePointers[i] == canonical) {
        return _descriptorAllFields[i];
      }
    }
    return null;
  }
}
