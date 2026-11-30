part of 'delete_params.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
final class _ZorphyCopyWithSentinel {
  const _ZorphyCopyWithSentinel();
}

const Object _sentinel = _ZorphyCopyWithSentinel();

final class DeleteParams<I extends Object> implements ZorphyValueBase {
  DeleteParams.fromTrusted({required this.id, Map<String, dynamic>? params})
    : params = params == null ? null : Map<String, dynamic>.of(params);

  final I id;

  final Map<String, dynamic>? params;

  DeleteParams<I> copyWith({I? id, Object? params = _sentinel}) {
    return DeleteParams<I>.fromTrusted(
      id: id ?? this.id,
      params: identical(params, _sentinel)
          ? this.params
          : params as Map<String, dynamic>?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DeleteParams &&
        ZorphyCollections.equals(this.id, other.id) &&
        ZorphyCollections.equals(this.params, other.params);
  }

  @override
  int get hashCode => Object.hashAll([
    ZorphyCollections.hash(id),
    ZorphyCollections.hash(params),
  ]);

  @override
  String toString() => 'DeleteParams(id: $id, params: $params)';

  static ZorphyBoundaryResult<DeleteParams<I>> fromWire<I extends Object>(
    Map<String, Object?> raw,
    ZorphyBoundaryResult<I> Function(Map<String, Object?> raw) decodeI,
  ) {
    final violations = <FieldViolation>[];
    final Object? raw_id = raw['id'];
    I? _id;
    final map_id = _boundaryObject(raw_id, '/id', violations);
    if (map_id != null) {
      decodeI(map_id).fold(
        (value) {
          _id = value;
        },
        (error) => violations.addAll(_boundaryPrefix(error.violations, '/id')),
      );
    }
    final Object? raw_params = raw['params'];
    Map<String, dynamic>? _params;
    if (raw_params != null) {
      final map_params = _boundaryObject(raw_params, '/params', violations);
      if (map_params != null) {
        final decoded_params = <String, dynamic>{};
        for (final entry in map_params.entries) {
          final path_params = '/params' + '/' + entry.key;
          if (map_params[entry.key] == null) {
            decoded_params[entry.key] = null;
          } else {
            final element_params = _boundaryAs<dynamic>(
              map_params[entry.key],
              path_params,
              violations,
            );
            if (element_params != null) {
              decoded_params[entry.key] = element_params;
            }
          }
        }
        _params = decoded_params;
      }
    }
    if (violations.isNotEmpty) {
      return BoundaryErr<DeleteParams<I>>(
        targetType: 'DeleteParams',
        violations: violations,
      );
    }
    return BoundaryOk<DeleteParams<I>>(
      DeleteParams.fromTrusted(id: _id!, params: _params),
    );
  }

  Map<String, Object?> toWire(Map<String, Object?> Function(I value) encodeI) {
    final map = <String, Object?>{};
    map['id'] = encodeI(this.id);
    final _params = this.params;
    if (_params != null) {
      map['params'] = _params;
    }
    return map;
  }
}

String _boundaryDescribe(Object? value) {
  if (value == null) return 'null';
  final text = value.toString();
  final clipped = text.length > 60 ? '${text.substring(0, 60)}…' : text;
  return '${value.runtimeType} ("$clipped")';
}

List<FieldViolation> _boundaryPrefix(
  List<FieldViolation> violations,
  String path,
) {
  return violations
      .map(
        (violation) => FieldViolation(
          path: path + violation.path,
          expected: violation.expected,
          actual: violation.actual,
        ),
      )
      .toList();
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

Map<String, Object?>? _boundaryObject(
  Object? value,
  String path,
  List<FieldViolation> violations,
) {
  if (value is Map<String, Object?>) return value;
  violations.add(
    FieldViolation(
      path: path,
      expected: 'Map<String, Object?>',
      actual: _boundaryDescribe(value),
    ),
  );
  return null;
}
