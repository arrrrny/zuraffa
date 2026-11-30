import 'package:zorphy_annotation/zorphy_annotation.dart';

/// A typed toggle intent over one field of an entity [T] (v8, ZFA-008).
///
/// A [ZfaToggleIntent] names the entity's principal key [id], the typed
/// [ZorphyField] to set, and the target [value] — the intent a store applies
/// through `field.set(existing, value)`. It replaces the legacy untyped
/// `ToggleParams`, narrowing the field to the generated `<Entity>Fields`
/// descriptor and keeping the value strongly typed as [V].
///
/// ```dart
/// final toggle = ZfaToggleIntent<Product, bool>(
///   id: 'sku-1',
///   field: ProductFields.inStock,
///   value: true,
/// );
/// ```
final class ZfaToggleIntent<T extends ZorphyEntityBase<Object?>, V> {
  /// Creates a toggle intent for [field] on the entity keyed [id].
  const ZfaToggleIntent({
    required this.id,
    required this.field,
    required this.value,
  });

  /// The principal key of the entity to update.
  final String id;

  /// The typed field to set.
  final ZorphyField<T, V> field;

  /// The target value for the field.
  final V value;

  /// Applies this intent to [target], returning a copy with [field] set to
  /// [value].
  T applyTo(T target) => field.set(target, value);
}
