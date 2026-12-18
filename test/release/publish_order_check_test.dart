// Issue #2500: the 8.0.0-dev.49 line published zuraffa_core LAST
// (codegen 05:43Z -> ui 06:13Z -> zuraffa 06:26Z -> flutter 06:26Z ->
// core 06:36Z), so the facade went live against a kernel that was not.
// scripts/check_publish_order.sh is the guard the zuraffa stop of the
// release train runs before it mutates or publishes anything: every
// upstream stop must be RESOLVABLE on the registry at the same version.
//
// Graded black-box: the script runs against a stub `dart` on PATH, so no
// test touches pub.dev, the network or a real checkout.
import 'dart:io';

import 'package:test/test.dart';

// Answers `dart pub get` from STUB_RESOLVABLE (space-separated
// `<pkg>@<version>` entries), and records the probe in PROBE_LOG so a test
// can assert the chain is walked in train order.
const _fakeDart = r'''#!/usr/bin/env bash
if [ "$1 $2" != "pub get" ]; then
  echo "stub dart: unsupported: $*" >&2
  exit 2
fi
dep="$(sed -n '/^dependencies:/,$ p' pubspec.yaml \
  | sed -n 's/^  \([a-z_][a-z_0-9]*\): \^\?\([^ ]*\)$/\1@\2/p' | head -1)"
if [ -n "${PROBE_LOG:-}" ]; then printf '%s\n' "$dep" >> "$PROBE_LOG"; fi
case " ${STUB_RESOLVABLE:-} " in
  *" $dep "*) exit 0 ;;
esac
echo "Because $dep doesn't exist, version solving failed." >&2
exit 1
''';

void main() {
  late Directory root;
  late Directory bin;
  late String script;

  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('publish-order-2500-')
          .resolveSymbolicLinksSync(),
    );
    bin = Directory('${root.path}/bin')..createSync();
    final stub = File('${bin.path}/dart')..writeAsStringSync(_fakeDart);
    Process.runSync('chmod', ['+x', stub.path]);
    script = '${Directory.current.path}/scripts/check_publish_order.sh';
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<ProcessResult> run(
    List<String> args, {
    String resolvable = '',
    String? probeLog,
  }) => Process.run(
    'bash',
    [script, ...args],
    environment: {
      'PATH': '${bin.path}:/usr/bin:/bin',
      'TMPDIR': root.path,
      'STUB_RESOLVABLE': resolvable,
      if (probeLog != null) 'PROBE_LOG': probeLog,
    },
  );

  test('a version whose upstream stops are both live passes', () async {
    final result = await run([
      '8.0.0-dev.49',
    ], resolvable: 'zuraffa_core@8.0.0-dev.49 zuraffa_codegen@8.0.0-dev.49');
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    expect(result.stdout, contains('publish order OK'));
  });

  test('refuses when the first stop (zuraffa_core) is not live', () async {
    final result = await run([
      '8.0.0-dev.49',
    ], resolvable: 'zuraffa_codegen@8.0.0-dev.49');
    expect(result.exitCode, 1);
    expect(result.stderr, contains('zuraffa_core 8.0.0-dev.49'));
    expect(result.stderr, contains('not resolvable'));
  });

  test('refuses when zuraffa_codegen is not live', () async {
    final result = await run([
      '8.0.0-dev.49',
    ], resolvable: 'zuraffa_core@8.0.0-dev.49');
    expect(result.exitCode, 1);
    expect(result.stderr, contains('zuraffa_codegen 8.0.0-dev.49'));
  });

  test('probes the chain in train order, core before codegen', () async {
    final log = '${root.path}/probe.log';
    final result = await run(
      ['8.0.0-dev.49'],
      resolvable: 'zuraffa_core@8.0.0-dev.49 zuraffa_codegen@8.0.0-dev.49',
      probeLog: log,
    );
    expect(result.exitCode, 0);
    expect(File(log).readAsLinesSync(), [
      'zuraffa_core@8.0.0-dev.49',
      'zuraffa_codegen@8.0.0-dev.49',
    ]);
  });

  test('a custom --publish-chain replaces the default stops', () async {
    final result = await run([
      '8.0.0-dev.49',
      '--publish-chain',
      'zuraffa_core',
    ], resolvable: 'zuraffa_core@8.0.0-dev.49');
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  });

  test('a missing version is a usage error', () async {
    final result = await run([]);
    expect(result.exitCode, 2);
    expect(result.stderr, contains('usage'));
  });

  // The guard is only real if the zuraffa stop runs it, and it must run
  // BEFORE Step 1 rewrites pubspec/version files (a refusal leaves the tree
  // untouched).
  test('publish.sh runs the guard before it mutates anything', () {
    final publish = File('scripts/publish.sh').readAsStringSync();
    final guard = publish.indexOf('check_publish_order.sh');
    expect(guard, isNot(-1), reason: 'publish.sh never runs the guard');
    expect(
      guard,
      lessThan(publish.indexOf('Step 1: Update versions')),
      reason: 'the guard must precede the first mutation',
    );
  });
}
