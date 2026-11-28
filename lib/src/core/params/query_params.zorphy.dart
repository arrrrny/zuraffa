part of 'query_params.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
final class _ZorphyCopyWithSentinel {
  const _ZorphyCopyWithSentinel();
}

const Object _sentinel = _ZorphyCopyWithSentinel();

final class QueryParams<T> implements ZorphyValueBase {
  QueryParams.fromTrusted({this.filter, Map<String, dynamic>? params})
    : params = params == null ? null : Map<String, dynamic>.of(params);

  final ZorphyFilter<T>? filter;

  final Map<String, dynamic>? params;

  QueryParams<T> copyWith({
    Object? filter = _sentinel,
    Object? params = _sentinel,
  }) {
    return QueryParams<T>.fromTrusted(
      filter: identical(filter, _sentinel)
          ? this.filter
          : filter as ZorphyFilter<T>?,
      params: identical(params, _sentinel)
          ? this.params
          : params as Map<String, dynamic>?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is QueryParams &&
        this.filter == other.filter &&
        ZorphyCollections.equals(this.params, other.params);
  }

  @override
  int get hashCode => Object.hashAll([filter, ZorphyCollections.hash(params)]);

  @override
  String toString() => 'QueryParams(filter: $filter, params: $params)';

  static ZorphyBoundaryResult<QueryParams<T>> fromWire<T>(
    Map<String, Object?> raw,
    ZorphyBoundaryResult<T> Function(Map<String, Object?> raw) decodeT,
  ) {
    final violations = <FieldViolation>[];
    final Object? raw_filter = raw['filter'];
    ZorphyFilter<T>? _filter;
    if (raw_filter != null) {
      _filter = _boundaryAs<ZorphyFilter<T>>(raw_filter, '/filter', violations);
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
      return BoundaryErr<QueryParams<T>>(
        targetType: 'QueryParams',
        violations: violations,
      );
    }
    return BoundaryOk<QueryParams<T>>(
      QueryParams.fromTrusted(filter: _filter, params: _params),
    );
  }

  Map<String, Object?> toWire(Map<String, Object?> Function(T value) encodeT) {
    final map = <String, Object?>{};
    final _filter = this.filter;
    if (_filter != null) {
      map['filter'] = _filter;
    }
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
