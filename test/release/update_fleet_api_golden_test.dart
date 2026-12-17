// Issue #2484: scripts/update_fleet.sh bumps the mono version across the
// fleet, which rewrites exactly the resolution data every committed api.txt
// records (the environment:/dependencies: blocks and the ` (^x.y.z)`
// annotations). It must regenerate each impacted golden in the same bump
// commit through `zci api-golden write`, and fail a repo whose golden cannot
// be regenerated instead of committing it stale.
//
// Graded black-box, like publish_flow_scripts_test.dart: the bump runs against
// a throwaway fixture fleet root, and `dart`, `zci` and `curl` are stubs on
// PATH, so no test touches the network, pub.dev or a real checkout. The zci
// stub mirrors the published api-golden contract (zuraffa_ci#70) for the two
// subcommands this flow uses: write regenerates through api_summary, check
// regenerates into a temp file and grades the normalized contract.
import 'dart:io';

import 'package:test/test.dart';

// The only dart call the api golden step makes: `dart run api_summary
// --package-path <pkg> --write|--output <file>`. It writes the golden shape
// api_summary produces: the resolution blocks plus a declaration line carrying
// the resolved `(^version)` annotation. A package carrying an `api_broken`
// marker models red analysis / no api_summary.
const _fakeDart = r'''#!/usr/bin/env bash
if [ "$1 $2" != "run api_summary" ]; then
  echo "stub dart: unsupported: $*" >&2
  exit 2
fi
shift 2
pkg="."; write=0; out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --package-path) pkg="$2"; shift 2 ;;
    --write) write=1; shift ;;
    --output) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[ -f "$pkg/pubspec.yaml" ] || { echo "api_summary: no pubspec under $pkg" >&2; exit 1; }
if [ -f "$pkg/api_broken" ]; then
  echo "api_summary: analysis failed for $pkg" >&2
  exit 1
fi
name=$(sed -n 's/^name: *//p' "$pkg/pubspec.yaml" | head -1)
ver=$(sed -n 's/^version: *//p' "$pkg/pubspec.yaml" | head -1)
golden=$(printf 'environment:\n  sdk: ^3.13.0\n\ndependencies:\n  zuraffa: ^%s\n\nclass %sAdapter extends Base (^%s) {\n}\n' "$ver" "$name" "$ver")
if [ "$write" = 1 ]; then
  printf '%s\n' "$golden" > "$pkg/api.txt"
else
  [ -n "$out" ] || { echo "stub dart: --output required" >&2; exit 2; }
  printf '%s\n' "$golden" > "$out"
fi
''';

// zci api-golden write|check, mirroring zuraffa_ci's normalization: drop the
// environment:/dependencies: blocks and fold every resolved constraint into
// one placeholder before comparing. Every invocation is recorded.
const _fakeZci = r'''#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${ZCI_LOG:-/dev/null}"
[ "${1:-}" = "api-golden" ] || { echo "stub zci: unsupported: $*" >&2; exit 2; }
sub="${2:-}"
shift 2
pkg="."
while [ $# -gt 0 ]; do
  case "$1" in
    --package-path) pkg="$2"; shift 2 ;;
    *) shift ;;
  esac
done
case "$sub" in
  write)
    exec dart run api_summary --package-path "$pkg" --write
    ;;
  check)
    out="$(mktemp)"
    trap 'rm -f "$out"' EXIT
    if ! dart run api_summary --package-path "$pkg" --output "$out"; then
      echo "api-golden: api_summary failed" >&2
      exit 1
    fi
    python3 - "$pkg/api.txt" "$out" <<'PY'
import re, sys

def normalize(path):
    lines = []
    in_block = False
    for line in open(path).read().split('\n'):
        indented = line.startswith(' ') or line.startswith('\t')
        if line and not indented:
            in_block = line in ('environment:', 'dependencies:')
            if in_block:
                continue
        elif in_block:
            continue
        lines.append(re.sub(r' \(\^[0-9][^)]*\)', ' (^<resolved>)', line))
    return '\n'.join(lines)

golden, fresh = normalize(sys.argv[1]), normalize(sys.argv[2])
if golden != fresh:
    print('api-golden: FAIL')
    raise SystemExit(1)
print('api-golden: OK')
PY
    ;;
  *)
    echo "stub zci: unsupported api-golden $sub" >&2
    exit 2
    ;;
esac
''';

// No registry, no network: an empty body reads as "version not on pub.dev".
const _fakeCurl = r'''#!/usr/bin/env bash
exit 0
''';

