// ZFA-008 (issue #2332): the lockstep release gate is a committed, runnable
// command — `scripts/lockstep_release_gate.sh`. Two of its gates are pure
// functions of a fixture file, so they are graded here without a network, a
// toolchain resolve or a tag push:
//
//   --gate parity         every package of the 8.0.0-dev.N line shares one
//                        version and carries tag v<version>;
//   --gate consumer       a clean consumer's resolve graph carries none of
//                        analyzer / code_builder / dart_style / vm_service / args.
//
// The other three gates (self-host verify --strict, mutation_gate, publish
// --dry-run) shell out to the repo's existing gate commands; they are run for
// real by the release task, not by this hermetic suite.
import 'dart:io';

import 'package:test/test.dart';

const _packages = [
  'zuraffa',
  'zuraffa_core',
  'zuraffa_codegen',
  'zuraffa_flutter',
];

void main() {
  late Directory root;
  late Directory fixtures;

  setUp(() {
    root = Directory.current;
    fixtures = Directory.systemTemp.createTempSync('lockstep-gate-2332-');
  });

  tearDown(() => fixtures.deleteSync(recursive: true));

  /// Writes [contents] to a fixture file and returns its path.
  String fixture(String name, String contents) {
    final file = File('${fixtures.path}/$name')..writeAsStringSync(contents);
    return file.path;
  }

  /// Runs the gate script with [args]; returns (exitCode, stdout+stderr).
  Future<ProcessResult> runGate(List<String> args) {
    return Process.run('bash', [
      'scripts/lockstep_release_gate.sh',
      ...args,
    ], workingDirectory: root.path);
  }

  String output(ProcessResult result) =>
      '${result.stdout}${result.stderr}'.trim();

  group('parity gate', () {
    test(
      'passes when all four packages share one version and carry the tag',
      () async {
        final parity = fixture(
          'aligned.txt',
          _packages.map((p) => '$p 8.0.0-dev.14 v8.0.0-dev.14').join('\n'),
        );

        final result = await runGate([
          '--gate',
          'parity',
          // Pin the line the fixtures encode: without it the gate reads the
          // emitted pubspec.yaml version and goes red at the next emit.
          '--version',
          '8.0.0-dev.14',
          '--parity-from',
          parity,
        ]);

        expect(result.exitCode, 0, reason: output(result));
        expect(output(result), contains('lockstep parity: OK'));
        for (final package in _packages) {
          expect(output(result), contains(package));
        }
      },
    );

    test('fails and names the package that lags the line', () async {
      final lagging = {for (final p in _packages) p: '8.0.0-dev.14'};
      lagging['zuraffa_core'] = '8.0.0-dev.13';
      final parity = fixture(
        'lagging.txt',
        lagging.entries
            .map((e) => '${e.key} ${e.value} v${e.value}')
            .join('\n'),
      );

      final result = await runGate([
        '--gate',
        'parity',
        '--version',
        '8.0.0-dev.14',
        '--parity-from',
        parity,
      ]);

      expect(result.exitCode, 1);
      expect(output(result), contains('zuraffa_core 8.0.0-dev.13'));
      expect(output(result), contains('expected 8.0.0-dev.14'));
    });

    test(
      'fails and names the tag when a package is tagged one release behind',
      () async {
        final parity = fixture(
          'stale-tag.txt',
          [
            for (final p in _packages)
              '$p 8.0.0-dev.14 '
                  '${p == 'zuraffa_flutter' ? 'v8.0.0-dev.13' : 'v8.0.0-dev.14'}',
          ].join('\n'),
        );

        final result = await runGate([
          '--gate',
          'parity',
          '--version',
          '8.0.0-dev.14',
          '--parity-from',
          parity,
        ]);

        expect(result.exitCode, 1);
        expect(output(result), contains('zuraffa_flutter'));
        expect(output(result), contains('v8.0.0-dev.14'));
      },
    );

    test(
      'fails on an empty row list instead of reading it as a pass',
      () async {
        final parity = fixture('empty.txt', '');

        final result = await runGate([
          '--gate',
          'parity',
          '--version',
          '8.0.0-dev.14',
          '--parity-from',
          parity,
        ]);

        expect(result.exitCode, 1);
        expect(output(result), contains('lockstep parity: FAIL'));
      },
    );
  });

  group('clean-consumer gate', () {
    test('passes on the facade graph — nine deps, none of the five', () async {
      final deps = fixture('clean.txt', '''
Dart SDK 3.14.0
zuraffa_consumer_smoke 0.0.0

dependencies:
- zuraffa 8.0.0-dev.14
  - crypto ^3.0.0
  - uuid ^4.0.0
  - zorphy_annotation ^3.3.1
  - zuraffa_core ^8.0.0-dev.14

transitive dependencies:
- crypto 3.0.8
- fixnum 1.1.1
- json_annotation 4.12.0
- logging 1.3.0
- meta 1.19.0
- uuid 4.6.0
- zorphy_annotation 3.3.1
- zuraffa_core 8.0.0-dev.14
''');

      final result = await runGate(['--gate', 'consumer', '--deps-from', deps]);

      expect(result.exitCode, 0, reason: output(result));
      expect(output(result), contains('clean-consumer: OK'));
      expect(output(result), contains('0 forbidden'));
    });

    test(
      'fails naming every forbidden package a generated-code dep leaks',
      () async {
        final deps = fixture('polluted.txt', '''
Dart SDK 3.14.0
zuraffa_consumer_smoke 0.0.0

dependencies:
- zuraffa 8.0.0-dev.14
  - code_builder ^4.0.0

transitive dependencies:
- analyzer 14.7.0
- args 2.7.0
- code_builder 4.10.1
- dart_style 3.0.0
- vm_service 15.4.0
''');

        final result = await runGate([
          '--gate',
          'consumer',
          '--deps-from',
          deps,
        ]);

        expect(result.exitCode, 1);
        expect(output(result), contains('clean-consumer: FAIL'));
        for (final leaked in [
          'analyzer',
          'args',
          'code_builder',
          'dart_style',
          'vm_service',
        ]) {
          expect(output(result), contains(leaked));
        }
      },
    );

    test(
      'does not mistake a same-prefixed package for a forbidden one',
      () async {
        final deps = fixture('prefix.txt', '''
Dart SDK 3.14.0
zuraffa_consumer_smoke 0.0.0

dependencies:
- zuraffa 8.0.0-dev.14

transitive dependencies:
- analyzer_plugin_shim 1.0.0
- args_extra 1.0.0
''');

        final result = await runGate([
          '--gate',
          'consumer',
          '--deps-from',
          deps,
        ]);

        expect(result.exitCode, 0, reason: output(result));
        expect(output(result), contains('0 forbidden'));
      },
    );
  });

  group('usage', () {
    test('an unknown gate is a usage error, not a silent pass', () async {
      final result = await runGate(['--gate', 'everything']);

      expect(result.exitCode, 2);
      expect(output(result), contains('unknown gate: everything'));
    });

    test('refuses --tag with only a subset of the gates', () async {
      final parity = fixture(
        'aligned-for-tag.txt',
        _packages.map((p) => '$p 8.0.0-dev.14 v8.0.0-dev.14').join('\n'),
      );

      final result = await runGate([
        '--gate',
        'parity',
        '--version',
        '8.0.0-dev.14',
        '--parity-from',
        parity,
        '--tag',
      ]);

      expect(result.exitCode, 2);
      expect(output(result), contains('--tag needs'));
    });

    test(
      'a missing fixture file is a usage error, not an empty pass',
      () async {
        final result = await runGate([
          '--gate',
          'parity',
          '--parity-from',
          '${fixtures.path}/absent.txt',
        ]);

        expect(result.exitCode, 2);
        expect(output(result), contains('no such file'));
      },
    );
  });
}
