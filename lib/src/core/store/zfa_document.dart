import 'package:zorphy_annotation/zorphy_annotation.dart';

/// One entity held by a [ZfaStore], keyed by its principal key (v8, ZFA-008).
///
/// A [ZfaDocument] pairs the entity value [T] with the original principal-key
/// object the store indexed it under and the descriptor's type name, so a query
/// result or a `preview` overlay carries its identity without re-reading the key
/// from a possibly-erased value.
///
/// The key is the **original** principal-key object, never its `String`
/// rendering (issue #2223): two legal keys that render the same (`1` and
/// `'1'`) stay distinct documents, and a caller that stored an `int` key reads
/// it back as the same `int`. v8 drops the lossy `String id` of the initial
/// implementation on purpose — a `toString()` identity silently merges keys
/// that were never equal.
///
/// ```dart
/// final doc = store.upsert(product);
/// print(doc.key);   // the original principal key (e.g. 'sku-1')
/// print(doc.value); // the Product
/// ```
final class ZfaDocument<T extends ZorphyEntityBase<Object?>> {
  /// Creates a document for [value] under [key].
  const ZfaDocument({
    required this.key,
    required this.value,
    required this.typeName,
  });

  /// The original principal-key object this document is stored under.
  final Object key;

  /// The entity value.
  final T value;

  /// The descriptor's clean type name (e.g. `'Product'`).
  final String typeName;

  @override
  String toString() => 'ZfaDocument<$typeName>($key)';
}