void main() {
  late Directory root;
  late Directory bin;

  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('update-fleet-api-2484-')
          .resolveSymbolicLinksSync(),
    );
    bin = Directory('${root.path}/bin')..createSync();
    for (final entry in {
      'dart': _fakeDart,
      'zci': _fakeZci,
      'curl': _fakeCurl,
    }.entries) {
      final stub = File('${bin.path}/${entry.key}')
        ..writeAsStringSync(entry.value);
      Process.runSync('chmod', ['+x', stub.path]);
    }
  });

  tearDown(() => root.deleteSync(recursive: true));

  Directory devRoot() =>
      Directory('${root.path}/dev')..createSync(recursive: true);

  Map<String, String> childEnv({
    required String devRootPath,
    Map<String, String>? extra,
  }) => {
    'PATH': '${bin.path}:/usr/bin:/bin',
    'HOME': root.path,
    'ZURAFFA_DEV_ROOT': devRootPath,
    ...?extra,
  };

  // The api_summary golden shape, shared with the dart stub.
  String goldenFor(String name, String version) =>
      'environment:\n'
      '  sdk: ^3.13.0\n'
      '\n'
      'dependencies:\n'
      '  zuraffa: ^$version\n'
      '\n'
      'class ${name}Adapter extends Base (^$version) {\n'
      '}\n';

  File packageFixture(
    Directory dir,
    String name, {
    String version = '8.0.0-dev.40',
    bool broken = false,
  }) {
    dir.createSync(recursive: true);
    File('${dir.path}/pubspec.yaml').writeAsStringSync(
      'name: $name\n'
      'version: $version\n'
      'dev_dependencies:\n'
      '  api_summary: 1.3.1\n',
    );
    final golden = File('${dir.path}/api.txt')
      ..writeAsStringSync(goldenFor(name, version));
    if (broken) File('${dir.path}/api_broken').writeAsStringSync('');
    return golden;
  }

  test(
    'regenerates every committed api.txt in the bump and leaves zero drift',
    () async {
      final dev = devRoot();
      final repo = Directory('${dev.path}/zuraffa')
        ..createSync(recursive: true);
      packageFixture(repo, 'zuraffa');
      packageFixture(
        Directory('${repo.path}/packages/adapter'),
        'zuraffa_adapter',
      );

      final log = '${root.path}/zci.log';
      final result = await Process.run(
        'bash',
        ['scripts/update_fleet.sh', '8.0.0-dev.44', '--no-commit'],
        workingDirectory: Directory.current.path,
        environment: childEnv(devRootPath: dev.path, extra: {'ZCI_LOG': log}),
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);

      // Both packages were regenerated by ONE bump, through zci.
      final invocations = File(log).readAsStringSync();
      expect(
        'api-golden write --package-path .'.allMatches(invocations).length,
        2,
        reason: invocations,
      );

      final packages = {
        repo: 'zuraffa',
        Directory('${repo.path}/packages/adapter'): 'zuraffa_adapter',
      };
      for (final entry in packages.entries) {
        final pkg = entry.key;
        final golden = File('${pkg.path}/api.txt').readAsStringSync();
        expect(golden, contains('8.0.0-dev.44'), reason: golden);
        expect(golden, isNot(contains('8.0.0-dev.40')), reason: golden);

        // The golden changed ONLY by the version-only lines the bump
        // rewrote: no declaration drift was smuggled in.
        final before = goldenFor(entry.value, '8.0.0-dev.40').split('\n');
        final after = golden.split('\n');
        expect(after.length, before.length, reason: golden);
        for (var i = 0; i < before.length; i++) {
          if (before[i] == after[i]) continue;
          expect(
            after[i],
            before[i].replaceAll('8.0.0-dev.40', '8.0.0-dev.44'),
            reason:
                'line $i drifted beyond the version: '
                '${before[i]} -> ${after[i]}',
          );
        }

        // Zero golden drift: the grading contract is green after the bump.
        final check = await Process.run(
          '${bin.path}/zci',
          ['api-golden', 'check', '--package-path', '.'],
          workingDirectory: pkg.path,
          environment: childEnv(devRootPath: dev.path),
        );
        expect(check.exitCode, 0, reason: '${check.stdout}${check.stderr}');
      }
    },
  );

  test(
    'a golden that cannot be regenerated fails the repo and commits nothing',
    () async {
      final dev = devRoot();
      final repo = Directory('${dev.path}/zuraffa')
        ..createSync(recursive: true);
      packageFixture(repo, 'zuraffa');
      final brokenGolden = packageFixture(
        Directory('${repo.path}/packages/broken'),
        'zuraffa_broken',
        broken: true,
      );
      final brokenBefore = brokenGolden.readAsStringSync();

      // A commit-able fixture: the bump's commit block only runs in a git
      // repo with an initial commit, so the assertion below can tell
      // "nothing committed" from "nothing tracked".
      for (final args in [
        ['init', '-q'],
        ['config', 'user.email', 'test@example.com'],
        ['config', 'user.name', 'Test'],
        ['add', '-A'],
        ['commit', '-q', '-m', 'fixture'],
      ]) {
        final run = await Process.run('git', [
          ...args,
        ], workingDirectory: repo.path);
        expect(run.exitCode, 0, reason: '${run.stdout}${run.stderr}');
      }

      final result = await Process.run(
        'bash',
        ['scripts/update_fleet.sh', '8.0.0-dev.44'],
        workingDirectory: Directory.current.path,
        environment: childEnv(devRootPath: dev.path),
      );
      final output = '${result.stdout}${result.stderr}';
      expect(
        output,
        contains('api golden regeneration failed'),
        reason: output,
      );
      expect(
        output,
        contains('update failed (manifest or api golden)'),
        reason: output,
      );

      final log = await Process.run('git', [
        'log',
        '--oneline',
      ], workingDirectory: repo.path);
      expect(
        '${log.stdout}'.trim().split('\n').length,
        1,
        reason:
            'a bump commit was created despite the failed golden: '
            '${log.stdout}',
      );
      // The failed golden was never rewritten and never committed.
      expect(brokenGolden.readAsStringSync(), brokenBefore);
    },
  );
}
