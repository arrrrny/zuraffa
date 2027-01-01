// Issue #2643: `scripts/mutation_gate.sh --command-timeout <sec>` appended to
// the never-declared `args` array, so under `set -euo pipefail` it crashed
// with `args: unbound variable` where an unset-array append is an error, and
// silently no-oped everywhere else (the emitted manifest kept its own
// timeout). Black-box: run the real script against a temp copy of
// mutation-scope.xml and assert the emitted <command> timeout.
import 'dart:io';

import 'package:test/test.dart';

/// The repo root: the fast tier runs from the package root (sibling
/// test/release suites read repo files relative to it), with a walk-up
/// fallback so the test does not depend on the caller's cwd alone.
String get _repoRoot {
  var dir = Directory.current;
  while (!File('${dir.path}/pubspec.yaml').existsSync()) {
    final parent = dir.parent;
    if (parent.path == dir.path) {
      fail('could not locate the repo root above ${Directory.current.path}');
    }
    dir = parent;
  }
  return dir.path;
}

/// Runs `bash <repo>/scripts/mutation_gate.sh --emit-shard-config 0/2 <out>
/// <flagArgs>` with a temp copy of mutation-scope.xml as the scope and cwd =
/// that temp dir. `extraEnv` overrides the ambient environment (the script
/// still needs PATH and friends, so it is merged, not replaced).
///
/// Returns the exit code, streams, and the emitted manifest (empty when the
/// script exited before writing it).
({int exitCode, String stdout, String stderr, String output}) _runEmit(
  Map<String, String> extraEnv,
  List<String> flagArgs,
) {
  final repoRoot = _repoRoot;
  final temp = Directory.systemTemp.createTempSync('mutation_gate_2643_');
  try {
    // A temp copy of the scope manifest — the script emits from $SCOPE_FILE.
    File('${temp.path}/mutation-scope.xml').writeAsStringSync(
      File('${repoRoot}/mutation-scope.xml').readAsStringSync(),
    );
    final result = Process.runSync(
      'bash',
      [
        '${repoRoot}/scripts/mutation_gate.sh',
        '--emit-shard-config',
        '0/2',
        '${temp.path}/out.xml',
        ...flagArgs,
      ],
      workingDirectory: temp.path,
      environment: {
        ...Platform.environment,
        // Clear the inherited MUTATION_COMMAND_TIMEOUT so the baseline (no
        // flag, no extraEnv) emits the manifest's own 300 rather than a stale
        // ambient value; explicit extraEnv entries are applied after and still
        // override (e.g. the 450 fallback test).
        'MUTATION_COMMAND_TIMEOUT': '',
        ...extraEnv,
      },
    );
    final out = File('${temp.path}/out.xml');
    return (
      exitCode: result.exitCode,
      stdout: result.stdout as String,
      stderr: result.stderr as String,
      output: out.existsSync() ? out.readAsStringSync() : '',
    );
  } finally {
    temp.deleteSync(recursive: true);
  }
}

void main() {
  // The manifest's one <command> carries the unbound default 300. A run with
  // no bound at all must emit it untouched: that is the negative control and
  // the baseline every bound is diffed against.
  final unbound = _runEmit(const {}, const []);
  final unboundTimeout = 'timeout="300"';

  test(
    '--command-timeout 600 rewrites the emitted <command> timeout to 600',
    () {
      final bound = _runEmit(const {}, const ['--command-timeout', '600']);
      expect(bound.exitCode, 0, reason: bound.stderr);
      expect(bound.output, contains('timeout="600"'));
      // the rewrite changes the timeout and nothing else — same file entries,
      // same command text as the unbound emit
      expect(
        bound.output.replaceAll('timeout="600"', unboundTimeout),
        unbound.output,
        reason: 'the rewrite must not touch anything but the timeout',
      );
    },
  );

  test('MUTATION_COMMAND_TIMEOUT=450 applies when the flag is omitted', () {
    final env = _runEmit({'MUTATION_COMMAND_TIMEOUT': '450'}, const []);
    expect(env.exitCode, 0, reason: env.stderr);
    expect(env.output, contains('timeout="450"'));
    expect(
      env.output.replaceAll('timeout="450"', unboundTimeout),
      unbound.output,
      reason: 'the env fallback must not touch anything but the timeout',
    );
  });

  test('--command-timeout 0 exits 2 (non-positive)', () {
    final r = _runEmit({}, const ['--command-timeout', '0']);
    expect(r.exitCode, 2, reason: r.stderr);
  });

  test('--command-timeout abc exits 2 (non-integer)', () {
    final r = _runEmit({}, const ['--command-timeout', 'abc']);
    expect(r.exitCode, 2, reason: r.stderr);
  });

  test('--command-timeout -1 exits 2 (negative)', () {
    final r = _runEmit({}, const ['--command-timeout', '-1']);
    expect(r.exitCode, 2, reason: r.stderr);
  });

  test('--command-timeout with no value exits 2 (missing argument)', () {
    final r = _runEmit({}, const ['--command-timeout']);
    expect(r.exitCode, 2, reason: r.stderr);
  });

  test('omitting both flag and env leaves timeout="300" untouched', () {
    expect(unbound.exitCode, 0, reason: unbound.stderr);
    expect(unbound.output, contains(unboundTimeout));
    expect(unbound.output, isNot(contains('timeout="450"')));
    expect(unbound.output, isNot(contains('timeout="600"')));
  });

  // #2666 CodeRabbit finding: the environment fallback was never validated, so
  // MUTATION_COMMAND_TIMEOUT=abc emitted timeout="abc" and exited 0, and a
  // XML-sensitive value (e.g. '&') produced a malformed manifest. The resolved
  // bound is now validated after argument parsing; these pin the env path.
  test('MUTATION_COMMAND_TIMEOUT=abc exits 2 (invalid env, non-integer)', () {
    final r = _runEmit({'MUTATION_COMMAND_TIMEOUT': 'abc'}, const []);
    expect(r.exitCode, 2, reason: r.stderr);
  });

  test('MUTATION_COMMAND_TIMEOUT=& exits 2 (invalid env, XML-sensitive)', () {
    final r = _runEmit({'MUTATION_COMMAND_TIMEOUT': '&'}, const []);
    expect(r.exitCode, 2, reason: r.stderr);
  });

  test('empty MUTATION_COMMAND_TIMEOUT is a no-op (emits the default 300)', () {
    final r = _runEmit({'MUTATION_COMMAND_TIMEOUT': ''}, const []);
    expect(r.exitCode, 0, reason: r.stderr);
    expect(r.output, contains(unboundTimeout));
  });
}
