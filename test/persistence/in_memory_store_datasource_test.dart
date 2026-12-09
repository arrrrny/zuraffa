// Paired test for `lib/src/persistence/in_memory_store_datasource.dart` (ZFA-003,
// issue #2327). The emitted adapter is byte-locked generator output, so the
// behaviour is pinned from outside it: the shared adapter contract plus the
// parts of the contract this delivery mechanism owns.

import 'package:test/test.dart';
import 'package:zuraffa/zuraffa.dart';

import 'fixtures/persistence_fixture.dart';
import 'persistence_adapter_cases.dart';

void main() {
  group('InMemoryStoreDataSource', () {
    runAdapterContract<InMemoryStoreDataSource<Product>>(
      durable: false,
      // The in-memory adapter owns no rows driver: its constructor takes the
      // store and the descriptor only.
      build: (store, descriptor, rows) =>
          InMemoryStoreDataSource<Product>(store, descriptor),
      calls: (adapter) => adapter,
      query: (adapter, {where}) => adapter.query(where: where),
      watch: (adapter, {where}) => adapter.watch(where: where),
      dispose: (adapter) => adapter.dispose(),
    );
  });
}
