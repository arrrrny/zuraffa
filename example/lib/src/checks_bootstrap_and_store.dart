import 'dart:io';

import 'package:zuraffa/zuraffa.dart';

import 'example_harness.dart';
import 'sqlite_store_rows.dart';
import 'task_item/task_item.dart';

/// Reads `version:` from the repo root `pubspec.yaml` to verify facade parity.
String _readPubspecVersion() {
  final pubspec = File('../pubspec.yaml');
  if (!pubspec.existsSync()) {
    throw const ExampleAssertionError(
      '../pubspec.yaml not found from example/',
    );
  }
  for (final line in pubspec.readAsLinesSync()) {
    final trimmed = line.trim();
    if (trimmed.startsWith('version:')) {
      return trimmed.substring('version:'.length).trim();
    }
  }
  throw const ExampleAssertionError(
    'No version field found in ../pubspec.yaml',
  );
}

/// REQ-01: Facade version, core re-exports, and DI bootstrap.
Future<void> checkReq01VersionReexportsAndBootstrap() async {
  // 1. Version parity with pubspec.yaml.
  final pubspecVersion = _readPubspecVersion();
  checkEquals(version, packageVersion, 'version == packageVersion');
  checkEquals(version, pubspecVersion, 'version matches ../pubspec.yaml');

  // 2. Verify re-exported core & zorphy_annotation symbols resolve directly
  // from package:zuraffa/zuraffa.dart.
  final Result<String, AppFailure> sampleOk = const Ok<String, AppFailure>(
    'ok',
  );
  checkEquals(sampleOk.valueOrNull, 'ok', 're-exported Result/Ok');
  final ZorphyBoundaryResult<TaskItem> boundary = TaskItem.fromWire(
    <String, Object?>{'id': '1', 'title': 'Check', 'done': false},
  );
  check(boundary is BoundaryOk<TaskItem>, 're-exported BoundaryOk');
  final ZorphyBoundaryResult<TaskItem> badBoundary = TaskItem.fromWire(
    <String, Object?>{'id': 42, 'title': 'Bad', 'done': false},
    mode: ZorphyWireMode.strict,
  );
  check(badBoundary is BoundaryErr<TaskItem>, 're-exported BoundaryErr');
  final List<FieldViolation> violations =
      (badBoundary as BoundaryErr<TaskItem>).violations;
  check(violations.isNotEmpty, 're-exported FieldViolation');
  final ZorphyEntityDescriptor<TaskItem> descriptor = TaskItem.descriptor;
  final TaskItem entity = TaskItem.fromTrusted(
    id: '1',
    title: 'Check',
    done: false,
  );
  final ZorphyEntityBase<String> entityBase = entity;
  final PatchValue<String> patchVal = const PatchValue<String>.unchanged();
  final ZorphyPatch<TaskItem> patch = TaskItemPatch().withTitle('Updated');
  check(
    descriptor.typeName == 'TaskItem',
    're-exported ZorphyEntityDescriptor',
  );
  check(
    entity.principalKey == '1' && identical(entityBase, entity),
    're-exported ZorphyEntityBase',
  );
  check(patchVal.isUnchanged, 're-exported PatchValue');
  check(patch.isNotEmpty, 're-exported ZorphyPatch');
  // Reference annotation/interface re-export types at compile time.
  check(
    <Type>[
          ZorphyEntity,
          ZorphyBoundedWireEncodable,
          ZorphyFilter,
          ZorphyIntent,
          ZorphyIntentBase,
          ZorphyLens,
          ZorphyPatchWire,
          ZorphyState,
          ZorphyStateBase,
          ZfaStore,
        ].length ==
        10,
    're-exported symbol types resolve',
  );

  // 3. ZfaContainer.requireStore() before bootstrap throws ZfaMisuseError.
  final emptyContainer = ZfaContainer(
    registry: ZfaTypeRegistry(),
    store: null,
    outboxStorage: InMemoryOutboxStorage(),
    reactionBus: ZfaReactionBus(),
  );
  checkThrows<ZfaMisuseError>(
    emptyContainer.requireStore,
    'ZfaContainer.requireStore() before bootstrap',
  );
  await emptyContainer.dispose();

  // 4. ZuraffaBootstrap.run + ZfaStartupReport + child container isolation.
  final bootResult = await ZuraffaBootstrap.run(
    descriptors: <ZorphyEntityDescriptor>[TaskItem.descriptor],
    persistence: const ZfaPersistenceDescriptor.inMemory(),
  );
  check(
    bootResult.isOk,
    'ZuraffaBootstrap.run failed: ${bootResult.errorOrNull}',
  );
  final bootstrap = bootResult.valueOrNull!;
  final ZfaStartupReport report = bootstrap.startupReport;
  checkEquals(report.recoveredTasks, 0, 'ZfaStartupReport.recoveredTasks');
  checkEquals(report.failedRecoveries.length, 0, 'failedRecoveries empty');
  checkEquals(report.waitingTasks, 0, 'ZfaStartupReport.waitingTasks');

  final parent = bootstrap.container;
  parent.register<String>('parent-binding');
  final child = ZfaContainer.child(parent);
  checkEquals(
    child.resolve<String>(),
    'parent-binding',
    'child inherits parent',
  );
  child.register<String>('child-binding');
  checkEquals(
    child.resolve<String>(),
    'child-binding',
    'child shadows binding',
  );
  checkEquals(
    parent.resolve<String>(),
    'parent-binding',
    'parent binding untouched by child override',
  );
  check(
    identical(child.requireStore(), parent.requireStore()),
    'child follows parent store',
  );

  await child.dispose();
  await bootstrap.dispose();
  await bootstrap.dispose(); // idempotent double dispose
}

