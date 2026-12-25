// Issue #2589: `update_readme_pkg` in scripts/update_fleet.sh rewrote the
// README install guide with `s/^\s*<pkg>:...`, a GNU sed escape. On macOS's
// BSD sed `\s` is not whitespace, so an indented install line
// (`  vendure: ^8.0.0-dev.1`) silently kept its old version through a bump.
//
// Graded black-box with a `sed` shim that reproduces BSD sed's treatment of
// `\s` as a literal `s` while delegating every other expression to the host
// sed, so the regression fails on a Linux GNU-sed host too.
import 'dart:io';

import 'package:test/test.dart';

const _fakeDart = r'''#!/usr/bin/env bash
exit 0
''';

const _fakeCurl = r'''#!/usr/bin/env bash
exit 0
''';

const _fakeGh = r'''#!/usr/bin/env bash
exit 0
''';

// BSD sed treats `\s` as an escaped `s`; only GNU sed reads it as
// `[[:space:]]`. Defer everything else to the host's sed.
const _bsdSed = r'''#!/usr/bin/env bash
args=()
for arg in "$@"; do
  args+=("${arg//\\s/s}")
done
exec /usr/bin/sed "${args[@]}"
''';

void main() {
  late Directory root;
  late Directory bin;

  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('update-fleet-readme-2589-')
          .resolveSymbolicLinksSync(),
    );
    bin = Directory('${root.path}/bin')..createSync();
    for (final entry in {
      'dart': _fakeDart,
      'curl': _fakeCurl,
      'gh': _fakeGh,
      'sed': _bsdSed,
    }.entries) {
      final stub = File('${bin.path}/${entry.key}')
        ..writeAsStringSync(entry.value);
      final chmod = Process.runSync('chmod', ['+x', stub.path]);
      if (chmod.exitCode != 0) {
        throw StateError('chmod +x failed for ${stub.path}: ${chmod.stderr}');
      }
    }
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('rewrites an indented README install line under BSD sed', () async {
    final devRoot = Directory('${root.path}/dev')..createSync();
    // update_fleet.sh requires the zuraffa checkout to exist under DEV_ROOT.
    File('${devRoot.path}/zuraffa/pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('name: zuraffa\nversion: 8.0.0-dev.64\n');
    final repo = Directory('${devRoot.path}/zuraffa_vendure')
      ..createSync(recursive: true);
    File('${repo.path}/pubspec.yaml').writeAsStringSync(
      'name: vendure\nversion: 8.0.0-dev.1\n'
      'dependencies:\n  zuraffa: ^8.0.0-dev.1\n',
    );
    File('${repo.path}/README.md').writeAsStringSync(
      '# vendure\n\n```yaml\ndependencies:\n'
      '  vendure: ^8.0.0-dev.1\n```\n',
    );

    final result = await Process.run(
      'bash',
      ['scripts/update_fleet.sh', '8.0.0-dev.64', '--no-commit'],
      workingDirectory: Directory.current.path,
      environment: {
        'PATH': '${bin.path}:/usr/bin:/bin',
        'HOME': root.path,
        'ZURAFFA_DEV_ROOT': devRoot.path,
      },
    );
    final output = '${result.stdout}${result.stderr}';
    expect(result.exitCode, 0, reason: output);

    final readme = File('${repo.path}/README.md').readAsStringSync();
    expect(
      readme,
      contains('\n  vendure: ^8.0.0-dev.64\n'),
      reason: 'the install guide must move with the bump: $output',
    );
    expect(readme, isNot(contains('8.0.0-dev.1')), reason: output);
  });
}
