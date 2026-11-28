import 'package:zorphy_annotation/zorphy_annotation.dart';

/// One entity held by a [ZfaStore], keyed by its principal key (v8, ZFA-008).
///
/// A [ZfaDocument] pairs the entity value [T] with the principal key the
/// store indexed it under and the descriptor's type name, so a query result or
/// a `preview` overlay carries its identity without re-reading the key from a
/// possibly-erased value.
///
/// ```dart
/// final doc = store.upsert(product);
/// print(doc.id);    // the principal key
/// print(doc.value); // the Product
/// ```
final class ZfaDocument<T extends ZorphyEntityBase<Object?>> {
  /// Creates a document for [value] under [id].
  const ZfaDocument({
    required this.id,
    required this.value,
    required this.typeName,
  });

  /// The principal key this document is stored under.
  final String id;

  /// The entity value.
  final T value;

  /// The descriptor's clean type name (e.g. `'Product'`).
  final String typeName;

  @override
  String toString() => 'ZfaDocument<$typeName>($id)';
}
