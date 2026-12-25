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

// The only dart calls the api golden step makes: `dart run api_summary
// --package-path <pkg> --write|--output <file>` for api_summary goldens, and
// `dart run <writer>` for a repo that owns its golden writer (issue #2588):
// zuraffa_vendure's tool/extract_api.dart and zuraffa_markdown's
// scripts/api_snapshot.dart. It writes the golden shape api_summary produces:
// the resolution blocks plus a declaration line carrying the resolved
// `(^version)` annotation. The repo-owned writers print their surface on
// stdout. A package carrying an `api_broken` marker models red analysis / no
// api_summary; `api_shrunk` and `api_empty` model a writer that exits 0 with
// a candidate the accept guard must reject.
const _fakeDart = r'''#!/usr/bin/env bash
if [ -n "${DART_LOG:-}" ]; then printf '%s|%s\n' "$PWD" "$*" >> "$DART_LOG"; fi
if [ "$1 $2" = "run tool/extract_api.dart" ] || [ "$1 $2" = "run scripts/api_snapshot.dart" ]; then
  writer="$2"
  [ -f pubspec.yaml ] || { echo "$writer: no pubspec.yaml in $PWD" >&2; exit 1; }
  if [ -f api_broken ]; then
    echo "$writer: analysis failed for $PWD" >&2
    exit 1
  fi
  if [ -f api_empty ]; then exit 0; fi
  name=$(sed -n 's/^name: *//p' pubspec.yaml | head -1)
  if [ -f api_shrunk ]; then
    printf 'class $%sAdapter\n' "$name"
    exit 0
  fi
  if [ "$writer" = "scripts/api_snapshot.dart" ]; then
    printf '==============================================================================\n# lib/%s.dart\n==============================================================================\n\nclass %sAdapter\n' "$name" "$name"
  else
    printf 'class $%sAdapter\n  constructor $%sAdapter.new()\n  field int count\n' "$name" "$name"
  fi
  exit 0
fi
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
# api.txt pins lib/src/version.dart as a declaration line, like the real
# golden: one regenerated before the bump stamps it carries the OLD constant
# and reds the api gate on the next run.
vconst=""
if [ -f "$pkg/lib/src/version.dart" ]; then
  vconst=$(sed -n -E "s/^const (String )?version = ['\"]([^'\"]*)['\"].*/\2/p" "$pkg/lib/src/version.dart" | head -1)
fi
golden() {
  printf 'environment:\n  sdk: ^3.13.0\n\ndependencies:\n  zuraffa: ^%s\n\n' "$ver"
  if [ -n "$vconst" ]; then
    printf "  packageVersion (static const getter: String = '%s')\n" "$vconst"
  fi
  printf 'class %sAdapter extends Base (^%s) {\n}\n' "$name" "$ver"
}
if [ "$write" = 1 ]; then
  golden > "$pkg/api.txt"
else
  [ -n "$out" ] || { echo "stub dart: --output required" >&2; exit 2; }
  golden > "$out"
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
  String goldenFor(String name, String version, {String? versionConst}) =>
      'environment:\n'
      '  sdk: ^3.13.0\n'
      '\n'
      'dependencies:\n'
      '  zuraffa: ^$version\n'
      '\n'
      '${versionConst == null ? '' : "  packageVersion (static const getter: String = '$versionConst')\n"}'
      'class ${name}Adapter extends Base (^$version) {\n'
      '}\n';

  // The extract_api golden shape (zuraffa_vendure): declaration lines, no
  // api_summary resolution blocks, shared with the dart stub.
  String extractGoldenFor(String name) =>
      'class \$${name}Adapter\n'
      '  constructor \$${name}Adapter.new()\n'
      '  field int count\n';

  // A stale copy of the extract_api golden: every vendure fixture starts with
  // it so the tests can tell the writer's regenerated bytes were installed.
  String staleExtractGoldenFor(String name) =>
      'class \$${name}Adapter\n'
      '  field int count\n';

  // A long extract_api golden (over the 20-line shrink guard): a candidate
  // under half of it must be rejected by api_golden_accept.
  String longExtractGoldenFor(String name, int lines) {
    final buffer = StringBuffer('class \$${name}Adapter\n');
    for (var i = 1; i < lines; i++) {
      buffer.writeln('  field int field$i');
    }
    return buffer.toString();
  }

  // The api_snapshot golden shape (zuraffa_markdown): a banner header and the
  // declared surface, shared with the dart stub.
  String snapshotGoldenFor(String name) =>
      '==============================================================================\n'
      '# lib/$name.dart\n'
      '==============================================================================\n'
      '\n'
      'class ${name}Adapter\n';

  File packageFixture(
    Directory dir,
    String name, {
    String version = '8.0.0-dev.40',
    bool broken = false,
    bool apiSummary = true,
    bool versionFile = false,
  }) {
    dir.createSync(recursive: true);
    File('${dir.path}/pubspec.yaml').writeAsStringSync(
      'name: $name\n'
      'version: $version\n'
      '${apiSummary ? 'dev_dependencies:\n  api_summary: 1.3.1\n' : ''}',
    );
    if (versionFile) {
      Directory('${dir.path}/lib/src').createSync(recursive: true);
      File('${dir.path}/lib/src/version.dart')
          .writeAsStringSync("const version = '$version';\n");
    }
    final golden = File('${dir.path}/api.txt')
      ..writeAsStringSync(
        goldenFor(name, version, versionConst: versionFile ? version : null),
      );
    if (broken) File('${dir.path}/api_broken').writeAsStringSync('');
    return golden;
  }

  Future<void> gitInit(Directory repo) async {
    for (final args in [
      ['init', '-q'],
      ['config', 'user.email', 'test@example.com'],
      ['config', 'user.name', 'Test'],
      ['add', '-A'],
      ['commit', '-q', '-m', 'fixture'],
    ]) {
      final run = await Process.run('git', args, workingDirectory: repo.path);
      expect(run.exitCode, 0, reason: '${run.stdout}${run.stderr}');
    }
  }

  test(
    'regenerates every tracked api.txt in the bump and commits zero drift',
    () async {
      final dev = devRoot();
      final repo = Directory('${dev.path}/zuraffa')
        ..createSync(recursive: true);
      // The root golden resolves through a harness, like the real repo's
      // tool/api_summary_gate: neither package declares api_summary itself.
      packageFixture(repo, 'zuraffa', apiSummary: false, versionFile: true);
      packageFixture(
        Directory('${repo.path}/packages/adapter'),
        'zuraffa_adapter',
        apiSummary: false,
      );
      final gate = Directory('${repo.path}/tool/api_summary_gate')
        ..createSync(recursive: true);
      File('${gate.path}/pubspec.yaml').writeAsStringSync(
        'name: api_summary_gate\n'
        'dependencies:\n'
        '  api_summary: 1.3.1\n',
      );
      await gitInit(repo);

      // A local untracked golden has no bump commit to ride in: it must be
      // ignored even when its resolver would fail the whole repo.
      final untracked = packageFixture(
        Directory('${repo.path}/packages/local_only'),
        'zuraffa_local_only',
        apiSummary: false,
        broken: true,
      );
      final untrackedBefore = untracked.readAsStringSync();

      final packages = {
        repo: 'zuraffa',
        Directory('${repo.path}/packages/adapter'): 'zuraffa_adapter',
      };
      final before = {
        for (final pkg in packages.keys)
          pkg: File('${pkg.path}/api.txt').readAsStringSync(),
      };

      final log = '${root.path}/zci.log';
      final result = await Process.run(
        'bash',
        ['scripts/update_fleet.sh', '8.0.0-dev.44'],
        workingDirectory: Directory.current.path,
        environment: childEnv(devRootPath: dev.path, extra: {'ZCI_LOG': log}),
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(
        output,
        isNot(contains('api golden regeneration failed')),
        reason: output,
      );

      // Both tracked goldens were regenerated by ONE bump through the
      // harness resolver: --package-path is relative to tool/api_summary_gate,
      // never `.` (which would mean the resolver was mislocated).
      final invocations = File(log)
          .readAsStringSync()
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(
        invocations.where(
          (line) => line == 'api-golden write --package-path ../..',
        ),
        hasLength(1),
        reason: invocations.join('\n'),
      );
      expect(
        invocations.where(
          (line) =>
              line == 'api-golden write --package-path ../../packages/adapter',
        ),
        hasLength(1),
        reason: invocations.join('\n'),
      );

      // The untracked golden was neither regenerated nor touched.
      expect(untracked.readAsStringSync(), untrackedBefore);

      for (final pkg in packages.keys) {
        final golden = File('${pkg.path}/api.txt').readAsStringSync();
        expect(golden, contains('8.0.0-dev.44'), reason: golden);
        expect(golden, isNot(contains('8.0.0-dev.40')), reason: golden);

        // The golden changed ONLY by the version-only lines the bump
        // rewrote: no declaration drift was smuggled in.
        final beforeLines = before[pkg]!.split('\n');
        final after = golden.split('\n');
        expect(after.length, beforeLines.length, reason: golden);
        for (var i = 0; i < beforeLines.length; i++) {
          if (beforeLines[i] == after[i]) continue;
          expect(
            after[i],
            beforeLines[i].replaceAll('8.0.0-dev.40', '8.0.0-dev.44'),
            reason:
                'line $i drifted beyond the version: '
                '${beforeLines[i]} -> ${after[i]}',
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

      // The goldens rode the bump commit: one commit on top of the fixture,
      // and every regenerated golden plus the stamped constant is committed.
      final gitLog = await Process.run('git', [
        'log',
        '--format=%s',
      ], workingDirectory: repo.path);
      final subjects = '${gitLog.stdout}'.trim().split('\n');
      expect(subjects, hasLength(2), reason: subjects.join('\n'));
      expect(subjects.first, contains('mono-version'), reason: subjects.first);
      final status = await Process.run('git', [
        'status',
        '--porcelain',
        '--',
        'api.txt',
        'packages/adapter/api.txt',
        'lib/src/version.dart',
      ], workingDirectory: repo.path);
      expect('${status.stdout}'.trim(), isEmpty, reason: '${status.stdout}');
      expect(
        File('${repo.path}/lib/src/version.dart').readAsStringSync(),
        contains('8.0.0-dev.44'),
      );
    },
  );

  test(
    'a golden that cannot be regenerated fails the repo and commits nothing',
    () async {
      final dev = devRoot();
      final repo = Directory('${dev.path}/zuraffa')
        ..createSync(recursive: true);
      packageFixture(repo, 'zuraffa', versionFile: true);
      final brokenGolden = packageFixture(
        Directory('${repo.path}/packages/broken'),
        'zuraffa_broken',
        broken: true,
      );
      final brokenBefore = brokenGolden.readAsStringSync();

      // A commit-able fixture: the bump's commit block only runs in a git
      // repo with an initial commit, so the assertion below can tell
      // "nothing committed" from "nothing tracked".
      await gitInit(repo);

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
        '--format=%s',
      ], workingDirectory: repo.path);
      final subjects = '${log.stdout}'
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(
        subjects,
        hasLength(1),
        reason:
            'a bump commit was created despite the failed golden: '
            '${log.stdout}',
      );
      expect(subjects.single, contains('fixture'));
      expect(subjects.single, isNot(contains('mono-version')));
      // The failed golden was never rewritten and never committed.
      expect(brokenGolden.readAsStringSync(), brokenBefore);
      // The failed repo is left unstamped: the constant went back to its
      // pre-bump value after the golden failure.
      expect(
        File('${repo.path}/lib/src/version.dart').readAsStringSync(),
        contains('8.0.0-dev.40'),
      );
    },
  );

  Future<(Directory, File)> vendureFixture({
    bool writer = true,
    bool broken = false,
    bool shrunk = false,
    bool empty = false,
    int goldenLines = 0,
  }) async {
    final dev = devRoot();
    // update_fleet.sh requires the core checkout to exist under the dev root;
    // an empty directory is skipped by the repo loop (no .git or pubspec).
    Directory('${dev.path}/zuraffa').createSync(recursive: true);
    final repo = Directory('${dev.path}/zuraffa_vendure')
      ..createSync(recursive: true);
    File('${repo.path}/pubspec.yaml').writeAsStringSync(
      'name: vendure\n'
      'version: 8.0.0-dev.40\n'
      'dev_dependencies:\n'
      '  api_summary: 1.3.1\n',
    );
    if (writer) {
      Directory('${repo.path}/tool').createSync();
      File('${repo.path}/tool/extract_api.dart')
          .writeAsStringSync('// repo-owned api golden writer\n');
    }
    final golden = File('${repo.path}/api.txt')
      ..writeAsStringSync(
        goldenLines > 0
            ? longExtractGoldenFor('vendure', goldenLines)
            : staleExtractGoldenFor('vendure'),
      );
    if (broken) File('${repo.path}/api_broken').writeAsStringSync('');
    if (shrunk) File('${repo.path}/api_shrunk').writeAsStringSync('');
    if (empty) File('${repo.path}/api_empty').writeAsStringSync('');
    await gitInit(repo);
    return (repo, golden);
  }

  test(
    'a repo-owned extract_api golden is regenerated by its own writer, never '
    'zci',
    () async {
      final (repo, golden) = await vendureFixture();
      final goldenBefore = golden.readAsStringSync();

      final zciLog = '${root.path}/zci.log';
      final dartLog = '${root.path}/dart.log';
      final result = await Process.run(
        'bash',
        ['scripts/update_fleet.sh', '8.0.0-dev.44'],
        workingDirectory: Directory.current.path,
        environment: childEnv(
          devRootPath: repo.parent.path,
          extra: {'ZCI_LOG': zciLog, 'DART_LOG': dartLog},
        ),
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(
        output,
        contains('repo writer tool/extract_api.dart'),
        reason: output,
      );

      // zci api-golden write would replace the extract_api golden with an
      // api_summary dump: it must never run for this repo's golden.
      final zciCalls = File(zciLog).existsSync()
          ? File(zciLog).readAsStringSync().trim()
          : '';
      expect(zciCalls, isEmpty, reason: zciCalls);

      // The repo's own writer ran in the golden's package directory.
      final dartCalls = File(dartLog)
          .readAsStringSync()
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(dartCalls, [
        '${repo.path}|run tool/extract_api.dart',
      ], reason: dartCalls.join('\n'));

      // The writer's regenerated bytes are installed over the stale committed
      // golden: it now matches the writer's snapshot byte for byte, keeps its
      // extract_api format and carries no api_summary dump.
      expect(golden.readAsStringSync(), extractGoldenFor('vendure'));
      expect(golden.readAsStringSync(), isNot(goldenBefore));
      expect(golden.readAsStringSync(), isNot(contains('environment:')));

      // The bump still commits normally and leaves a clean tree.
      final gitLog = await Process.run('git', [
        'log',
        '--format=%s',
      ], workingDirectory: repo.path);
      final subjects = '${gitLog.stdout}'
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(subjects, hasLength(2), reason: subjects.join('\n'));
      expect(subjects.first, contains('mono-version'), reason: subjects.first);
      final status = await Process.run('git', [
        'status',
        '--porcelain',
        '--',
        'api.txt',
        'tool/extract_api.dart',
        'pubspec.yaml',
      ], workingDirectory: repo.path);
      expect('${status.stdout}'.trim(), isEmpty, reason: '${status.stdout}');
    },
  );

  test(
    'a repo-owned golden whose writer fails fails the repo without clobbering '
    'it',
    () async {
      final (repo, golden) = await vendureFixture(broken: true);
      final goldenBefore = golden.readAsStringSync();

      final result = await Process.run(
        'bash',
        ['scripts/update_fleet.sh', '8.0.0-dev.44'],
        workingDirectory: Directory.current.path,
        environment: childEnv(devRootPath: repo.parent.path),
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

      expect(golden.readAsStringSync(), goldenBefore);
      final log = await Process.run('git', [
        'log',
        '--format=%s',
      ], workingDirectory: repo.path);
      final subjects = '${log.stdout}'
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(subjects, ['fixture'], reason: '${log.stdout}');
    },
  );

  test(
    'an extract_api golden without a repo writer is never overwritten with an '
    'api_summary dump',
    () async {
      final (repo, golden) = await vendureFixture(writer: false);
      final goldenBefore = golden.readAsStringSync();

      final zciLog = '${root.path}/zci.log';
      final result = await Process.run(
        'bash',
        ['scripts/update_fleet.sh', '8.0.0-dev.44'],
        workingDirectory: Directory.current.path,
        environment: childEnv(
          devRootPath: repo.parent.path,
          extra: {'ZCI_LOG': zciLog},
        ),
      );
      final output = '${result.stdout}${result.stderr}';
      expect(output, contains('not api_summary format'), reason: output);
      expect(
        output,
        contains(
          'no tool/extract_api.dart or scripts/api_snapshot.dart writer',
        ),
        reason: output,
      );
      expect(output, contains('api golden update failed'), reason: output);

      final zciCalls = File(zciLog).existsSync()
          ? File(zciLog).readAsStringSync().trim()
          : '';
      expect(zciCalls, isEmpty, reason: zciCalls);
      expect(golden.readAsStringSync(), goldenBefore);
      final log = await Process.run('git', [
        'log',
        '--format=%s',
      ], workingDirectory: repo.path);
      final subjects = '${log.stdout}'
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(subjects, ['fixture'], reason: '${log.stdout}');
    },
  );

  test(
    'a repo-owned api_snapshot golden is regenerated by its own writer, never '
    'zci',
    () async {
      final dev = devRoot();
      Directory('${dev.path}/zuraffa').createSync(recursive: true);
      final repo = Directory('${dev.path}/zuraffa_markdown')
        ..createSync(recursive: true);
      File('${repo.path}/pubspec.yaml').writeAsStringSync(
        'name: zuraffa_markdown\n'
        'version: 8.0.0-dev.40\n'
        'dev_dependencies:\n'
        '  api_summary: 1.3.1\n',
      );
      Directory('${repo.path}/scripts').createSync();
      File('${repo.path}/scripts/api_snapshot.dart')
          .writeAsStringSync('// repo-owned api golden writer\n');
      // The real zuraffa_markdown golden opens with a `=====` banner, not
      // `environment:`; this stale copy must be replaced by the writer's
      // snapshot.
      final golden = File('${repo.path}/api.txt')
        ..writeAsStringSync(
          '==============================================================================\n'
          '# lib/zuraffa_markdown.dart\n'
          '==============================================================================\n',
        );
      final goldenBefore = golden.readAsStringSync();
      await gitInit(repo);

      final zciLog = '${root.path}/zci.log';
      final dartLog = '${root.path}/dart.log';
      final result = await Process.run(
        'bash',
        ['scripts/update_fleet.sh', '8.0.0-dev.44'],
        workingDirectory: Directory.current.path,
        environment: childEnv(
          devRootPath: repo.parent.path,
          extra: {'ZCI_LOG': zciLog, 'DART_LOG': dartLog},
        ),
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(
        output,
        contains('repo writer scripts/api_snapshot.dart'),
        reason: output,
      );

      final zciCalls = File(zciLog).existsSync()
          ? File(zciLog).readAsStringSync().trim()
          : '';
      expect(zciCalls, isEmpty, reason: zciCalls);

      final dartCalls = File(dartLog)
          .readAsStringSync()
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(dartCalls, [
        '${repo.path}|run scripts/api_snapshot.dart',
      ], reason: dartCalls.join('\n'));

      expect(golden.readAsStringSync(), snapshotGoldenFor('zuraffa_markdown'));
      expect(golden.readAsStringSync(), isNot(goldenBefore));
      expect(golden.readAsStringSync(), isNot(contains('environment:')));

      final gitLog = await Process.run('git', [
        'log',
        '--format=%s',
      ], workingDirectory: repo.path);
      final subjects = '${gitLog.stdout}'
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(subjects, hasLength(2), reason: subjects.join('\n'));
      expect(subjects.first, contains('mono-version'), reason: subjects.first);
      final status = await Process.run('git', [
        'status',
        '--porcelain',
        '--',
        'api.txt',
        'scripts/api_snapshot.dart',
        'pubspec.yaml',
      ], workingDirectory: repo.path);
      expect('${status.stdout}'.trim(), isEmpty, reason: '${status.stdout}');
    },
  );

  Future<void> expectRejectedCandidate(
    String expectedShrink, {
    bool shrunk = false,
    bool empty = false,
  }) async {
    final (repo, golden) = await vendureFixture(
      goldenLines: 30,
      shrunk: shrunk,
      empty: empty,
    );
    final goldenBefore = golden.readAsStringSync();

    final result = await Process.run(
      'bash',
      ['scripts/update_fleet.sh', '8.0.0-dev.44'],
      workingDirectory: Directory.current.path,
      environment: childEnv(devRootPath: repo.parent.path),
    );
    final output = '${result.stdout}${result.stderr}';
    expect(output, contains(expectedShrink), reason: output);
    expect(
      output,
      contains('kept the committed golden and failing the repo'),
      reason: output,
    );
    expect(
      output,
      contains('api golden update failed for zuraffa_vendure'),
      reason: output,
    );

    // The committed golden stays byte-identical and nothing is committed.
    expect(golden.readAsStringSync(), goldenBefore);
    final log = await Process.run('git', [
      'log',
      '--format=%s',
    ], workingDirectory: repo.path);
    final subjects = '${log.stdout}'
        .trim()
        .split('\n')
        .where((line) => line.isNotEmpty)
        .toList();
    expect(subjects, ['fixture'], reason: '${log.stdout}');
  }

  test('a repo-owned writer whose snapshot shrinks under half is rejected and '
      'the committed golden is kept', () async {
    await expectRejectedCandidate(
      'api golden shrank 30 -> 1 lines',
      shrunk: true,
    );
  });

  test('a repo-owned writer whose snapshot is empty is rejected and the '
      'committed golden is kept', () async {
    await expectRejectedCandidate(
      'api golden shrank 30 -> 0 lines',
      empty: true,
    );
  });
}
