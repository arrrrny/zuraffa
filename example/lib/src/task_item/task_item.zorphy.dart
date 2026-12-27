// dart format width=80
part of 'task_item.dart';

// ignore_for_file: type=lint
final class TaskItem
    implements ZorphyEntityBase<String>, ZorphyBoundedWireEncodable {
  const TaskItem.fromTrusted({
    required this.id,
    required this.title,
    required this.done,
  });

  final String id;

  final String title;

  final bool done;

  static const TaskItemLenses lenses = TaskItemLenses();

  static const ZorphySingleKeyDescriptor<TaskItem> descriptor =
      _TaskItemDescriptor._();

  static const String idPointer = '/id';

  static const String titlePointer = '/title';

  static const String donePointer = '/done';

  TaskItemCopyWith get copyWith => _TaskItemCopyWith(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TaskItem &&
        this.id == other.id &&
        this.title == other.title &&
        this.done == other.done;
  }

  @override
  int get hashCode => Object.hashAll([id, title, done]);

  @override
  String toString() => 'TaskItem(id: ${id}, title: ${title}, done: ${done})';

  String get principalKey => id;

  static ZorphyBoundaryResult<TaskItem> fromWire(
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
      return BoundaryErr<TaskItem>(
        targetType: 'TaskItem',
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
        if (!<String>{'id', 'title', 'done'}.contains(key)) {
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
    final Object? raw_title = rawMap['title'];
    final String? _title = _boundaryAs<String>(
      raw_title,
      titlePointer,
      violations,
    );
    final Object? raw_done = rawMap['done'];
    final bool? _done = _boundaryAs<bool>(raw_done, donePointer, violations);
    if (violations.isNotEmpty) {
      return BoundaryErr<TaskItem>(
        targetType: 'TaskItem',
        violations: violations,
      );
    }
    return BoundaryOk<TaskItem>(
      TaskItem.fromTrusted(id: _id!, title: _title!, done: _done!),
    );
  }

  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) {
    if (depth > maxDepth) {
      throw StateError(
        'max_depth_exceeded: depth $depth > maxDepth $maxDepth while encoding TaskItem',
      );
    }
    final map = <String, Object?>{};
    map['id'] = this.id;
    map['title'] = this.title;
    map['done'] = this.done;
    return map;
  }

  static ZorphyBoundaryResult<TaskItem> fromJson(Map<String, dynamic> json) {
    return TaskItem.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [TaskItem].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<TaskItem, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      idPointer => ZorphyLens<TaskItem, Object?>(
        path: idPointer,
        get: (root) => root.id,
        set: (root, value) => root.copyWith(id: value as String),
      ),
      titlePointer => ZorphyLens<TaskItem, Object?>(
        path: titlePointer,
        get: (root) => root.title,
        set: (root, value) => root.copyWith(title: value as String),
      ),
      donePointer => ZorphyLens<TaskItem, Object?>(
        path: donePointer,
        get: (root) => root.done,
        set: (root, value) => root.copyWith(done: value as bool),
      ),
      _ => null,
    };
  }
}

abstract interface class TaskItemCopyWith {
  TaskItem call({String? id, String? title, bool? done});
}

final class _TaskItemCopyWith implements TaskItemCopyWith {
  const _TaskItemCopyWith(this._value);

  final TaskItem _value;

  @override
  TaskItem call({Object? id, Object? title, Object? done}) {
    _value;
    return TaskItem.fromTrusted(
      id: id == null ? _value.id : id as String,
      title: title == null ? _value.title : title as String,
      done: done == null ? _value.done : done as bool,
    );
  }
}

final class TaskItemPatch implements ZorphyPatch<TaskItem> {
  TaskItemPatch({
    PatchValue<String> id = const PatchValue.unchanged(),
    PatchValue<String> title = const PatchValue.unchanged(),
    PatchValue<bool> done = const PatchValue.unchanged(),
  }) : id = id,
       title = title,
       done = done;

  final PatchValue<String> id;

  final PatchValue<String> title;

  final PatchValue<bool> done;

  TaskItemPatch withId(String value) {
    return TaskItemPatch(
      id: PatchValue.set(value),
      title: this.title,
      done: this.done,
    );
  }

  TaskItemPatch withTitle(String value) {
    return TaskItemPatch(
      id: this.id,
      title: PatchValue.set(value),
      done: this.done,
    );
  }

  TaskItemPatch withDone(bool value) {
    return TaskItemPatch(
      id: this.id,
      title: this.title,
      done: PatchValue.set(value),
    );
  }

