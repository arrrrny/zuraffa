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
/// Registration has an explicit duplicate policy (issue #2223): re-registering
/// the **identical** descriptor for [T] is a harmless no-op, while a
/// **different** descriptor for the same [T] throws a descriptive [StateError]
/// instead of silently overwriting the wiring. Intentional hot-reload
/// replacement goes through the separately named [replace].
///
/// ```dart
/// final registry = ZfaTypeRegistry()
///   ..register<Product>(Product.descriptor);
/// final descriptor = registry.resolve<Product>();
/// ```
class ZfaTypeRegistry {
  /// Creates an empty registry.
  ZfaTypeRegistry();

  /// The erased base every registration is stored as, so the registry holds a
  /// homogeneous `Map<Type, _Registration>` and the single per-[T] narrowing
  /// lives in one private adapter (issue #2223, requirement 6) rather than a
  /// scattered `as ZorphyEntityDescriptor<Object?>` cast at every call site.
  final Map<Type, _Registration> _registrations = <Type, _Registration>{};

  /// Registers [descriptor] for the entity type [T].
  ///
  /// Re-registering the **identical** descriptor is a no-op, so a rebuilt graph
  /// that wires the same generated `static const` descriptor twice is harmless.
  /// A **different** descriptor for an already-registered [T] throws a
  /// [StateError] naming [T] — accidental duplicate wiring must not be
  /// indistinguishable from an intentional swap. Use [replace] for a deliberate
  /// hot-reload replacement.
  void register<T extends ZorphyEntityBase<Object?>>(
    ZorphyEntityDescriptor<T> descriptor,
  ) {
    final existing = _registrations[T];
    if (existing != null) {
      final typed = existing as _TypedRegistration<T>;
      if (identical(typed.descriptor, descriptor)) return;
      throw StateError(
        'A different ZorphyEntityDescriptor is already registered for $T '
        '(existing typeName "${typed.descriptor.typeName}", new typeName '
        '"${descriptor.typeName}"). Duplicate wiring is a bug; call '
        '`replace<$T>(...)` for an intentional hot-reload replacement.',
      );
    }
    _registrations[T] = _TypedRegistration<T>(descriptor);
  }

  /// Replaces the descriptor registered for [T] unconditionally.
  ///
  /// The explicit, separately named hot-reload operation: it overwrites a
  /// different descriptor for the same [T] without throwing, which is the only
  /// sanctioned way to swap wiring after [register] refused it.
  void replace<T extends ZorphyEntityBase<Object?>>(
    ZorphyEntityDescriptor<T> descriptor,
  ) {
    _registrations[T] = _TypedRegistration<T>(descriptor);
  }

  /// The descriptor registered for [T].
  ///
  /// Throws a [StateError] naming [T] when nothing is registered — a missing
  /// registration is a wiring bug, and a silent `null` would surface far from
  /// its cause.
  ZorphyEntityDescriptor<T> resolve<T extends ZorphyEntityBase<Object?>>() {
    final registration = _registrations[T];
    if (registration == null) {
      throw StateError(
        'No ZorphyEntityDescriptor registered for $T. '
        'Register it once in di/ with '
        '`registry.register<$T>(<$T>.descriptor)`.',
      );
    }
    return (registration as _TypedRegistration<T>).descriptor;
  }

  /// Whether a descriptor is registered for [T].
  bool isRegistered<T extends ZorphyEntityBase<Object?>>() =>
      _registrations.containsKey(T);

  /// Every registered entity type, in registration order.
  Iterable<Type> get registeredTypes => _registrations.keys;
}

/// The private typed registration adapter (issue #2223, requirement 6).
///
/// A non-generic base holds the heterogeneous map; the generic subclass carries
/// the descriptor at its real type [T], so the only narrowing is the single
/// `as _Registration<T>` inside [ZfaTypeRegistry] — no `dynamic` payload and no
/// per-operation descriptor cast escapes the registry.
sealed class _Registration {
  const _Registration();
}

final class _TypedRegistration<T extends ZorphyEntityBase<Object?>>
    extends _Registration {
  const _TypedRegistration(this.descriptor);

  final ZorphyEntityDescriptor<T> descriptor;
}
