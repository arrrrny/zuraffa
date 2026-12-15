@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Hermetic seam of `scripts/release_train.sh` (arrrrny/zuraffa#2460): every
/// stop's release command is a shell fixture that appends to `$TRAIN_LOG`, so
/// order, selection, version parity and stop-on-failure are graded without a
/// pub.dev publish, a sibling checkout or network access.
void main() {
  late Directory root;
  late File manifest;
  late File log;

  const version = '8.0.0-dev.99';

  /// One manifest stop per repo; `overrides` replaces a stop's release command.
  List<Map<String, Object?>> stops({
    Map<String, String?> overrides = const {},
  }) {
    return [
      for (final repo in ['zuraffa_core', 'zuraffa_codegen', 'zuraffa'])
        {
          'repo': repo,
          'package': repo,
          'dir': '\${DEV_ROOT}/$repo',
          'release': overrides.containsKey(repo)
              ? overrides[repo]
              : 'printf "%s\\n" $repo >> "\$TRAIN_LOG"',
        },
    ];
  }

  void writeManifest(List<Map<String, Object?>> entries) {
    manifest.writeAsStringSync(
      const JsonEncoder.withIndent('  ')
          .convert({'line': '8.0.0-dev', 'stops': entries}),
    );
  }

  void writeCheckout(String repo, {String at = version}) {
    final dir = Directory('${root.path}/$repo')..createSync();
    File('${dir.path}/pubspec.yaml')
        .writeAsStringSync('name: $repo\nversion: $at\n');
  }

  Future<ProcessResult> train(List<String> args) {
    return Process.run(
      'bash',
      ['scripts/release_train.sh', '--manifest', manifest.path, ...args],
      environment: {
        'TRAIN_LOG': log.path,
        'DEV_ROOT': root.path,
        'POLL_SECONDS': '0',
      },
    );
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('release-train-test-');
    manifest = File('${root.path}/release-train.json');
    log = File('${root.path}/train.log')..writeAsStringSync('');
    for (final repo in ['zuraffa_core', 'zuraffa_codegen', 'zuraffa']) {
      writeCheckout(repo);
    }
  });

  tearDown(() => root.deleteSync(recursive: true));

  List<String> ran() => log
      .readAsLinesSync()
      .where((line) => line.isNotEmpty)
      .toList(growable: false);

  test(
    'advances the stops in manifest order and stops at the first failure',
    () async {
      writeManifest(stops(overrides: {'zuraffa': 'exit 7'}));

      final result = await train(['--version', version, '--no-wait']);

      expect(result.exitCode, 1);
      expect(ran(), ['zuraffa_core', 'zuraffa_codegen']);
      expect(result.stderr, contains('zuraffa'));
    },
  );

  test('a version mismatch fails the stop before its release runs', () async {
    writeCheckout('zuraffa_codegen', at: '8.0.0-dev.98');
    writeManifest(stops());

    final result = await train(['--version', version, '--no-wait']);

    expect(result.exitCode, 1);
    expect(ran(), ['zuraffa_core']);
    expect(result.stderr, contains('8.0.0-dev.98'));
  });

  test('--dry-run prints every command and executes none', () async {
    writeManifest(stops());

    final result = await train([
      '--version',
      version,
      '--no-wait',
      '--dry-run',
    ]);

    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(ran(), isEmpty);
    expect(result.stdout, contains('would run'));
    expect(result.stdout, contains('zuraffa_core'));
  });

  test('--from resumes the train at the named stop', () async {
    writeManifest(stops());

    final result = await train([
      '--version',
      version,
      '--no-wait',
      '--from',
      'zuraffa_codegen',
    ]);

    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(ran(), ['zuraffa_codegen', 'zuraffa']);
  });

  test(
    '--only restricts the stops and an unknown name is a usage error',
    () async {
      writeManifest(stops());

      final selected = await train([
        '--version',
        version,
        '--no-wait',
        '--only',
        'zuraffa',
      ]);
      expect(selected.exitCode, 0, reason: '${selected.stderr}');
      expect(ran(), ['zuraffa']);

      final unknown = await train([
        '--version',
        version,
        '--no-wait',
        '--only',
        'zuraffa_nope',
      ]);
      expect(unknown.exitCode, 2);
      expect(unknown.stderr, contains('zuraffa_nope'));
    },
  );

  test(
    'a manual stop halts the train unless --skip-manual records it',
    () async {
      writeManifest([
        ...stops().take(1),
        {
          'repo': 'zuraffa_flutter',
          'package': 'zuraffa_flutter',
          'dir': '\${DEV_ROOT}/zuraffa_flutter',
          'release': null,
          'manual': 'publish from the self-host gate',
        },
        ...stops().skip(1),
      ]);
      writeCheckout('zuraffa_flutter');

      final halted = await train(['--version', version, '--no-wait']);
      expect(halted.exitCode, 1);
      expect(ran(), ['zuraffa_core']);
      expect(halted.stderr, contains('manual'));

      log.writeAsStringSync('');
      final skipped = await train([
        '--version',
        version,
        '--no-wait',
        '--skip-manual',
      ]);
      expect(skipped.exitCode, 0, reason: '${skipped.stderr}');
      expect(ran(), ['zuraffa_core', 'zuraffa_codegen', 'zuraffa']);
    },
  );

  test(
    'a released stop is not left behind: the train waits for pub.dev',
    () async {
      writeManifest(stops().take(1).toList());
      final api = Directory('${root.path}/pub-api')..createSync();
      File('${api.path}/zuraffa_core').writeAsStringSync(
        jsonEncode({
          'versions': [
            {'version': '8.0.0-dev.98'},
            {'version': version},
          ],
        }),
      );

      final result = await train([
        '--version',
        version,
        '--pub-api',
        'file://${api.path}',
        '--wait-seconds',
        '1',
      ]);

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, contains('is live'));
    },
  );
}
