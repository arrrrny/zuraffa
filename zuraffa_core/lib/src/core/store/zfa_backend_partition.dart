import 'package:zorphy_annotation/zorphy_annotation.dart';

import '../context/zfa_context.dart';
import 'zfa_document.dart';
import 'zfa_query.dart';
import 'zfa_store.dart';
import 'zfa_type_registry.dart';

/// A mock-first partition over a [ZfaStore] for one entity type [T] (v8,
/// ZFA-014).
///
/// A `Mock<Entity>DataSource` reads and writes through a [ZfaBackend] instead
/// of a private entity map: [seed] populates the partition from generated
/// `<Entity>MockData`, [query] evaluates a typed [ZfaQuery], [upsert] writes a
/// document, and [applyPatch] replaces one. Every operation is a thin view over
/// the owning [ZfaStore] — there is **no standalone map** and **no `mockito`
/// dependency**; the store is the single source of truth, so a mutation through
/// the backend is immediately visible to a later [query] through the store and
/// to any other backend over the same type.
///
/// This primitive owns **query visibility only**, not reactive delivery: a
/// committed write is seen by the next [query], but no change event is emitted
/// and [ZfaDocument] is immutable, so a reader holding an earlier document keeps
/// that snapshot. Reactive push (streams/listeners) is a later layer's concern;
/// a repository that needs it subscribes above this backend.
///
/// The `MockScenarioPolicy` a scenario replays names which behaviour a mock
/// exercises; [decodeScenarioPayload] routes a `corruptBoundary` payload through
/// the registered descriptor's `fromWire` trust boundary, so a malformed wire
/// map becomes a [ZorphyBoundaryResult] instead of throwing.
///
/// ```dart
/// final backend = store.backend<Product>();
/// backend.seed(ProductMockData.list(count: 10));
/// final cheap = backend.query(
///   ZfaQuery<Product>(where: [ProductFields.price.lessThan(100)]),
/// );
/// backend.applyPatch('sku-1', ProductPatch.withPrice(9.99));
/// ```
final class ZfaBackend<T extends ZorphyEntityBase<Object?>> {
  /// Creates a backend over [store] for entity type [T].
  const ZfaBackend(this._store, this._registry);

  final ZfaStore _store;
  final ZfaTypeRegistry _registry;

  /// Populates the partition from [values], upserting each in iteration order.
  ///
  /// When [ctx] is given its cancellation is observed **before** any write, so
  /// a cancelled scope seeds nothing — the same cooperative contract the chord
  /// runtime uses everywhere else.
  void seed(Iterable<T> values, {ZfaContext? ctx}) {
    ctx?.cancellation.throwIfCancelled();
    for (final value in values) {
      _store.upsert<T>(value);
    }
  }

  /// Every document matching [query], ordered by its [ZfaQuery.orderBy].
  List<ZfaDocument<T>> query(ZfaQuery<T> query) => _store.query<T>(query);

  /// Stores [value], returning the [ZfaDocument] it is indexed under.
  ZfaDocument<T> upsert(T value) => _store.upsert<T>(value);

  /// Applies [patch] to the stored entity [key], returning the updated
  /// document.
  ZfaDocument<T> applyPatch(Object key, ZorphyPatch<T> patch) =>
      _store.applyPatch<T>(key, patch);

  /// Decodes [raw] at the registered descriptor's `fromWire` trust boundary.
  ///
  /// A malformed map decodes to a [BoundaryErr] rather than throwing, so a
  /// caller can hand a raw wire map to any scenario and branch on the
  /// [ZorphyBoundaryResult]. The [MockScenarioPolicy] a scenario replays names
  /// which behaviour a mock exercises; the decode itself is the same safe
  /// boundary path for every scenario, so no policy argument is taken here.
  ZorphyBoundaryResult<T> decodeScenarioPayload(Map<String, Object?> raw) {
    final descriptor = _registry.resolve<T>();
    return descriptor.fromWire(raw);
  }
}
