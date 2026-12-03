/// Meta-gate for `scripts/mutation_gate.sh` (ZFA-001, arrrrrny/zuraffa#2325; unified shape from zuraffa_core PR #68).
///
/// The entire "100% mutant free" claim rests on this one script refusing to pass.
/// Nothing else in the repo exercised it: before this file, a regression that
/// inverted a comparison, dropped the `errors` term, or accepted a stale report
/// would have turned the gate into a rubber stamp while every CI check still
/// printed green. So each assertion drives the REAL script (bash, in a throwaway
/// git repo) against a fixture and checks the exit code AND the message — a silent
/// `exit 0` is treated as a failure of the gate, not a pass.
///
/// Fixtures are minimal but structurally faithful: the script sums `tests=` /
/// `failures=` / `errors=` across every `<testsuite>` in the xunit report,
/// requires every scoped `<file>` to appear as a `classname="…"` there (or as a
/// `0 / 0` row in the HTML report), and binds the report pair to the exact commit
/// under review through `mutation-out/mutation-run.head`.
///
/// The suite spawns real bash/git children, so it takes the `e2e` weight tag
/// (kept off the dart_core fast lane, #1510), the `spawn` budget tag
/// (8x/240s ceiling, #1994) and the `slow` tag (off the default `dart test`
/// run) — without the first two the tier-integrity census (B5/B12) flags
/// the file and the fast lane kills it mid-setup.
@Tags(['slow', 'e2e', 'spawn'])
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  final gateScript = File('scripts/mutation_gate.sh').absolute.path;

  late Directory repo;

  String path(String relative) => '${repo.path}/$relative';

  void write(String relative, String contents) {
    final file = File(path(relative));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(contents);
  }

  String gitRun(List<String> args) {
    final result = Process.runSync('git', args, workingDirectory: repo.path);
    return result.stdout.toString().trim();
  }

  (int, String) gate(List<String> args) {
    final result = Process.runSync('bash', [
      gateScript,
      ...args,
    ], workingDirectory: repo.path);
    return (result.exitCode, '${result.stdout}\n${result.stderr}'.trim());
  }

  /// Builds `zuraffa/lib/a.dart` + `zuraffa/lib/b.dart`, a two-target manifest, a base commit, a
  /// second commit that changes `zuraffa/lib/a.dart`, and the report pair for HEAD.
  ///
  /// [mode] selects the report fixture; `headMarker` overrides the bound SHA.
  void setUpRepo({
    required String mode,
    bool writeReport = true,
    bool writeHtml = true,
    bool writeHeadMarker = true,
    bool manifest = true,
    String? headMarker,
  }) {
    repo = Directory.systemTemp.createTempSync('zfc_gate_');
    addTearDown(() {
      if (repo.existsSync()) repo.deleteSync(recursive: true);
    });

    gitRun(['init', '-q', '.']);
    gitRun(['config', 'user.email', 'gate@example.test']);
    gitRun(['config', 'user.name', 'gate']);

    write('zuraffa/lib/a.dart', 'int a() => 1;\n');
    write('zuraffa/lib/b.dart', 'int b() => 2;\n');
    if (manifest) {
      write(
        'mutation-scope.xml',
        '<?xml version="1.0"?>\n<mutations version="1.2">\n  <files>\n'
            '    <file>zuraffa/lib/a.dart</file>\n    <file>zuraffa/lib/b.dart</file>\n'
            '  </files>\n</mutations>\n',
      );
    }
    gitRun(['add', '-A']);
    gitRun(['commit', '-q', '-m', 'base']);

    if (mode == 'test-only') {
      // No lib diff at all: only a document changes.
      write('README.md', 'docs only\n');
    } else {
      write('zuraffa/lib/a.dart', 'int a() => 3;\n');
    }
    gitRun(['add', '-A']);
    gitRun(['commit', '-q', '-m', 'change']);
    final head = gitRun(['rev-parse', 'HEAD']);

    if (!writeReport) return;
    write('mutation-out/mutation-test.xunit.xml', _xunit(mode));
    if (writeHtml) {
      write('mutation-out/mutation-test-report.html', switch (mode) {
        // Every scoped source must be accounted for even when the sweep found
        // nothing mutable — that is what makes an empty report fail closed.
        // One row per file AND a newline between them: the gate's awk extracts
        // the path with a greedy `.*<a …>`, so two cells on a single line make
        // the first row invisible — which is exactly how a zero-mutant sweep
        // could otherwise hide an unswept scoped file.
        'zero' => [
          '<table>',
          '<tr><td class="FileLink"><a href="x">zuraffa/lib/a.dart</a>0 / 0</td></tr>',
          '<tr><td class="FileLink"><a href="x">zuraffa/lib/b.dart</a>0 / 0</td></tr>',
          '</table>',
        ].join('\n'),
        'zero-mutant-b' => [
          '<table>',
          '<tr><td class="FileLink"><a href="x">zuraffa/lib/a.dart</a>3 / 3</td></tr>',
          '<tr><td class="FileLink"><a href="x">zuraffa/lib/b.dart</a>0 / 0</td></tr>',
          '</table>',
        ].join('\n'),
        _ => '<table></table>\n',
      });
    }
    if (writeHeadMarker) {
      write('mutation-out/mutation-run.head', headMarker ?? head);
    }
  }

  group('the gate refuses what it must refuse', () {
    test('a lib change with no report fails closed', () {
      setUpRepo(mode: 'green', writeReport: false);
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('no mutation report at'));
    });

    test('a missing HTML report fails even when the xunit exists', () {
      setUpRepo(mode: 'green', writeHtml: false);
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('HTML completeness report is missing'));
    });

    test('a missing run marker fails — an unbound report proves nothing', () {
      setUpRepo(mode: 'green', writeHeadMarker: false);
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('mutation run marker is missing'));
    });

    test('a report generated for another commit is rejected', () {
      setUpRepo(mode: 'green', headMarker: 'deadbeef' * 5);
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('does not match HEAD'));
    });

    test('a missing scope manifest fails', () {
      setUpRepo(mode: 'green', manifest: false);
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('mutation scope manifest is missing'));
    });

    test('a survivor fails and reports the count', () {
      setUpRepo(mode: 'survivor');
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('1 mutant(s) of 4 NOT killed'));
      expect(out, contains('1 undetected survivor(s) + 0 blocked/timeout(s)'));
    });

    test('a BLOCKED mutant fails too — timeouts are not kills', () {
      setUpRepo(mode: 'blocked');
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('1 mutant(s) of 4 NOT killed'));
      expect(out, contains('0 undetected survivor(s) + 1 blocked/timeout(s)'));
    });

    test('a scoped file missing from the report fails', () {
      setUpRepo(mode: 'missing-file');
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 1, reason: out);
      expect(out, contains('does not include every scoped source file'));
      expect(out, contains('zuraffa/lib/b.dart'));
    });

    test('an invalid base ref is a hard error, never an empty diff', () {
      setUpRepo(mode: 'green');
      final (code, out) = gate(['--base', 'no-such-ref', '--head', 'HEAD']);
      expect(code, 2, reason: out);
      expect(out, contains('git diff no-such-ref..HEAD failed'));
    });
  });

  group('the gate passes only for the right reasons', () {
    test('a document-only change is exempt', () {
      setUpRepo(mode: 'test-only', writeReport: false);
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 0, reason: out);
      expect(out, contains('no lib/ change in HEAD~1..HEAD — pass'));
    });

    test('--require-report removes the exemption', () {
      // The campaign depends on this: a row PR that changes only the manifest is
      // still swept, because `--require-report` bypasses the no-lib-change exit.
      setUpRepo(mode: 'test-only', writeReport: false);
      final (code, out) = gate([
        '--base',
        'HEAD~1',
        '--head',
        'HEAD',
        '--require-report',
      ]);
      expect(code, 1, reason: out);
      expect(out, contains('no mutation report at'));
    });

    test('an all-killed report passes and prints the enforced count', () {
      setUpRepo(mode: 'green');
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 0, reason: out);
      expect(out, contains('pass — 100% of 4 mutants killed'));
    });

    test('zero mutants is a LOUD vacuous pass, never a silent green', () {
      setUpRepo(mode: 'zero');
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 0, reason: out);
      expect(out, contains('VACUOUS PASS — 0 mutants in the mutation scope'));
    });

    test('a scoped source with no mutable construct is accepted via 0 / 0', () {
      setUpRepo(mode: 'zero-mutant-b');
      final (code, out) = gate(['--base', 'HEAD~1', '--head', 'HEAD']);
      expect(code, 0, reason: out);
      expect(out, contains('pass — 100% of 3 mutants killed'));
    });
  });

  group('sharded gate (unified specs/440 shape)', () {
    test('--emit-shard-config partitions the scope; union == scope', () {
      setUpRepo(mode: 'all-killed');
      final (e0, o0) = gate(['--emit-shard-config', '0/2', 'shard0.xml']);
      final (e1, o1) = gate(['--emit-shard-config', '1/2', 'shard1.xml']);
      expect(e0, 0, reason: o0);
      expect(e1, 0, reason: o1);
      final s0 = File(path('shard0.xml')).readAsStringSync();
      final s1 = File(path('shard1.xml')).readAsStringSync();
      // Two files, two shards -> one file each, and together they cover both.
      final files = '$s0\n$s1';
      expect(files, contains('<file>zuraffa/lib/a.dart</file>'));
      expect(files, contains('<file>zuraffa/lib/b.dart</file>'));
      expect(s0, isNot(contains('<file>zuraffa/lib/b.dart</file>')));
      expect(s1, isNot(contains('<file>zuraffa/lib/a.dart</file>')));
    });

    test(
      '--shard gates only its own slice (a survivor in the other shard is ignored)',
      () {
        // Sorted [zuraffa/lib/a.dart, zuraffa/lib/b.dart]: shard 1 of 2 owns zuraffa/lib/b.dart (clean);
        // the survivor lives in zuraffa/lib/a.dart (shard 0), so shard 1 must pass. A
        // real shard report contains only the shard's own file.
        setUpRepo(mode: 'shard-b');
        final (code, out) = gate([
          '--base',
          'HEAD~1',
          '--head',
          'HEAD',
          '--report',
          'mutation-out/mutation-test.xunit.xml',
          '--shard',
          '1/2',
        ]);
        expect(code, 0, reason: out);
        expect(out, contains('pass — 100% of 1 mutants killed'));
      },
    );

    test('--shard fails on a survivor in its own slice', () {
      // Shard 0 of 2 owns zuraffa/lib/a.dart, which carries the survivor.
      setUpRepo(mode: 'shard-a');
      final (code, out) = gate([
        '--base',
        'HEAD~1',
        '--head',
        'HEAD',
        '--report',
        'mutation-out/mutation-test.xunit.xml',
        '--shard',
        '0/2',
      ]);
      expect(code, 1, reason: out);
      expect(out, contains('1 mutant(s) of 3 NOT killed'));
    });

    test('a malformed shard spec is a hard error', () {
      setUpRepo(mode: 'all-killed');
      final (code, out) = gate(['--shard', 'x/2']);
      expect(code, 2, reason: out);
      expect(out, contains('malformed shard spec'));
    });
  });
}

