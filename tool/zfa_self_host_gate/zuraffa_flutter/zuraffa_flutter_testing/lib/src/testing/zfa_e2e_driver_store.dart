part of 'zfa_e2e_driver.dart';

/// What the driver needs to know about one store type.
///
/// [name] is the type name the app registers the store under,
/// [encode] turns an entity into its wire map and [decode] turns a
/// wire map back into one.
final class ZfaE2eStore<T> {
  const ZfaE2eStore({
    required this.name,
    required this.encode,
    required this.decode,
  });

  /// The registered type name.
  final String name;

  /// Entity to wire.
  final Map<String, Object?> Function(T value) encode;

  /// Wire to entity.
  final T Function(Map<String, Object?> wire) decode;

  /// A store descriptor over a generated entity descriptor.
  ///
  /// Decoding is strict: a wire map the entity does not accept
  /// throws a [ZfaE2eProtocolError] carrying the boundary
  /// violations, never a raw `TypeError`.
  static ZfaE2eStore<E> fromDescriptor<E extends ZorphyEntityBase<Object?>>(
    ZorphyEntityDescriptor<E> descriptor,
  ) {
    return ZfaE2eStore<E>(
      name: descriptor.typeName,
      encode: descriptor.toWire,
      decode: (wire) {
        final decoded = descriptor.fromWire(wire, mode: ZorphyWireMode.strict);
        return switch (decoded) {
          BoundaryOk<E>(:final value) => value,
          BoundaryErr<E>(:final violations) => throw ZfaE2eProtocolError(
            descriptor.typeName,
            wire,
            detail: 'boundary violations: $violations',
          ),
        };
      },
    );
  }
}

/// The UI plane of a [ZfaE2eDriver].
abstract interface class ZfaE2eUi {
  /// The current UI tree, rooted at the app's root contract.
  Future<ZfaE2eNode> tree();

  /// The difference between [before] (default: the last tree read)
  /// and the current tree.
  Future<ZfaE2eTreeDiff> diff({ZfaE2eNode? before});

  /// Waits until [contractId] is present, or fails with
  /// [ZfaE2eTimeout].
  Future<ZfaE2eNode> waitFor(
    String contractId, {
    Duration timeout = const Duration(seconds: 10),
  });

  /// The resolved text of [contractId], or `null`.
  Future<String?> readText(String contractId);

  /// Taps [contractId].
  Future<void> tap(String contractId);

  /// Types [text] into [contractId].
  Future<void> enterText(String contractId, String text);

  /// Toggles [contractId].
  Future<void> toggle(String contractId);

  /// Selects [option] on [contractId].
  Future<void> select(String contractId, String option);

  /// Scrolls [contractId] into view.
  Future<void> scrollTo(String contractId);

  /// Waits until the UI has no scheduled frames or running
  /// transitions.
  Future<void> waitIdle();
}

/// The one E2E test API both backends implement.
abstract interface class ZfaE2eDriver {
  /// The UI plane.
  ZfaE2eUi get ui;

  /// What the app exposes right now: route, store types, intents,
  /// streams, whether a UI hook is attached, and any pending tasks
  /// it reports.
  Future<Map<String, Object?>> describe();

  /// Upserts [entities] into the store [descriptor] names,
  /// answering the number of records written.
  Future<int> seedStore<T>(ZfaE2eStore<T> descriptor, Iterable<T> entities);

  /// The store records matching the query, decoded through
  /// [descriptor].
  Future<List<T>> queryStore<T>(
    ZfaE2eStore<T> descriptor, {
    List<Map<String, Object?>> where = const <Map<String, Object?>>[],
    List<Map<String, Object?>> orderBy = const <Map<String, Object?>>[],
    int? limit,
    int? offset,
  });

  /// Dispatches one intent.
  ///
  /// [intent] is an intent name (with [arguments]) or an
  /// already-built `{intent: …, arguments: {…}}` request, which
  /// wins over [arguments].
  Future<Map<String, Object?>> dispatch(
    Object intent, {
    Map<String, Object?> arguments = const <String, Object?>{},
  });

  /// Navigates to the route [route].
  Future<void> navigate(
    String route, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
  });

  /// Waits until no durable task is incomplete, optionally only
  /// [taskName].
  Future<void> waitForTaskIdle({
    String? taskName,
    Duration timeout = const Duration(seconds: 30),
  });

  /// Releases the backend's resources.
  Future<void> close();
}
