// The app CI template ships executable behavior, so it is graded like the
// other scripts in this directory: black-box, against a throwaway app
// directory with stub `dart` and `local_ci` on PATH.
//
// Pinned here:
//   * scaffold.sh installs the four files once and refuses the second run;
//   * a dangling symlink target is a clash (the preflight checks -e OR -L);
//   * a destination directory resolving outside the app is refused;
//   * the adapter re-activates zuraffa_ci when the activated version is a
//     prerelease (1.0.0-dev.1 does not satisfy ^1.0.0).
import 'dart:io';

import 'package:test/test.dart';

const _fakeDart = r'''#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DART_LOG"
if [ "$1 $2 $3" = "pub global list" ]; then
  echo "zuraffa_ci ${FAKE_ACTIVATED:-1.0.0}"
fi
exit 0
''';

const _fakeLocalCi = r'''#!/usr/bin/env bash
printf 'RAN %s\n' "$*"
''';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('ci-app-template-');
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<ProcessResult> scaffold(String appPath) =>
      Process.run('bash', ['templates/ci-app/scaffold.sh', appPath]);

  test('scaffolds every file once, refuses the second time', () async {
    final app = Directory('${root.path}/app')..createSync();
    final first = await scaffold(app.path);
    expect(first.exitCode, 0, reason: '${first.stdout}${first.stderr}');
    for (final rel in [
      '.github/workflows/ci.yml',
      'scripts/local_ci.sh',
      'mutation-scope.xml',
      'mutation-weights.txt',
    ]) {
      expect(File('${app.path}/$rel').existsSync(), isTrue, reason: rel);
    }
    expect(
      Process.runSync('test', [
        '-x',
        '${app.path}/scripts/local_ci.sh',
      ]).exitCode,
      0,
    );

    final second = await scaffold(app.path);
    expect(second.exitCode, 1);
    expect(second.stderr, contains('refusing'));
  });

  test('a dangling symlink target is a clash, not a free slot', () async {
    final app = Directory('${root.path}/app')..createSync();
    Link('${app.path}/mutation-scope.xml').createSync('${root.path}/gone.xml');
    final result = await scaffold(app.path);
    expect(result.exitCode, 1);
    expect(File('${app.path}/.github/workflows/ci.yml').existsSync(), isFalse);
  });

  test(
    'a destination directory resolving outside the app is refused',
    () async {
      final app = Directory('${root.path}/app')..createSync();
      final outside = Directory('${root.path}/outside')..createSync();
      Link('${app.path}/scripts').createSync(outside.path);
      final result = await scaffold(app.path);
      expect(result.exitCode, 1);
      expect(result.stderr, contains('resolves outside'));
      expect(File('${outside.path}/local_ci.sh').existsSync(), isFalse);
    },
  );

  test('the adapter re-activates a prerelease engine', () async {
    final bin = Directory('${root.path}/bin')..createSync();
    for (final entry in {'dart': _fakeDart, 'local_ci': _fakeLocalCi}.entries) {
      final stub = File('${bin.path}/${entry.key}')
        ..writeAsStringSync(entry.value);
      Process.runSync('chmod', ['+x', stub.path]);
    }
    final log = File('${root.path}/dart.log');
    final cache = Directory('${root.path}/pub-cache')..createSync();

    Future<ProcessResult> run({required String activated}) => Process.run(
      'sh',
      ['templates/ci-app/files/scripts/local_ci.sh', '--plan'],
      environment: {
        'PATH': '${bin.path}:/usr/bin:/bin',
        'PUB_CACHE': cache.path,
        'HOME': root.path,
        'DART_LOG': log.path,
        'FAKE_ACTIVATED': activated,
      },
    );

    final prerelease = await run(activated: '1.0.0-dev.1');
    expect(prerelease.exitCode, 0);
    expect(prerelease.stdout, contains('RAN --plan'));
    expect(
      log.readAsStringSync(),
      contains('pub global activate zuraffa_ci ^1.0.0'),
    );

    log.deleteSync();
    final stable = await run(activated: '1.2.0');
    expect(stable.exitCode, 0);
    expect(stable.stdout, contains('RAN --plan'));
    expect(log.readAsStringSync(), isNot(contains('activate')));
  });
}