  @override
  bool get isEmpty {
    return id.isUnchanged && title.isUnchanged && done.isUnchanged;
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
        pointer.isEmpty ? TaskItem.idPointer : '${TaskItem.idPointer}$pointer',
      );
    }
    for (final pointer in this.title.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? TaskItem.titlePointer
            : '${TaskItem.titlePointer}$pointer',
      );
    }
    for (final pointer in this.done.changedPaths) {
      paths.add(
        pointer.isEmpty
            ? TaskItem.donePointer
            : '${TaskItem.donePointer}$pointer',
      );
    }
    return paths;
  }

  @override
  TaskItem apply(covariant TaskItem target) {
    if (isEmpty) return target;
    return target.copyWith(
      id: this.id.isUnchanged ? target.id : this.id.valueOrNull,
      title: this.title.isUnchanged ? target.title : this.title.valueOrNull,
      done: this.done.isUnchanged ? target.done : this.done.valueOrNull,
    );
  }

  @override
  TaskItemPatch compose(ZorphyPatch<TaskItem> next) {
    if (next.isEmpty) return this;
    if (next is! TaskItemPatch) {
      throw ArgumentError.value(
        next,
        'next',
        'TaskItemPatch cannot compose ${next.runtimeType}',
      );
    }
    if (isEmpty) return next;
    return TaskItemPatch(
      id: next.id.isUnchanged ? this.id : next.id,
      title: next.title.isUnchanged ? this.title : next.title,
      done: next.done.isUnchanged ? this.done : next.done,
    );
  }

  @override
  TaskItemPatch invert(TaskItem before) {
    return TaskItemPatch(
      id: this.id.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.id),
      title: this.title.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.title),
      done: this.done.isUnchanged
          ? const PatchValue.unchanged()
          : PatchValue.set(before.done),
    );
  }

  @override
  Map<String, Object?> toWire() {
    final wire = <String, Object?>{};
    if (this.id.isSet) wire['id'] = this.id.valueOrNull;
    if (this.title.isSet) wire['title'] = this.title.valueOrNull;
    if (this.done.isSet) wire['done'] = this.done.valueOrNull;
    return wire;
  }

  Map<String, Object?> toEnvelope({Object? principalKey}) {
    return <String, Object?>{
      'entityType': 'TaskItem',
      'patchKind': 'TaskItem',
      'principalKey': principalKey,
      'ops': toWire(),
    };
  }

  static TaskItemPatch diff(TaskItem previous, TaskItem next) {
    if (identical(previous, next)) return TaskItemPatch();
    final patch_id = previous.id != next.id
        ? PatchValue<String>.set(next.id)
        : const PatchValue<String>.unchanged();
    final patch_title = previous.title != next.title
        ? PatchValue<String>.set(next.title)
        : const PatchValue<String>.unchanged();
    final patch_done = previous.done != next.done
        ? PatchValue<bool>.set(next.done)
        : const PatchValue<bool>.unchanged();
    return TaskItemPatch(id: patch_id, title: patch_title, done: patch_done);
  }

  static ZorphyBoundaryResult<TaskItemPatch> fromWire(
    Map<String, Object?> raw,
  ) {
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
    PatchValue<String>? titleValue;
    if (ops != null && ops.containsKey('title')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['title'],
        '$prefix/title',
        violations,
      );
      titleValue = (() {
        final titleDecoded = ZorphyPatchWire.as<String>(
          rawValue,
          '$prefix/title',
          violations,
        );
        return titleDecoded == null
            ? null
            : PatchValue<String>.set(titleDecoded);
      })();
    }
    PatchValue<bool>? doneValue;
    if (ops != null && ops.containsKey('done')) {
      final Object? rawValue = ZorphyPatchWire.fieldValue(
        ops['done'],
        '$prefix/done',
        violations,
      );
      doneValue = (() {
        final doneDecoded = ZorphyPatchWire.as<bool>(
          rawValue,
          '$prefix/done',
          violations,
        );
        return doneDecoded == null ? null : PatchValue<bool>.set(doneDecoded);
      })();
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<TaskItemPatch>(
        targetType: 'TaskItemPatch',
        violations: violations,
      );
    }
    return BoundaryOk<TaskItemPatch>(
      TaskItemPatch(
        id: idValue ?? const PatchValue<String>.unchanged(),
        title: titleValue ?? const PatchValue<String>.unchanged(),
        done: doneValue ?? const PatchValue<bool>.unchanged(),
      ),
    );
  }
}