String _xunit(String mode) {
  if (mode == 'zero') {
    return '<testsuites>\n  <testsuite name="x" tests="0" failures="0" '
        'errors="0"/>\n</testsuites>\n';
  }
  String suite(String cls, int tests, int failures, int errors) =>
      '  <testsuite name="$cls" tests="$tests" failures="$failures" '
      'errors="$errors">\n'
      '${List.generate(tests, (i) => '    <testcase name="m$i" classname="$cls"/>').join('\n')}\n'
      '  </testsuite>\n';
  const a = 'zuraffa/lib/a.dart';
  const b = 'zuraffa/lib/b.dart';
  return switch (mode) {
    'survivor' =>
      '<testsuites>\n${suite(a, 3, 1, 0)}${suite(b, 1, 0, 0)}</testsuites>\n',
    'blocked' =>
      '<testsuites>\n${suite(a, 3, 0, 1)}${suite(b, 1, 0, 0)}</testsuites>\n',
    'missing-file' => '<testsuites>\n${suite(a, 3, 0, 0)}</testsuites>\n',
    'zero-mutant-b' => '<testsuites>\n${suite(a, 3, 0, 0)}</testsuites>\n',
    // Shard-scoped reports: a real shard sweep only mutates its own files, so
    // its xunit contains only that file's suite.
    'shard-a' => '<testsuites>\n${suite(a, 3, 1, 0)}</testsuites>\n',
    'shard-b' => '<testsuites>\n${suite(b, 1, 0, 0)}</testsuites>\n',
    _ =>
      '<testsuites>\n${suite(a, 3, 0, 0)}${suite(b, 1, 0, 0)}</testsuites>\n',
  };
}
