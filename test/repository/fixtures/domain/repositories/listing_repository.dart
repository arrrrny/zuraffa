import 'package:zuraffa/zuraffa.dart';

import '../entities/listing/listing.dart';

abstract interface class ListingRepository {
  Future<Result<Listing, AppFailure>> getById(String id, ZfaContext ctx);
  Future<Result<List<Listing>, AppFailure>> query(
    ZfaQuery<Listing> query,
    ZfaContext ctx,
  );
  Stream<Result<List<Listing>, AppFailure>> watch(
    ZfaQuery<Listing> query,
    ZfaContext ctx,
  );
  Future<Result<Listing, AppFailure>> save(Listing entity, ZfaContext ctx);
  Future<Result<Listing, AppFailure>> patch(
    String id,
    ZorphyPatch<Listing> delta,
    ZfaContext ctx,
  );
  Future<Result<void, AppFailure>> delete(String id, ZfaContext ctx);
}