class TaskItemMockData {
  TaskItemMockData._();

  static TaskItem single({int seed = 0, int depth = 0}) {
    return TaskItem.fromTrusted(
      id: 'id-${seed}',
      title: 'title-${seed}',
      done: seed.isEven,
    );
  }

  static TaskItem? maybeSingle({int seed = 0, int depth = 0}) {
    try {
      return single(seed: seed, depth: depth);
    } on UnsupportedError {
      return null;
    }
  }

  static List<TaskItem> list({int count = 10}) {
    return List<TaskItem>.generate(count, (index) => single(seed: index));
  }

  static TaskItemPatch samplePatch() {
    var patch = TaskItemPatch();
    patch = patch.withId('id-${0}');
    patch = patch.withTitle('title-${0}');
    patch = patch.withDone(0.isEven);
    return patch;
  }
}

class TaskItemWireFixtures {
  TaskItemWireFixtures._();

  static Map<String, Object?> validMap({int seed = 0}) {
    return TaskItemMockData.single(seed: seed).toWire();
  }

  static List<Map<String, Object?>> corruptMaps() {
    final base = validMap();
    final maps = <Map<String, Object?>>[];
    maps.add(Map<String, Object?>.of(base)..remove('id'));
    maps.add(Map<String, Object?>.of(base)..['id'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('title'));
    maps.add(Map<String, Object?>.of(base)..['title'] = 12345);
    maps.add(Map<String, Object?>.of(base)..remove('done'));
    maps.add(Map<String, Object?>.of(base)..['done'] = 'not-a-bool');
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

/// Typed lenses over [TaskItem] — one per writable field.
///
/// Compose with `then` to reach a nested value:
/// `TaskItem.lenses.<field>.then(<Nested>.lenses.<leaf>)`.
final class TaskItemLenses {
  const TaskItemLenses();

  ZorphyLens<TaskItem, String> get id => const ZorphyLens<TaskItem, String>(
    path: TaskItem.idPointer,
    get: _getId,
    set: _setId,
  );

  static String _getId(TaskItem root) => root.id;

  static TaskItem _setId(TaskItem root, String value) =>
      root.copyWith(id: value);

  ZorphyLens<TaskItem, String> get title => const ZorphyLens<TaskItem, String>(
    path: TaskItem.titlePointer,
    get: _getTitle,
    set: _setTitle,
  );

  static String _getTitle(TaskItem root) => root.title;

  static TaskItem _setTitle(TaskItem root, String value) =>
      root.copyWith(title: value);

  ZorphyLens<TaskItem, bool> get done => const ZorphyLens<TaskItem, bool>(
    path: TaskItem.donePointer,
    get: _getDone,
    set: _setDone,
  );

  static bool _getDone(TaskItem root) => root.done;

  static TaskItem _setDone(TaskItem root, bool value) =>
      root.copyWith(done: value);
}

/// Typed field descriptors over [TaskItem] — one
/// `ZorphyField` per payload field, inherited fields
/// included (issue #247).
///
/// Query with the predicate methods, sort with `asc` /
/// `desc`, resolve wire pointers through
/// `TaskItemFields.all`.
abstract final class TaskItemFields {
  static const ZorphyField<TaskItem, String> id = ZorphyField<TaskItem, String>(
    name: 'id',
    jsonKey: 'id',
    pointer: TaskItem.idPointer,
    get: _getId,
    set: _setId,
  );

  static const ZorphyField<TaskItem, String> title =
      ZorphyField<TaskItem, String>(
        name: 'title',
        jsonKey: 'title',
        pointer: TaskItem.titlePointer,
        get: _getTitle,
        set: _setTitle,
      );

  static const ZorphyField<TaskItem, bool> done = ZorphyField<TaskItem, bool>(
    name: 'done',
    jsonKey: 'done',
    pointer: TaskItem.donePointer,
    get: _getDone,
    set: _setDone,
  );

  static final List<ZorphyField<TaskItem, Object?>> all = List.unmodifiable([
    id.asObject,
    title.asObject,
    done.asObject,
  ]);

  static String _getId(TaskItem root) => root.id;

  static TaskItem _setId(TaskItem root, String value) =>
      root.copyWith(id: value);

  static String _getTitle(TaskItem root) => root.title;

  static TaskItem _setTitle(TaskItem root, String value) =>
      root.copyWith(title: value);

  static bool _getDone(TaskItem root) => root.done;

  static TaskItem _setDone(TaskItem root, bool value) =>
      root.copyWith(done: value);
}

/// The reflection-free descriptor for [TaskItem] (issue #251).
final class _TaskItemDescriptor
    implements
        ZorphySingleKeyDescriptor<TaskItem>,
        ZorphyPatchWireDecodable<TaskItem>,
        ZorphyKeyMapDigestible<TaskItem>,
        ZorphySingleKeyDigestible<TaskItem> {
  const _TaskItemDescriptor._();

  String get typeName {
    return 'TaskItem';
  }

  int get schemaVersion {
    return 1;
  }

  Map<String, Object?> Function(Map<String, Object?> raw, int fromVersion)?
  get migrateWire {
    return null;
  }

  List<Field<TaskItem, Object?>> get principalKeyFields {
    return [
      Field<TaskItem, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
    ];
  }

  Field<TaskItem, Object?> get principalKeyField {
    return principalKeyFields.single;
  }

  Map<String, Object?> encodeKey(TaskItem entity) {
    return <String, Object?>{'id': entity.id};
  }

  ZorphyBoundaryResult<void> validateKey(TaskItem entity) {
    final violations = <FieldViolation>[];
    if (violations.isEmpty) return const BoundaryOk<void>(null);
    return BoundaryErr<void>(
      targetType: 'TaskItem',
      violations: List<FieldViolation>.unmodifiable(violations),
    );
  }

  String keyDigest(TaskItem entity) {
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

  Object? keyComponent(TaskItem entity, String field) {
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
          path: TaskItem.idPointer,
          expected: 'String',
          actual: c0 == null ? 'null' : c0.runtimeType.toString(),
          code: c0 == null ? 'missing_principal_key' : 'invalid_principal_key',
        ),
      );
    }
    if (violations.isNotEmpty) {
      return BoundaryErr(
        targetType: 'TaskItem',
        violations: List<FieldViolation>.unmodifiable(violations),
      );
    }
    return BoundaryOk(c0 as String);
  }

  List<Field<TaskItem, Object?>> get fields {
    return [
      Field<TaskItem, Object?>(
        'id',
        (entity) => entity.id,
        (entity, value) => entity.copyWith(id: value as String),
      ),
      Field<TaskItem, Object?>(
        'title',
        (entity) => entity.title,
        (entity, value) => entity.copyWith(title: value as String),
      ),
      Field<TaskItem, Object?>(
        'done',
        (entity) => entity.done,
        (entity, value) => entity.copyWith(done: value as bool),
      ),
    ];
  }

  List<ZorphyIndex<TaskItem>> get indexes {
    return const <ZorphyIndex<TaskItem>>[];
  }

  ZorphyPatch<TaskItem> diff(TaskItem previous, TaskItem next) {
    return TaskItemPatch.diff(previous, next);
  }

  TaskItem applyPatch(TaskItem entity, ZorphyPatch<TaskItem> patch) {
    return patch.apply(entity);
  }

  Map<String, Object?> toWire(TaskItem entity) {
    return entity.toWire();
  }

  ZorphyBoundaryResult<TaskItem> fromWire(
    Map<String, Object?> raw, {
    ZorphyWireMode mode = ZorphyWireMode.tolerant,
  }) {
    return TaskItem.fromWire(raw, mode: mode);
  }

  ZorphyBoundaryResult<ZorphyPatch<TaskItem>> patchFromWire(
    Map<String, Object?> raw,
  ) {
    return TaskItemPatch.fromWire(raw)
        .fold<ZorphyBoundaryResult<ZorphyPatch<TaskItem>>>(
          (value) => BoundaryOk<ZorphyPatch<TaskItem>>(value),
          (error) => BoundaryErr<ZorphyPatch<TaskItem>>(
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

  Object principalKeyOf(TaskItem entity) {
    return entity.id;
  }

  Field<TaskItem, Object?>? fieldByPath(String jsonPointer) {
    final name = jsonPointer.startsWith('/')
        ? jsonPointer.substring(1)
        : jsonPointer;
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  Set<String> conflictingPaths(
    ZorphyPatch<TaskItem> a,
    ZorphyPatch<TaskItem> b,
  ) {
    final mine = a.toWire().keys.toSet();
    final theirs = b.toWire().keys.toSet();
    return <String>{for (final key in mine.intersection(theirs)) '/$key'};
  }

  ZorphyPatch<TaskItem> composePatches(
    ZorphyPatch<TaskItem> base,
    ZorphyPatch<TaskItem> next,
  ) {
    return base.compose(next);
  }
}
