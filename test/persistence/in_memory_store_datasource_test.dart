import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import '../repository/fixtures/domain/entities/workout/workout.dart';

/// The adapter surface maps the issue's verbs onto the real API: put ->
/// [InMemoryStoreDataSource.upsert], get -> [read]/[readAll], delete ->
/// [delete], and clear -> deleting every key (the adapter exposes no bulk
/// clear). Generated entities are immutable, so the element-level defensive
/// copy is the unmodifiable [readAll] collection plus immutable values; the
/// test asserts the returned views cannot mutate the store.
void main() {
  late ZfaStore store;
  late InMemoryStoreDataSource<Workout> adapter;

  setUp(() {
    store = ZfaStore(registry: ZfaTypeRegistry());
    adapter = InMemoryStoreDataSource<Workout>(store, Workout.descriptor);
  });

  tearDown(() => store.dispose());

  test('put/get/delete/clear enforce defensive copy isolation so mutating '
      'returned object does not mutate store', () async {
    // put
    final put = await adapter.upsert(const Workout.fromTrusted(id: 'a'));
    expect(put.isOk, isTrue, reason: put.errorOrNull?.message);

    // get
    final got = await adapter.read('a');
    expect(got.isOk, isTrue, reason: got.errorOrNull?.message);
    expect(got.valueOrNull, isA<Workout>());
    expect(got.valueOrNull!.id, 'a');

    final all = await adapter.readAll();
    expect(all.valueOrNull, hasLength(1));

    // Defensive copy: the returned collection is unmodifiable, so mutating it
    // cannot reach the store, and the store still holds the original.
    final list = all.valueOrNull!;
    expect(
      () => list.add(const Workout.fromTrusted(id: 'b')),
      throwsUnsupportedError,
    );
    expect(() => list.removeAt(0), throwsUnsupportedError);
    expect(
      () => list[0] = const Workout.fromTrusted(id: 'c'),
      throwsUnsupportedError,
    );
    final afterAttempt = await adapter.readAll();
    expect(afterAttempt.valueOrNull, hasLength(1));
    expect(afterAttempt.valueOrNull!.single.id, 'a');

    // Generated entities are immutable: deriving a modified copy leaves the
    // stored value untouched.
    final derived = got.valueOrNull!.copyWith(id: 'z');
    expect(derived.id, 'z');
    final stillStored = await adapter.read('a');
    expect(stillStored.valueOrNull!.id, 'a');

    // delete
    final deleted = await adapter.delete('a');
    expect(deleted.isOk, isTrue);
    expect(deleted.valueOrNull, isTrue);
    expect((await adapter.read('a')).valueOrNull, isNull);
    expect((await adapter.delete('a')).valueOrNull, isFalse);

    // clear (delete-all): emptying through delete leaves the store empty and
    // every read null; the isolation holds across the removals.
    expect(
      (await adapter.upsert(const Workout.fromTrusted(id: 'b'))).isOk,
      isTrue,
    );
    expect(
      (await adapter.upsert(const Workout.fromTrusted(id: 'c'))).isOk,
      isTrue,
    );
    expect((await adapter.delete('b')).valueOrNull, isTrue);
    expect((await adapter.delete('c')).valueOrNull, isTrue);
    final empty = await adapter.readAll();
    expect(empty.valueOrNull, isEmpty);
    expect((await adapter.read('b')).valueOrNull, isNull);
    expect((await adapter.read('c')).valueOrNull, isNull);
  });
}
