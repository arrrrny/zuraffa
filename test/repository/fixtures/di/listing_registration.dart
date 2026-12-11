import 'package:zuraffa/zuraffa.dart'
    show
        ZfaContainer,
        SqliteStoreDataSource,
        PersistentStoreRows,
        ZfaSyncOutbox;

import '../data/datasources/store_listing_data_source.dart';
import '../domain/entities/listing/listing.dart';

/// Registers `Listing` with [container] and resolves its
/// `SqliteStoreDataSource<Listing>` adapter as the
/// store-bound data source the app injects.
///
/// The optional `outbox` enables the sync axis: every write
/// of the returned data source enqueues its delta through it.
Future<StoreListingDataSource> registerListing(
  ZfaContainer container, {
  required PersistentStoreRows rows,
  ZfaSyncOutbox<Listing, Object>? outbox,
}) async {
  container.registry.register(Listing.descriptor);
  final adapter = SqliteStoreDataSource<Listing>(
    container.requireStore(),
    Listing.descriptor,
    rows: rows,
  );
  final hydrated = await adapter.load();
  final failure = hydrated.errorOrNull;
  if (failure != null) {
    throw StateError(
      'Listing registration could not hydrate its store: ${failure.message}',
    );
  }
  return StoreListingDataSource(adapter, outbox: outbox);
}
