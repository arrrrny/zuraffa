import 'package:zorphy_annotation/zorphy_annotation.dart';

/// Bridges a generic entity type [T] to its generated
/// [ZorphyEntityDescriptor] (v8, ZFA-008).
///
/// Dart AOT has no `dart:mirrors`, so a generic container (`ZfaStore`,
/// `ZfaDocument<T>`) cannot discover an entity's principal key, diff, patch or
/// wire codec from the type alone. The registry is the single place that maps
/// `T` to the descriptor the generator emitted as
/// `static const <Entity>descriptor` — registered once in `di/` with
/// `registry.register<Product>(Product.descriptor)` — so every generic
/// algorithm resolves metadata in $O(1)$ with zero reflection.
///
/// ```dart
/// final registry = ZfaTypeRegistry()
///   ..register<Product>(Product.descriptor);
/// final descriptor = registry.resolve<Product>();
/// ```
class ZfaTypeRegistry {
  /// Creates an empty registry.
  ZfaTypeRegistry();

  final Map<Type, ZorphyEntityDescriptor<Object?>> _descriptors =
      <Type, ZorphyEntityDescriptor<Object?>>{};

  /// Registers [descriptor] for the entity type [T].
  ///
  /// Re-registering the same [T] overwrites the previous descriptor, so a
  /// rebuilt graph can refresh a registration without a separate unregister.
  void register<T extends ZorphyEntityBase<Object?>>(
    ZorphyEntityDescriptor<T> descriptor,
  ) {
    _descriptors[T] = descriptor as ZorphyEntityDescriptor<Object?>;
  }

  /// The descriptor registered for [T].
  ///
  /// Throws a [StateError] naming [T] when nothing is registered — a missing
  /// registration is a wiring bug, and a silent `null` would surface far from
  /// its cause.
  ZorphyEntityDescriptor<T> resolve<T extends ZorphyEntityBase<Object?>>() {
    final descriptor = _descriptors[T];
    if (descriptor == null) {
      throw StateError(
        'No ZorphyEntityDescriptor registered for $T. '
        'Register it once in di/ with '
        '`registry.register<$T>(<$T>.descriptor)`.',
      );
    }
    return descriptor as ZorphyEntityDescriptor<T>;
  }

  /// Whether a descriptor is registered for [T].
  bool isRegistered<T extends ZorphyEntityBase<Object?>>() =>
      _descriptors.containsKey(T);

  /// Every registered entity type, in registration order.
  Iterable<Type> get registeredTypes => _descriptors.keys;
}