/// REQ-05: Store data sources & WAL corruption handling.
Future<void> checkReq05StoreDataSourcesAndWal() async {
  final item1 = TaskItem.fromTrusted(id: 't1', title: 'Alpha', done: false);
  final item2 = TaskItem.fromTrusted(id: 't2', title: 'Beta', done: true);

  ZfaStore newStore() =>
      ZfaStore(registry: ZfaTypeRegistry()..register(TaskItem.descriptor));

  Future<void> verifyCrud(
    String name,
    ZfaStoreAdapter<TaskItem> adapter,
  ) async {
    check((await adapter.upsert(item1)).isOk, '$name upsert item1');
    check((await adapter.upsert(item2)).isOk, '$name upsert item2');
    checkEquals((await adapter.read('t1')).valueOrNull, item1, '$name read t1');
    checkEquals(
      (await adapter.readAll()).valueOrNull?.length,
      2,
      '$name readAll',
    );
    final patched = await adapter.patch('t1', TaskItemPatch().withDone(true));
    checkEquals(patched.valueOrNull?.done, true, '$name patch done');
    final cas = await adapter.compareAndSet(
      't1',
      (current) => current?.done == true,
      (current) => current!.copyWith(title: 'Alpha*'),
    );
    checkEquals(cas.valueOrNull?.title, 'Alpha*', '$name compareAndSet');
    check((await adapter.delete('t2')).valueOrNull == true, '$name delete t2');
    checkEquals(
      (await adapter.readAll()).valueOrNull?.length,
      1,
      '$name readAll after delete',
    );
  }

  // 1. InMemoryStoreDataSource.
  final inMem = InMemoryStoreDataSource<TaskItem>(
    newStore(),
    TaskItem.descriptor,
  );
  await verifyCrud('InMemoryStoreDataSource', inMem);
  final badDecode = await inMem.decode(<String, Object?>{
    'id': 'x1',
    'title': 'Bad',
    'done': false,
    'unexpected': true,
  });
  check(badDecode.isErr, 'strict decode rejects unknown field with Err');
  await inMem.dispose();

  await withTempDir((dir) async {
    // 2. FileWalStoreDataSource (via FileWalRows as PersistentStoreRows).
    final PersistentStoreRows walRows = FileWalRows(
      directoryPath: '${dir.path}/wal',
    );
    final PersistentStoreDataSource<TaskItem> walDs =
        FileWalStoreDataSource<TaskItem>(
          newStore(),
          TaskItem.descriptor,
          rows: walRows,
        );
    await verifyCrud('FileWalStoreDataSource', walDs);
    await walDs.dispose();

    final walReopened = FileWalStoreDataSource<TaskItem>(
      newStore(),
      TaskItem.descriptor,
      rows: FileWalRows(directoryPath: '${dir.path}/wal'),
    );
    check((await walReopened.load()).isOk, 'FileWalStoreDataSource.load()');
    checkEquals(
      (await walReopened.read('t1')).valueOrNull?.title,
      'Alpha*',
      'FileWalStoreDataSource reopen persisted title',
    );
    checkEquals(
      (await walReopened.read('t2')).valueOrNull,
      null,
      'FileWalStoreDataSource reopen kept delete',
    );
    await walReopened.dispose();

    // 3. SqliteStoreDataSource (via SqliteStoreRows as PersistentStoreRows).
    final dbPath = '${dir.path}/store.db';
    final sqliteRows1 = SqliteStoreRows.open(dbPath);
    final sqliteDs = SqliteStoreDataSource<TaskItem>(
      newStore(),
      TaskItem.descriptor,
      rows: sqliteRows1,
    );
    await verifyCrud('SqliteStoreDataSource', sqliteDs);
    await sqliteDs.dispose();
    sqliteRows1.close();

    final sqliteRows2 = SqliteStoreRows.open(dbPath);
    final sqliteReopened = SqliteStoreDataSource<TaskItem>(
      newStore(),
      TaskItem.descriptor,
      rows: sqliteRows2,
    );
    check((await sqliteReopened.load()).isOk, 'SqliteStoreDataSource.load()');
    checkEquals(
      (await sqliteReopened.read('t1')).valueOrNull?.title,
      'Alpha*',
      'SqliteStoreDataSource reopen persisted title',
    );
    checkEquals(
      (await sqliteReopened.read('t2')).valueOrNull,
      null,
      'SqliteStoreDataSource reopen kept delete',
    );
    await sqliteReopened.dispose();
    sqliteRows2.close();

    // 4. WalCorruption surfaced on corrupt tail and corrupt interior line.
    final corruptDir = Directory('${dir.path}/corrupt_wal');
    final corruptRows = FileWalRows(directoryPath: corruptDir.path);
    await corruptRows.put('tasks', 'k1', <String, Object?>{'id': 'k1'});
    final segment = File('${corruptDir.path}/tasks.wal');
    segment.writeAsStringSync(
      '{"key":"k2","row":',
      mode: FileMode.append,
      flush: true,
    );
    final tailError = await checkThrowsAsync<WalCorruption>(
      () => corruptRows.rows('tasks'),
      'FileWalRows reports WalCorruption on torn tail',
    );
    check(tailError.tornTail, 'WalCorruption.tornTail is true for last line');
    checkEquals(tailError.lineNumber, 2, 'WalCorruption.lineNumber');

    // Appending repairs a torn tail while preserving committed records.
    await corruptRows.put('tasks', 'k2', <String, Object?>{'id': 'k2'});
    checkEquals(
      (await corruptRows.rows('tasks')).length,
      2,
      'FileWalRows repaired torn tail and kept earlier record',
    );

    // Interior corruption sets tornTail = false.
    segment.writeAsStringSync(
      'not-valid-json\n'
      '{"key":"k3","row":{"id":"k3"}}\n',
      mode: FileMode.append,
      flush: true,
    );
    final interiorError = await checkThrowsAsync<WalCorruption>(
      () => corruptRows.rows('tasks'),
      'FileWalRows reports WalCorruption on interior line',
    );
    check(
      !interiorError.tornTail,
      'WalCorruption.tornTail is false for interior line',
    );
  });
}
