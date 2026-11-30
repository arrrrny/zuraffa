part of 'cache_policy.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
sealed class ZfaCachePolicy implements ZorphyUnionBase {
  const ZfaCachePolicy();

  factory ZfaCachePolicy.networkOnly() =>
      ZfaCachePolicyNetworkOnly.fromTrusted();

  factory ZfaCachePolicy.cacheFirst() => ZfaCachePolicyCacheFirst.fromTrusted();

  factory ZfaCachePolicy.staleWhileRevalidate() =>
      ZfaCachePolicyStaleWhileRevalidate.fromTrusted();

  factory ZfaCachePolicy.offlineFirst() =>
      ZfaCachePolicyOfflineFirst.fromTrusted();

  static ZorphyBoundaryResult<ZfaCachePolicy> fromWire(
    Map<String, Object?> raw,
  ) {
    final Object? tag = raw['kind'];
    if (tag is String) {
      switch (tag) {
        case 'zfa_cache_policy_network_only':
          return ZfaCachePolicyNetworkOnly.fromWire(
            raw,
          ).fold<ZorphyBoundaryResult<ZfaCachePolicy>>(
            (value) => BoundaryOk<ZfaCachePolicy>(value),
            (error) => BoundaryErr<ZfaCachePolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
        case 'zfa_cache_policy_cache_first':
          return ZfaCachePolicyCacheFirst.fromWire(
            raw,
          ).fold<ZorphyBoundaryResult<ZfaCachePolicy>>(
            (value) => BoundaryOk<ZfaCachePolicy>(value),
            (error) => BoundaryErr<ZfaCachePolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
        case 'zfa_cache_policy_stale_while_revalidate':
          return ZfaCachePolicyStaleWhileRevalidate.fromWire(
            raw,
          ).fold<ZorphyBoundaryResult<ZfaCachePolicy>>(
            (value) => BoundaryOk<ZfaCachePolicy>(value),
            (error) => BoundaryErr<ZfaCachePolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
        case 'zfa_cache_policy_offline_first':
          return ZfaCachePolicyOfflineFirst.fromWire(
            raw,
          ).fold<ZorphyBoundaryResult<ZfaCachePolicy>>(
            (value) => BoundaryOk<ZfaCachePolicy>(value),
            (error) => BoundaryErr<ZfaCachePolicy>(
              targetType: error.targetType,
              violations: error.violations,
            ),
          );
      }
    }
    return BoundaryErr<ZfaCachePolicy>(
      targetType: 'ZfaCachePolicy',
      violations: <FieldViolation>[
        FieldViolation(
          path: '/kind',
          expected:
              'String (one of: zfa_cache_policy_network_only, zfa_cache_policy_cache_first, zfa_cache_policy_stale_while_revalidate, zfa_cache_policy_offline_first)',
          actual: _boundaryDescribe(tag),
        ),
      ],
    );
  }

  Map<String, Object?> toWire() {
    final value = this;
    if (value is ZfaCachePolicyNetworkOnly) return value.toWire();
    if (value is ZfaCachePolicyCacheFirst) return value.toWire();
    if (value is ZfaCachePolicyStaleWhileRevalidate) return value.toWire();
    if (value is ZfaCachePolicyOfflineFirst) return value.toWire();
    return <String, Object?>{'kind': '$runtimeType'};
  }

  static ZorphyBoundaryResult<ZfaCachePolicy> fromJson(
    Map<String, dynamic> json,
  ) {
    return ZfaCachePolicy.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [ZfaCachePolicy].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<ZfaCachePolicy, Object?>? resolvePath(String pointer) {
    return switch (pointer) {
      _ => null,
    };
  }
}

final class ZfaCachePolicyNetworkOnly extends ZfaCachePolicy
    implements ZorphyValueBase {
  const ZfaCachePolicyNetworkOnly.fromTrusted();

  const ZfaCachePolicyNetworkOnly();

  ZfaCachePolicyNetworkOnly copyWith() {
    return ZfaCachePolicyNetworkOnly.fromTrusted();
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ZfaCachePolicyNetworkOnly;
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'ZfaCachePolicyNetworkOnly';

  static ZorphyBoundaryResult<ZfaCachePolicyNetworkOnly> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    if (violations.isNotEmpty) {
      return BoundaryErr<ZfaCachePolicyNetworkOnly>(
        targetType: 'ZfaCachePolicyNetworkOnly',
        violations: violations,
      );
    }
    return BoundaryOk<ZfaCachePolicyNetworkOnly>(
      ZfaCachePolicyNetworkOnly.fromTrusted(),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{'kind': 'zfa_cache_policy_network_only'};
    return map;
  }

  static ZorphyBoundaryResult<ZfaCachePolicyNetworkOnly> fromJson(
    Map<String, dynamic> json,
  ) {
    return ZfaCachePolicyNetworkOnly.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [ZfaCachePolicyNetworkOnly].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<ZfaCachePolicyNetworkOnly, Object?>? resolvePath(
    String pointer,
  ) {
    return switch (pointer) {
      _ => null,
    };
  }
}

final class ZfaCachePolicyCacheFirst extends ZfaCachePolicy
    implements ZorphyValueBase {
  const ZfaCachePolicyCacheFirst.fromTrusted();

  const ZfaCachePolicyCacheFirst();

  ZfaCachePolicyCacheFirst copyWith() {
    return ZfaCachePolicyCacheFirst.fromTrusted();
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ZfaCachePolicyCacheFirst;
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'ZfaCachePolicyCacheFirst';

  static ZorphyBoundaryResult<ZfaCachePolicyCacheFirst> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    if (violations.isNotEmpty) {
      return BoundaryErr<ZfaCachePolicyCacheFirst>(
        targetType: 'ZfaCachePolicyCacheFirst',
        violations: violations,
      );
    }
    return BoundaryOk<ZfaCachePolicyCacheFirst>(
      ZfaCachePolicyCacheFirst.fromTrusted(),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{'kind': 'zfa_cache_policy_cache_first'};
    return map;
  }

  static ZorphyBoundaryResult<ZfaCachePolicyCacheFirst> fromJson(
    Map<String, dynamic> json,
  ) {
    return ZfaCachePolicyCacheFirst.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [ZfaCachePolicyCacheFirst].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<ZfaCachePolicyCacheFirst, Object?>? resolvePath(
    String pointer,
  ) {
    return switch (pointer) {
      _ => null,
    };
  }
}

final class ZfaCachePolicyStaleWhileRevalidate extends ZfaCachePolicy
    implements ZorphyValueBase {
  const ZfaCachePolicyStaleWhileRevalidate.fromTrusted();

  const ZfaCachePolicyStaleWhileRevalidate();

  ZfaCachePolicyStaleWhileRevalidate copyWith() {
    return ZfaCachePolicyStaleWhileRevalidate.fromTrusted();
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ZfaCachePolicyStaleWhileRevalidate;
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'ZfaCachePolicyStaleWhileRevalidate';

  static ZorphyBoundaryResult<ZfaCachePolicyStaleWhileRevalidate> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    if (violations.isNotEmpty) {
      return BoundaryErr<ZfaCachePolicyStaleWhileRevalidate>(
        targetType: 'ZfaCachePolicyStaleWhileRevalidate',
        violations: violations,
      );
    }
    return BoundaryOk<ZfaCachePolicyStaleWhileRevalidate>(
      ZfaCachePolicyStaleWhileRevalidate.fromTrusted(),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{
      'kind': 'zfa_cache_policy_stale_while_revalidate',
    };
    return map;
  }

  static ZorphyBoundaryResult<ZfaCachePolicyStaleWhileRevalidate> fromJson(
    Map<String, dynamic> json,
  ) {
    return ZfaCachePolicyStaleWhileRevalidate.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [ZfaCachePolicyStaleWhileRevalidate].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<ZfaCachePolicyStaleWhileRevalidate, Object?>? resolvePath(
    String pointer,
  ) {
    return switch (pointer) {
      _ => null,
    };
  }
}

final class ZfaCachePolicyOfflineFirst extends ZfaCachePolicy
    implements ZorphyValueBase {
  const ZfaCachePolicyOfflineFirst.fromTrusted();

  const ZfaCachePolicyOfflineFirst();

  ZfaCachePolicyOfflineFirst copyWith() {
    return ZfaCachePolicyOfflineFirst.fromTrusted();
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ZfaCachePolicyOfflineFirst;
  }

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'ZfaCachePolicyOfflineFirst';

  static ZorphyBoundaryResult<ZfaCachePolicyOfflineFirst> fromWire(
    Map<String, Object?> raw,
  ) {
    final violations = <FieldViolation>[];
    if (violations.isNotEmpty) {
      return BoundaryErr<ZfaCachePolicyOfflineFirst>(
        targetType: 'ZfaCachePolicyOfflineFirst',
        violations: violations,
      );
    }
    return BoundaryOk<ZfaCachePolicyOfflineFirst>(
      ZfaCachePolicyOfflineFirst.fromTrusted(),
    );
  }

  Map<String, Object?> toWire() {
    final map = <String, Object?>{'kind': 'zfa_cache_policy_offline_first'};
    return map;
  }

  static ZorphyBoundaryResult<ZfaCachePolicyOfflineFirst> fromJson(
    Map<String, dynamic> json,
  ) {
    return ZfaCachePolicyOfflineFirst.fromWire(json);
  }

  Map<String, dynamic> toJson() {
    return toWire();
  }

  /// Resolves a JSON Pointer into a [ZorphyLens] over [ZfaCachePolicyOfflineFirst].
  ///
  /// One switch step per segment, so a pointer costs O(depth)
  /// — no regex, no mirrors, no reflective lookup.
  ///
  /// A pointer this node does not carry answers `null`.
  static ZorphyLens<ZfaCachePolicyOfflineFirst, Object?>? resolvePath(
    String pointer,
  ) {
    return switch (pointer) {
      _ => null,
    };
  }
}

class ZfaCachePolicyMockData {
  ZfaCachePolicyMockData._();

  static ZfaCachePolicy single({int seed = 0}) {
    return switch (seed % 4) {
      0 => ZfaCachePolicyNetworkOnlyMockData.single(seed: seed),
      1 => ZfaCachePolicyCacheFirstMockData.single(seed: seed),
      2 => ZfaCachePolicyStaleWhileRevalidateMockData.single(seed: seed),
      3 => ZfaCachePolicyOfflineFirstMockData.single(seed: seed),
      _ => throw StateError('seed outside the rotation'),
    };
  }

  static List<ZfaCachePolicy> list({int count = 10}) {
    return List<ZfaCachePolicy>.generate(count, (index) => single(seed: index));
  }
}

class ZfaCachePolicyNetworkOnlyMockData {
  ZfaCachePolicyNetworkOnlyMockData._();

  static ZfaCachePolicyNetworkOnly single({int seed = 0}) {
    return const ZfaCachePolicyNetworkOnly();
  }

  static List<ZfaCachePolicyNetworkOnly> list({int count = 10}) {
    return List<ZfaCachePolicyNetworkOnly>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class ZfaCachePolicyCacheFirstMockData {
  ZfaCachePolicyCacheFirstMockData._();

  static ZfaCachePolicyCacheFirst single({int seed = 0}) {
    return const ZfaCachePolicyCacheFirst();
  }

  static List<ZfaCachePolicyCacheFirst> list({int count = 10}) {
    return List<ZfaCachePolicyCacheFirst>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class ZfaCachePolicyStaleWhileRevalidateMockData {
  ZfaCachePolicyStaleWhileRevalidateMockData._();

  static ZfaCachePolicyStaleWhileRevalidate single({int seed = 0}) {
    return const ZfaCachePolicyStaleWhileRevalidate();
  }

  static List<ZfaCachePolicyStaleWhileRevalidate> list({int count = 10}) {
    return List<ZfaCachePolicyStaleWhileRevalidate>.generate(
      count,
      (index) => single(seed: index),
    );
  }
}

class ZfaCachePolicyOfflineFirstMockData {
  ZfaCachePolicyOfflineFirstMockData._();

  static ZfaCachePolicyOfflineFirst single({int seed = 0}) {
    return const ZfaCachePolicyOfflineFirst();
  }

  static List<ZfaCachePolicyOfflineFirst> list({int count = 10}) {
    return List<ZfaCachePolicyOfflineFirst>.generate(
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

extension ZfaCachePolicyWhenE on ZfaCachePolicy {
  T when<T>({
    required T Function(ZfaCachePolicyNetworkOnly) zfaCachePolicyNetworkOnly,
    required T Function(ZfaCachePolicyCacheFirst) zfaCachePolicyCacheFirst,
    required T Function(ZfaCachePolicyStaleWhileRevalidate)
    zfaCachePolicyStaleWhileRevalidate,
    required T Function(ZfaCachePolicyOfflineFirst) zfaCachePolicyOfflineFirst,
  }) {
    return switch (this) {
      ZfaCachePolicyNetworkOnly value => zfaCachePolicyNetworkOnly(value),
      ZfaCachePolicyCacheFirst value => zfaCachePolicyCacheFirst(value),
      ZfaCachePolicyStaleWhileRevalidate value =>
        zfaCachePolicyStaleWhileRevalidate(value),
      ZfaCachePolicyOfflineFirst value => zfaCachePolicyOfflineFirst(value),
    };
  }

  T maybeWhen<T>({
    T Function(ZfaCachePolicyNetworkOnly)? zfaCachePolicyNetworkOnly,
    T Function(ZfaCachePolicyCacheFirst)? zfaCachePolicyCacheFirst,
    T Function(ZfaCachePolicyStaleWhileRevalidate)?
    zfaCachePolicyStaleWhileRevalidate,
    T Function(ZfaCachePolicyOfflineFirst)? zfaCachePolicyOfflineFirst,
    required T Function() orElse,
  }) {
    final self = this;
    if (self is ZfaCachePolicyNetworkOnly) {
      final callback = zfaCachePolicyNetworkOnly;
      return callback == null ? orElse() : callback(self);
    }
    if (self is ZfaCachePolicyCacheFirst) {
      final callback = zfaCachePolicyCacheFirst;
      return callback == null ? orElse() : callback(self);
    }
    if (self is ZfaCachePolicyStaleWhileRevalidate) {
      final callback = zfaCachePolicyStaleWhileRevalidate;
      return callback == null ? orElse() : callback(self);
    }
    if (self is ZfaCachePolicyOfflineFirst) {
      final callback = zfaCachePolicyOfflineFirst;
      return callback == null ? orElse() : callback(self);
    }
    return orElse();
  }
}

extension ZfaCachePolicyNetworkOnlyMorphing on ZfaCachePolicyNetworkOnly {
  ZfaCachePolicyCacheFirst changeToZfaCachePolicyCacheFirst() {
    return ZfaCachePolicyCacheFirst.fromTrusted();
  }

  ZfaCachePolicyStaleWhileRevalidate
  changeToZfaCachePolicyStaleWhileRevalidate() {
    return ZfaCachePolicyStaleWhileRevalidate.fromTrusted();
  }

  ZfaCachePolicyOfflineFirst changeToZfaCachePolicyOfflineFirst() {
    return ZfaCachePolicyOfflineFirst.fromTrusted();
  }
}

extension ZfaCachePolicyCacheFirstMorphing on ZfaCachePolicyCacheFirst {
  ZfaCachePolicyNetworkOnly changeToZfaCachePolicyNetworkOnly() {
    return ZfaCachePolicyNetworkOnly.fromTrusted();
  }

  ZfaCachePolicyStaleWhileRevalidate
  changeToZfaCachePolicyStaleWhileRevalidate() {
    return ZfaCachePolicyStaleWhileRevalidate.fromTrusted();
  }

  ZfaCachePolicyOfflineFirst changeToZfaCachePolicyOfflineFirst() {
    return ZfaCachePolicyOfflineFirst.fromTrusted();
  }
}

extension ZfaCachePolicyStaleWhileRevalidateMorphing
    on ZfaCachePolicyStaleWhileRevalidate {
  ZfaCachePolicyNetworkOnly changeToZfaCachePolicyNetworkOnly() {
    return ZfaCachePolicyNetworkOnly.fromTrusted();
  }

  ZfaCachePolicyCacheFirst changeToZfaCachePolicyCacheFirst() {
    return ZfaCachePolicyCacheFirst.fromTrusted();
  }

  ZfaCachePolicyOfflineFirst changeToZfaCachePolicyOfflineFirst() {
    return ZfaCachePolicyOfflineFirst.fromTrusted();
  }
}

extension ZfaCachePolicyOfflineFirstMorphing on ZfaCachePolicyOfflineFirst {
  ZfaCachePolicyNetworkOnly changeToZfaCachePolicyNetworkOnly() {
    return ZfaCachePolicyNetworkOnly.fromTrusted();
  }

  ZfaCachePolicyCacheFirst changeToZfaCachePolicyCacheFirst() {
    return ZfaCachePolicyCacheFirst.fromTrusted();
  }

  ZfaCachePolicyStaleWhileRevalidate
  changeToZfaCachePolicyStaleWhileRevalidate() {
    return ZfaCachePolicyStaleWhileRevalidate.fromTrusted();
  }
}
