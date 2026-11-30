import 'package:zorphy_annotation/zorphy_annotation.dart';

/// A typed query over an entity [T], built directly on the generated
/// `<Entity>Fields` [ZorphyField] descriptors (v8, ZFA-008).
///
/// A [ZfaQuery] carries typed [ZorphyFilter] predicates and [ZorphySort]
/// orderings — `ProductFields.price.lessThan(100)`,
/// `ProductFields.price.asc()` — and replaces the legacy untyped `QueryParams`
/// / `FilterConverter` / `SortConverter` surface. A store evaluates it in
/// memory through [ZorphyFilter.matches] / [ZorphySort.compare]; a remote
/// datasource serializes it through [toWire], whose `where`/`orderBy` lists are
/// the predicates' own wire maps.
///
/// ```dart
/// final query = ZfaQuery<Product>(
///   where: [ProductFields.price.lessThan(100), ProductFields.inStock.equals(true)],
///   orderBy: [ProductFields.price.asc()],
/// );
/// ```
final class ZfaQuery<T extends ZorphyEntityBase<Object?>> {
  /// Creates a query with the given [where] predicates and [orderBy] orderings.
  ///
  /// Both lists are copied into unmodifiable snapshots, so a caller mutating
  /// the list it passed in cannot change the query afterwards.
  ZfaQuery({List<ZorphyFilter<T>>? where, List<ZorphySort<T>>? orderBy})
    : where = List<ZorphyFilter<T>>.unmodifiable(where ?? const []),
      orderBy = List<ZorphySort<T>>.unmodifiable(orderBy ?? const []);

  /// The predicates every candidate must satisfy (logical AND).
  final List<ZorphyFilter<T>> where;

  /// The orderings applied in sequence.
  final List<ZorphySort<T>> orderBy;

  /// Whether [candidate] satisfies every [where] predicate.
  ///
  /// An empty [where] matches everything.
  bool matches(T candidate) {
    for (final filter in where) {
      if (!filter.matches(candidate)) return false;
    }
    return true;
  }

  /// The comparator [orderBy] defines: the orderings are evaluated in list
  /// order and the first nonzero result wins, so every ordering stays
  /// effective on ties — repeated per-ordering sorts would depend on
  /// `List.sort` being stable, which Dart does not guarantee.
  int compareBy(T a, T b) {
    for (final order in orderBy) {
      final comparison = order.compare(a, b);
      if (comparison != 0) return comparison;
    }
    return 0;
  }

  /// Orders [items] by [orderBy], preserving input order when [orderBy] is
  /// empty.
  List<T> sort(Iterable<T> items) {
    final result = items.toList();
    if (orderBy.isEmpty) return result;
    return result..sort(compareBy);
  }

  /// The JSON-compatible wire form: `{'where': [...], 'orderBy': [...]}`.
  Map<String, Object?> toWire() => {
    'where': <Object?>[for (final filter in where) filter.toWire()],
    'orderBy': <Object?>[for (final order in orderBy) order.toWire()],
  };
}
