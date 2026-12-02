/// Standard behavioral capability metadata (issue #2304).
///
/// Pairs a pure-Dart domain service contract (`serviceType`) with its concrete
/// driver provider (`providerType`) under a canonical capability `name` and
/// `driver` tag, so generators and DI bootstraps can discover and wire
/// standard adapters deterministically without reflection.
class ZfaCapabilityDescriptor {
  /// A capability descriptor pairing [serviceType] with [providerType].
  const ZfaCapabilityDescriptor({
    required this.name,
    required this.serviceType,
    required this.providerType,
    required this.driver,
  });

  /// Canonical capability identifier (e.g. `'clock.system'`).
  final String name;

  /// The domain service interface `Type`.
  final Type serviceType;

  /// The concrete driver provider `Type`.
  final Type providerType;

  /// Driver tag (e.g. `'system'`, `'virtual'`, `'uuid_v7'`, `'sha256'`).
  final String driver;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ZfaCapabilityDescriptor &&
          other.name == name &&
          other.serviceType == serviceType &&
          other.providerType == providerType &&
          other.driver == driver;

  @override
  int get hashCode => Object.hash(name, serviceType, providerType, driver);

  @override
  String toString() =>
      'ZfaCapabilityDescriptor($name: $serviceType -> $providerType [$driver])';
}
