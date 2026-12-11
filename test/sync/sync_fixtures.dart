import 'package:zuraffa/zuraffa.dart';
import 'package:zuraffa_core/durable.dart';

import '../repository/fixtures/domain/entities/listing/listing.dart';
import '../repository/fixtures/domain/entities/workout/workout.dart';

/// A fixed instant, so retry stamps and due reads are exact values in every
/// assertion instead of a moving wall clock.
const int syncNowMillis = 1700000000000;

/// The coordinator key of the Listing outbox.
const String listingEntity = 'Listing';

/// The coordinator key of the Workout outbox.
const String workoutEntity = 'Workout';

/// The enqueue key for a Listing: the kernel encodes a composite key map.
Map<String, Object?> listingKey(String sellerId, String sku) =>
    <String, Object?>{'sellerId': sellerId, 'sku': sku};

/// The generated key record a composite Listing identity decodes to.
///
/// `zuraffa_core#276` makes the descriptor the outbox's single key codec, so a
/// decoded composite key is this record (structural equality), not the
/// components map the canonical-string workaround existed for.
ListingKey listingKeyIdentity(String sellerId, String sku) =>
    (sellerId: sellerId, sku: sku);

/// An outbox over the composite-key [Listing] fixture.
///
/// The descriptor is the single key codec: a composite key decodes to its
/// generated key record, whose structural equality is what makes a remote map
/// keyed by an equal-but-distinct record match.
ZfaSyncOutbox<Listing, Object> newListingOutbox({
  ZfaOutboxStorage? storage,
  ZfaConflictStrategy conflictStrategy = ZfaConflictStrategy.failOnConflict,
}) {
  return ZfaSyncOutbox<Listing, Object>(
    storage: storage ?? InMemoryOutboxStorage(),
    codec: zfaDescriptorOutboxCodec<Listing, Object>(
      Listing.descriptor,
      patchFromWire: ListingPatch.fromWire,
    ),
    conflictStrategy: conflictStrategy,
    createdAtMillis: () => syncNowMillis,
  );
}

/// An outbox over the scalar-key [Workout] fixture.
ZfaSyncOutbox<Workout, String> newWorkoutOutbox({
  ZfaOutboxStorage? storage,
  ZfaConflictStrategy conflictStrategy = ZfaConflictStrategy.remoteWins,
}) {
  return ZfaSyncOutbox<Workout, String>(
    storage: storage ?? InMemoryOutboxStorage(),
    codec: zfaDescriptorOutboxCodec<Workout, String>(
      Workout.descriptor,
      patchFromWire: WorkoutPatch.fromWire,
    ),
    conflictStrategy: conflictStrategy,
    createdAtMillis: () => syncNowMillis,
  );
}

/// A worker over [outbox], draining through [transport] at [nowMs].
/// The coordinator's unit: an outbox paired with the worker draining it, so a
/// registration can never name a worker whose queue it does not carry.
ZfaSyncRegistration<Workout, String> newWorkoutRegistration({
  required ZfaSyncOutbox<Workout, String> outbox,
  required ZfaSyncTransport<Workout, String> transport,
  ZfaSyncDrainPolicy policy = const ZfaSyncDrainPolicy.manual(),
  int? pageSize,
  int nowMs = syncNowMillis,
}) => ZfaSyncRegistration<Workout, String>(
  worker: newWorkoutWorker(
    outbox: outbox,
    transport: transport,
    policy: policy,
    pageSize: pageSize,
    nowMs: nowMs,
  ),
  outbox: outbox,
);

ZfaSyncWorker<Workout, String> newWorkoutWorker({
  required ZfaSyncOutbox<Workout, String> outbox,
  required ZfaSyncTransport<Workout, String> transport,
  ZfaSyncDrainPolicy policy = const ZfaSyncDrainPolicy.manual(),
  int? pageSize,
  int nowMs = syncNowMillis,
}) {
  return ZfaSyncWorker<Workout, String>(
    outbox: outbox,
    clock: VirtualClockProvider(nowMs),
    transport: transport,
    policy: policy,
    pageSize: pageSize,
  );
}

/// A worker over [outbox], draining through [transport] at [nowMs].
ZfaSyncRegistration<Listing, Object> newListingRegistration({
  required ZfaSyncOutbox<Listing, Object> outbox,
  required ZfaSyncTransport<Listing, Object> transport,
  ZfaSyncDrainPolicy policy = const ZfaSyncDrainPolicy.manual(),
  int? pageSize,
  int nowMs = syncNowMillis,
}) => ZfaSyncRegistration<Listing, Object>(
  worker: newListingWorker(
    outbox: outbox,
    transport: transport,
    policy: policy,
    pageSize: pageSize,
    nowMs: nowMs,
  ),
  outbox: outbox,
);

ZfaSyncWorker<Listing, Object> newListingWorker({
  required ZfaSyncOutbox<Listing, Object> outbox,
  required ZfaSyncTransport<Listing, Object> transport,
  ZfaSyncDrainPolicy policy = const ZfaSyncDrainPolicy.manual(),
  int? pageSize,
  int nowMs = syncNowMillis,
}) {
  return ZfaSyncWorker<Listing, Object>(
    outbox: outbox,
    clock: VirtualClockProvider(nowMs),
    transport: transport,
    policy: policy,
    pageSize: pageSize,
  );
}
