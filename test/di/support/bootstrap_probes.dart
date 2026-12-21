import 'package:zuraffa/zuraffa.dart';

/// A marker-only entity, enough to parameterize [ZfaStoreAdapter].
///
/// `toWire` is not a member of the archetype base (it is deliberately
/// memberless so a part generated before it keeps compiling, zorphy #1041):
/// a part that carries a wire form declares `ZorphyBoundedWireEncodable`, and
/// so does this probe. It carries no field, so its wire form is an empty map.
final class ProbeEntity
    implements ZorphyEntityBase<Object>, ZorphyBoundedWireEncodable {
  @override
  Map<String, Object?> toWire({int depth = 0, int maxDepth = 64}) =>
      const <String, Object?>{};
}

/// The descriptor stub the container keys a registered adapter by: it reads
/// only `typeName`, and the probe entity carries no schema of its own.
final class ProbeDescriptor implements ZorphyEntityDescriptor<ProbeEntity> {
  const ProbeDescriptor();

  @override
  String get typeName => 'Probe';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A store adapter that serves a fixed batch and records what the bootstrap
/// did to it.
///
/// Only [load] and [dispose] are exercised by the bootstrap; every other
/// member of [ZfaStoreAdapter] is forwarded to [noSuchMethod]. The optional
/// knobs are the ones the bootstrap suites need: [failure] refuses hydration,
/// [clock] charges the hydration to a virtual clock, and [log], [name] and
/// [disposeError] record and script disposal.
final class ProbeHydrationAdapter implements ZfaStoreAdapter<ProbeEntity> {
  ProbeHydrationAdapter(
    this._entities, {
    this.failure,
    this.clock,
    this.log,
    this.name = 'adapter',
    this.disposeError,
  });

  final List<ProbeEntity> _entities;
  final AppFailure? failure;
  final ZfaVirtualClock? clock;
  final List<String>? log;
  final String name;
  final Object? disposeError;
  int loads = 0;
  int disposes = 0;

  @override
  ZorphyEntityDescriptor<ProbeEntity> get descriptor => const ProbeDescriptor();

  @override
  Future<Result<List<ProbeEntity>, AppFailure>> load() async {
    loads++;
    clock?.advance(const Duration(seconds: 5));
    final refused = failure;
    if (refused != null) {
      return Result<List<ProbeEntity>, AppFailure>.err(refused);
    }
    return Result<List<ProbeEntity>, AppFailure>.ok(_entities);
  }

  @override
  Future<void> dispose() async {
    disposes++;
    log?.add('dispose:$name');
    final error = disposeError;
    if (error != null) {
      throw error;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
