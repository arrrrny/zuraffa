// Issue #2500: the 8.0.0-dev.49 line published zuraffa_core LAST
// (codegen 05:43Z -> ui 06:13Z -> zuraffa 06:26Z -> flutter 06:26Z ->
// core 06:36Z), so the facade went live against a kernel that was not.
// scripts/check_publish_order.sh is the guard the zuraffa stop of the
// release train runs before it mutates or publishes anything: every
// upstream stop must be RESOLVABLE on the registry at the same version.
//
// Graded black-box: the script runs against a stub `dart` on PATH, so no
// test touches pub.dev, the network or a real checkout.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

// Answers `dart pub get` from STUB_RESOLVABLE (space-separated
// `<pkg>@<version>` entries), and records the probe in PROBE_LOG so a test
// can assert the chain is walked in train order. An exact constraint resolves
// only the same version; a caret resolves any version of the same major (pub's
// ^ semantics), so a missing release masked by its successor is reproducible.
// STUB_LIVE_REGISTRY, when set, is the only registry the stub can reach.
const _fakeDart = r'''#!/usr/bin/env bash
if [ "$1 $2" != "pub get" ]; then
  echo "stub dart: unsupported: $*" >&2
  exit 2
fi
if [ -n "${STUB_LIVE_REGISTRY:-}" ] && [ "${PUB_HOSTED_URL:-}" != "$STUB_LIVE_REGISTRY" ]; then
  echo "stub dart: registry ${PUB_HOSTED_URL:-<unset>} is unreachable" >&2
  exit 1
fi
dep="$(sed -n '/^dependencies:/,$ p' pubspec.yaml \
  | sed -n 's/^  \([a-z_][a-z_0-9]*\): \([^ ]*\)$/\1@\2/p' | head -1)"
if [ -n "${PROBE_LOG:-}" ]; then printf '%s\n' "$dep" >> "$PROBE_LOG"; fi
pkg="${dep%@*}"; want="${dep#*@}"
for entry in ${STUB_RESOLVABLE:-}; do
  [ "${entry%@*}" = "$pkg" ] || continue
  got="${entry#*@}"
  [ "$got" = "$want" ] && exit 0
  case "$want" in
    ^*) base="${want#^}"; [ "${got%%.*}" = "${base%%.*}" ] && exit 0 ;;
  esac
done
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
    String? liveRegistry,
    String? cwd,
  }) => Process.run(
    'bash',
    [script, ...args],
    workingDirectory: cwd,
    environment: {
      'PATH': '${bin.path}:/usr/bin:/bin',
      'TMPDIR': root.path,
      'STUB_RESOLVABLE': resolvable,
      if (probeLog != null) 'PROBE_LOG': probeLog,
      if (liveRegistry != null) 'STUB_LIVE_REGISTRY': liveRegistry,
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

  test('refuses when only a NEWER version of a stop is live', () async {
    final result = await run([
      '8.0.0-dev.49',
    ], resolvable: 'zuraffa_core@8.0.0-dev.50 zuraffa_codegen@8.0.0-dev.50');
    expect(result.exitCode, 1);
    expect(result.stderr, contains('zuraffa_core 8.0.0-dev.49'));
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

  test('--registry is the registry the probe resolves against', () async {
    final result = await run(
      ['8.0.0-dev.49', '--registry', 'http://localhost:8080'],
      resolvable: 'zuraffa_core@8.0.0-dev.49 zuraffa_codegen@8.0.0-dev.49',
      liveRegistry: 'http://localhost:8080',
    );
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  });

  test('a --registry that is not live fails the probe', () async {
    final result = await run(
      ['8.0.0-dev.49', '--registry', 'http://dead.invalid'],
      resolvable: 'zuraffa_core@8.0.0-dev.49 zuraffa_codegen@8.0.0-dev.49',
      liveRegistry: 'http://localhost:8080',
    );
    expect(result.exitCode, 1);
    expect(result.stderr, contains('not resolvable'));
  });

  // `resolvable` runs as an `if` condition, where `set -e` is suspended: a
  // failed probe setup must fail CLOSED. An empty $tmp used to leave `cd ""`
  // a no-op, so `dart pub get` ran in the caller's checkout and could report
  // both stops resolvable without probing either. The cwd here is such a
  // checkout: its pubspec resolves under the stub, so the old code passed.
  //
  // The failure is injected through a stub `mktemp` earlier on PATH, never a
  // bogus TMPDIR: GNU mktemp fails when TMPDIR is missing, but macOS/BSD
  // mktemp falls back to the system temp dir and succeeds (issue #2545), so
  // the TMPDIR trick only demonstrated the guard on Linux.
  test('fails closed when the probe temp dir cannot be created', () async {
    final decoy = Directory('${root.path}/decoy')..createSync();
    File('${decoy.path}/pubspec.yaml')
        .writeAsStringSync('dependencies:\n  zuraffa_core: 8.0.0-dev.49\n');
    final mktemp = File('${bin.path}/mktemp')
      ..writeAsStringSync(
        '#!/usr/bin/env bash\n'
        'echo "mktemp: failed to create directory" >&2\n'
        'exit 1\n',
      );
    Process.runSync('chmod', ['+x', mktemp.path]);
    final log = '${root.path}/probe.log';
    final result = await run(
      ['8.0.0-dev.49'],
      resolvable: 'zuraffa_core@8.0.0-dev.49 zuraffa_codegen@8.0.0-dev.49',
      probeLog: log,
      cwd: decoy.path,
    );
    expect(result.exitCode, 1);
    expect(result.stderr, contains('zuraffa_core 8.0.0-dev.49'));
    expect(result.stderr, contains('not resolvable'));
    expect(
      File(log).existsSync(),
      isFalse,
      reason: 'the probe must never run without a temp dir',
    );
  });

  // The header calls release-train.json the authority for the order; the
  // default chain must be its pre-zuraffa prefix, or a stop inserted upstream
  // is silently skipped by the guard.
  test('the default chain is the train stops before zuraffa', () {
    final manifest = jsonDecode(
      File('release-train.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final stops = [
      for (final stop in manifest['stops'] as List)
        (stop as Map<String, Object?>)['repo'] as String,
    ];
    final prefix = stops.takeWhile((repo) => repo != 'zuraffa').join(',');
    final script = File('scripts/check_publish_order.sh').readAsStringSync();
    final match = RegExp(
      r'^DEFAULT_CHAIN="([^"]+)"',
      multiLine: true,
    ).firstMatch(script);
    expect(
      match,
      isNotNull,
      reason: 'no DEFAULT_CHAIN in scripts/check_publish_order.sh',
    );
    expect(
      match!.group(1),
      prefix,
      reason: 'DEFAULT_CHAIN drifted from release-train.json',
    );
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
