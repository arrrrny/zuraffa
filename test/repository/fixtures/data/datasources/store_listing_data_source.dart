import 'dart:async';

import 'package:zorphy_annotation/zorphy_annotation.dart';
import 'package:zuraffa_core/zuraffa_core.dart';

import '../../domain/entities/listing/listing.dart';
import '../../domain/repositories/listing_repository.dart';

/// The store-bound `Listing` repository: every read and write
/// answers through a `ZfaStoreAdapter<Listing>`, so the app
/// chooses the mechanism and the repository never names one.
final class StoreListingDataSource implements ListingRepository {
  StoreListingDataSource(this.adapter, {ZfaSyncOutbox<Listing, Object>? outbox})
    : _outbox = outbox;

  final ZfaStoreAdapter<Listing> adapter;

  final ZfaSyncOutbox<Listing, Object>? _outbox;

  final StreamController<void> _changes = StreamController<void>.broadcast();

  @override
  Future<Result<Listing, AppFailure>> getById(String id, ZfaContext ctx) async {
    final result = await adapter.read(id);
    switch (result) {
      case Ok(:final value):
        if (value != null) {
          return Result<Listing, AppFailure>.ok(value);
        }
        return Result<Listing, AppFailure>.err(
          AppFailure.notFound(
            message: 'No Listing is stored under $id',
            code: 'store.missing',
          ),
        );
      case Err(:final failure):
        return Result<Listing, AppFailure>.err(failure);
    }
  }

  @override
  Future<Result<List<Listing>, AppFailure>> query(
    ZfaQuery<Listing> query,
    ZfaContext ctx,
  ) async {
    return _snapshot(query);
  }

  @override
  Stream<Result<List<Listing>, AppFailure>> watch(
    ZfaQuery<Listing> query,
    ZfaContext ctx,
  ) {
    final controller = StreamController<Result<List<Listing>, AppFailure>>();
    late final StreamSubscription<void> subscription;
    controller.onListen = () {
      subscription = _changes.stream.listen(
        (_) => controller.add(_snapshot(query)),
        onDone: () {
          controller.close();
        },
      );
      controller.add(_snapshot(query));
    };
    controller.onCancel = () => subscription.cancel();
    return controller.stream;
  }

  @override
  Future<Result<Listing, AppFailure>> save(
    Listing entity,
    ZfaContext ctx,
  ) async {
    final key = Listing.descriptor.zfaPrincipalKeyOf(entity);
    final previous = await adapter.read(key);
    final Listing? prior;
    switch (previous) {
      case Ok(:final value):
        prior = value;
      case Err(:final failure):
        return Result<Listing, AppFailure>.err(failure);
    }
    final saved = await adapter.upsert(entity);
    switch (saved) {
      case Ok(:final value):
        final outbox = _outbox;
        if (prior != null && outbox != null) {
          try {
            await outbox.enqueue(
              key,
              ListingPatch.diff(prior, value),
              requestId: ctx.traceId,
              context: ctx,
            );
          } on Object catch (error, stackTrace) {
            // The row landed but the outbox did not: restore the row so the
            // next save reads the same prior and enqueues the same delta,
            // instead of committing a change no outbox entry carries.
            await adapter.upsert(prior);
            return Result<Listing, AppFailure>.err(
              AppFailure.from(error, stackTrace),
            );
          }
        }
        _notify();
        return Result<Listing, AppFailure>.ok(value);
      case Err(:final failure):
        return Result<Listing, AppFailure>.err(failure);
    }
  }

  @override
  Future<Result<Listing, AppFailure>> patch(
    String id,
    ZorphyPatch<Listing> delta,
    ZfaContext ctx,
  ) async {
    final result = await adapter.patch(id, delta);
    switch (result) {
      case Ok(:final value):
        final outbox = _outbox;
        if (outbox != null) {
          try {
            await outbox.enqueue(
              id,
              delta,
              requestId: ctx.traceId,
              context: ctx,
            );
          } on Object catch (error, stackTrace) {
            _notify();
            return Result<Listing, AppFailure>.err(
              AppFailure.from(error, stackTrace),
            );
          }
        }
        _notify();
        return Result<Listing, AppFailure>.ok(value);
      case Err(:final failure):
        return Result<Listing, AppFailure>.err(failure);
    }
  }

  @override
  Future<Result<void, AppFailure>> delete(String id, ZfaContext ctx) async {
    final result = await adapter.delete(id);
    switch (result) {
      case Ok():
        _notify();
        return Result<void, AppFailure>.ok(null);
      case Err(:final failure):
        return Result<void, AppFailure>.err(failure);
    }
  }

  Result<List<Listing>, AppFailure> _snapshot(ZfaQuery<Listing> query) {
    try {
      return Result<List<Listing>, AppFailure>.ok(query.all());
    } on Object catch (error, stackTrace) {
      return Result<List<Listing>, AppFailure>.err(
        AppFailure.from(error, stackTrace),
      );
    }
  }

  void _notify() {
    if (_changes.isClosed) return;
    _changes.add(null);
  }

  Future<void> dispose() {
    return _changes.close();
  }
}
