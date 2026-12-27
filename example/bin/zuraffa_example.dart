import 'dart:io';

import 'package:zuraffa_example/src/checks_bootstrap_and_store.dart';
import 'package:zuraffa_example/src/checks_durable.dart';
import 'package:zuraffa_example/src/checks_links.dart';
import 'package:zuraffa_example/src/checks_providers.dart';
import 'package:zuraffa_example/src/checks_runtime.dart';
import 'package:zuraffa_example/src/checks_sync.dart';
import 'package:zuraffa_example/src/checks_testing.dart';
import 'package:zuraffa_example/src/example_harness.dart';

Future<void> main() async {
  final runner = ExampleRunner();

  await runner.runReq(
    'REQ-01',
    'Version, Re-exports & DI Bootstrap',
    checkReq01VersionReexportsAndBootstrap,
  );
  await runner.runReq(
    'REQ-02',
    'Core Service Providers',
    checkReq02ServiceProviders,
  );
  await runner.runReq(
    'REQ-03',
    'File Rows & Key-Value Providers',
    checkReq03FileRowsAndKv,
  );
  await runner.runReq(
    'REQ-04',
    'Durable Storage Backends (JSONL & SQLite)',
    checkReq04DurableStorage,
    workaroundIssue: 'arrrrny/zuraffa_codegen#1964',
  );
  await runner.runReq(
    'REQ-05',
    'Store Data Sources & WAL Recovery',
    checkReq05StoreDataSourcesAndWal,
  );
  await runner.runReq(
    'REQ-06',
    'Cross-Boundary Link Adapters',
    checkReq06LinkAdapters,
  );
  await runner.runReq(
    'REQ-07',
    'Runtime Providers & Isolate Compute Pool',
    checkReq07RuntimeProviders,
  );
  await runner.runReq(
    'REQ-08',
    'Sync Transports & Coordinator',
    checkReq08SyncTransportsAndCoordinator,
  );
  await runner.runReq(
    'REQ-09',
    'Fault Injectors & Lease Stealer',
    checkReq09FaultInjectorsAndLeaseStealer,
  );
  await runner.runReq(
    'REQ-10',
    'Proof Harness Builder, Refresh Cycle, Diff Gate & X-Ray',
    checkReq10ProofRefreshDiffAndXray,
  );

  stdout.writeln(
    'Summary: ${runner.passed} pass, ${runner.workarounds} workaround, '
    '${runner.blocked} blocked, ${runner.failed} failed',
  );
  if (runner.failed > 0) {
    await stderr.flush();
    await stdout.flush();
    // WORKAROUND(durable-owner-socket-hang): https://github.com/arrrrny/zuraffa_codegen/issues/1964 — .workarounds/durable-owner-socket-hang/workaround.md
    exit(1);
  }
  stdout.writeln('ALL CHECKS PASSED');
  await stdout.flush();
  // WORKAROUND(durable-owner-socket-hang): https://github.com/arrrrny/zuraffa_codegen/issues/1964 — .workarounds/durable-owner-socket-hang/workaround.md
  exit(0);
}
