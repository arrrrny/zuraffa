import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../cli/exit_protocol.dart';
import '../core/verdict_envelope.dart';
import '../plugins/slice/verifier/suite_command.dart';

/// A process invocation seam: runs [executable] with [args] in
/// [workingDirectory] and returns its exit code. Injectable so the verify
/// contract is testable without spawning a real `flutter`/`dart` child.
///
/// Returns a [Future] so the caller awaits the child asynchronously: a
/// synchronous wait would block the isolate's event loop and stop the CWD
/// lock heartbeat (`Timer.periodic`) from refreshing the lock while a long
/// child runs, letting a second invocation break the lock (issue #2359).
typedef VerifyProcess =
    Future<int> Function(
      String executable,
      List<String> args,
      String workingDirectory,
    );

/// A log sink; defaults to [print] in the CLI, collected in tests.
typedef VerifyLog = void Function(String line);

Future<int> _defaultProcess(
  String executable,
  List<String> args,
  String dir,
) async {
  final result = await Process.run(
    executable,
    args,
    workingDirectory: dir,
    // Windows ships the Flutter SDK launcher as `flutter.bat`, which can only
    // start through a shell; a POSIX shell would change process behaviour, so
    // the shell is enabled on Windows only (issue #2359).
    runInShell: Platform.isWindows,
  );
  if (result.exitCode != 0) {
    // Surface the failing step's output so the user sees WHY it failed
    // (issue #2359); on success the child's chatter is suppressed.
    stdout.write(result.stdout);
    stderr.write(result.stderr);
  }
  return result.exitCode;
}

/// `zfa verify [-C <dir>] [--strict]` — verify the project in the working
/// directory (or `-C <dir>`): `pub get`, `analyze`, then the real test suite.
///
/// The driver is the package's own: a Flutter package (its pubspec declares
/// `flutter:`/`flutter_test:`) runs `flutter pub get` / `flutter analyze` /
/// `flutter test`, because a Flutter suite only runs under `flutter test`
/// (`dart test` cannot resolve `flutter_test` from the SDK). A non-Flutter
/// package runs the `dart` driver (issue #2357).
///
/// A package with no `test/` directory declares no suite: verify reports
/// `skipped: no test/ directory` and exits 0 — or 3 under `--strict` —
/// rather than failing on "Could not find package `test`". Every command that
/// ran is printed, and so is every command that was skipped and why.
class VerifyCommand extends Command<void> {
  VerifyCommand({VerifyProcess? process, VerifyLog? log})
    : _process = process ?? _defaultProcess,
      _log = log ?? print {
    argParser.addFlag(
      'strict',
      negatable: false,
      help:
          'Exit 3 when the project declares no suite (no test/ directory) '
          'instead of 0.',
    );
    argParser.addFlag(
      'json',
      negatable: false,
      help:
          'Emit a single canonical zuraffa.verdict.v1 envelope as the last '
          'stdout line (CI-able, SPEC 1106).',
    );
  }

  final VerifyProcess _process;
  final VerifyLog _log;

  @override
  String get name => 'verify';

  @override
  String get description =>
      'Verify a project: pub get, analyze, and its test suite (flutter for a '
      'Flutter package, dart otherwise).';

  @override
  String get invocation => 'zfa verify [-C <dir>] [--strict]';

  @override
  Future<void> run() async {
    final strict = argResults?['strict'] as bool? ?? false;
    final json = argResults?['json'] as bool? ?? false;
    final root = Directory.current.path;
    final code = await verifyProject(root, strict: strict);
    exitCode = code;
    if (json) {
      final ok = code == 0;
      VerdictEnvelope.emit(
        VerdictEnvelope(
          command: 'zfa verify',
          verdict: ok ? VerdictKind.pass : VerdictKind.fail,
          exitClass: code,
          subject: VerdictSubject(kind: 'project', id: _projectName(root)),
          details: <String, Object?>{'strict': strict},
        ),
      );
    }
  }

  /// Runs the verify flow against [root] and returns the process exit code:
  /// 0 on success, the failing step's code on a real failure, 3 when
  /// `--strict` and no suite was declared.
  Future<int> verifyProject(String root, {required bool strict}) async {
    final name = _projectName(root);
    final driver = suiteCommandFor(root);
    _log('verify $name');

    final pubGet = await _process(driver, ['pub', 'get'], root);
    if (pubGet != 0) {
      _log('  $driver pub get failed (exit $pubGet)');
      _log(
        ExitProtocol.fixLine(
          'fix the pubspec.yaml / dependency resolution above, then re-run '
          '`zfa verify`',
        ),
      );
      return pubGet;
    }
    _log('  $driver pub get');

    final analyze = await _process(driver, ['analyze'], root);
    if (analyze != 0) {
      _log('  $driver analyze failed (exit $analyze)');
      _log(
        ExitProtocol.fixLine(
          'resolve the analyzer errors above, then re-run `zfa verify`',
        ),
      );
      return analyze;
    }
    _log('  $driver analyze');

    final hasSuite = Directory(p.join(root, 'test')).existsSync();
    if (!hasSuite) {
      _log('  skipped: no test/ directory');
      if (strict) {
        _log('verify failed (strict: no test/ directory)');
        _log(
          ExitProtocol.fixLine(
            'add a test/ directory with tests, or re-run without `--strict`',
          ),
        );
        return 3;
      }
      _log('verify passed');
      return 0;
    }

    final test = await _process(driver, ['test'], root);
    if (test != 0) {
      _log('  $driver test failed (exit $test)');
      _log(
        ExitProtocol.fixLine(
          'fix the failing tests above, then re-run `zfa verify`',
        ),
      );
      return test;
    }
    _log('  $driver test');

    _log('verify passed');
    return 0;
  }

  /// The project's display name: the `name:` declared in pubspec.yaml when
  /// present, else the directory basename.
  String _projectName(String root) {
    final file = File(p.join(root, 'pubspec.yaml'));
    if (file.existsSync()) {
      for (final line in file.readAsLinesSync()) {
        final match = RegExp(r'^name:\s*(\S+)\s*$').firstMatch(line);
        if (match != null) return match.group(1)!;
      }
    }
    return p.basename(root);
  }
}
