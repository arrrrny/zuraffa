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

  void writeManifest(List<Map<String, Object?>> entries, {String? finalGate}) {
    manifest.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'line': '8.0.0-dev',
        if (finalGate != null) 'final': finalGate,
        'stops': entries,
      }),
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
    // An empty ONLY=() must not leak a shell diagnostic into the dry run:
    // `[ "${ONLY[@]+set}" = set ]` expands to `[ = set ]` and bash prints
    // `[: =: unary operator expected` once per stop (issue #2500).
    expect(result.stderr, isEmpty);
  });

  test('--dry-run needs neither checkouts nor an aligned version', () async {
    writeManifest(stops());
    for (final repo in ['zuraffa_core', 'zuraffa_codegen', 'zuraffa']) {
      Directory('${root.path}/$repo').deleteSync(recursive: true);
    }

    final result = await train(['--version', version, '--dry-run']);

    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stdout, contains('would run'));
  });

  test('--stop-after ends the train at the named stop', () async {
    writeManifest(stops());

    final result = await train([
      '--version',
      version,
      '--no-wait',
      '--stop-after',
      'zuraffa_codegen',
    ]);

    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(ran(), ['zuraffa_core', 'zuraffa_codegen']);
  });

  test('the final gate runs after the last stop, never mid-line', () async {
    writeManifest(stops(), finalGate: 'printf "gate\\n" >> "\$TRAIN_LOG"');

    final full = await train(['--version', version, '--no-wait']);
    expect(full.exitCode, 0, reason: '${full.stderr}');
    expect(ran(), ['zuraffa_core', 'zuraffa_codegen', 'zuraffa', 'gate']);

    log.writeAsStringSync('');
    final partial = await train([
      '--version',
      version,
      '--no-wait',
      '--stop-after',
      'zuraffa_codegen',
    ]);
    expect(partial.exitCode, 0, reason: '${partial.stderr}');
    expect(ran(), ['zuraffa_core', 'zuraffa_codegen']);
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
    'a manual stop with no pubspec is still skippable with --skip-manual',
    () async {
      // A planning-only checkout (no pubspec.yaml yet) is not a release: the
      // version check must not run ahead of the manual handling.
      writeManifest([
        ...stops().take(1),
        {
          'repo': 'zuraffa_browser_agent',
          'package': 'zuraffa_browser_agent',
          'dir': '\${DEV_ROOT}/zuraffa_browser_agent',
          'release': null,
          'manual': 'planning artifacts only; no pubspec yet',
        },
      ]);
      Directory('${root.path}/zuraffa_browser_agent').createSync();

      final halted = await train(['--version', version, '--no-wait']);
      expect(halted.exitCode, 1);
      expect(halted.stderr, contains('manual'));
      expect(halted.stderr, isNot(contains('no version')));

      log.writeAsStringSync('');
      final skipped = await train([
        '--version',
        version,
        '--no-wait',
        '--skip-manual',
      ]);
      expect(skipped.exitCode, 0, reason: '${skipped.stderr}');
      expect(ran(), ['zuraffa_core']);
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

  test('a stop on another registry waits for its own pub_api', () async {
    final api = Directory('${root.path}/pub-api')..createSync();
    final zuzu = Directory('${root.path}/zuzu-api')..createSync();
    File('${zuzu.path}/zuraffa_core').writeAsStringSync(
      jsonEncode({
        'versions': [
          {'version': version},
        ],
      }),
    );
    writeManifest([
      {
        'repo': 'zuraffa_core',
        'package': 'zuraffa_core',
        'dir': '\${DEV_ROOT}/zuraffa_core',
        'release': 'true',
        // The trailing slash is deliberate: a manifest pub_api is
        // operator-written and must be normalized like --pub-api.
        'pub_api': 'file://${zuzu.path}/',
      },
    ]);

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
  });

  // arrrrny/zuraffa#2607: a stop with a mirror publishes to it after the
  // primary registry is live and waits there, before the train advances.
  test(
    'a stop with a mirror publishes to it after the primary and waits there',
    () async {
      final primaryApi = Directory('${root.path}/primary-api')..createSync();
      final mirrorApi = Directory('${root.path}/mirror-api')..createSync();
      for (final api in [primaryApi, mirrorApi]) {
        File('${api.path}/zuraffa_core').writeAsStringSync(
          jsonEncode({
            'versions': [
              {'version': version},
            ],
          }),
        );
      }
      writeManifest([
        {
          'repo': 'zuraffa_core',
          'package': 'zuraffa_core',
          'dir': '\${DEV_ROOT}/zuraffa_core',
          'release': 'printf "pubdev\\n" >> "\$TRAIN_LOG"',
          'pub_api': 'file://${primaryApi.path}/',
          'mirror_publish': 'printf "mirror\\n" >> "\$TRAIN_LOG"',
          'mirror_api': 'file://${mirrorApi.path}/',
        },
      ]);

      final result = await train(['--version', version, '--wait-seconds', '1']);

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(ran(), [
        'pubdev',
        'mirror',
      ], reason: 'the mirror publish must follow the primary');
      expect(result.stdout, contains('published (mirror)'));
    },
  );

  test('a mirror publish failure halts the train after the primary', () async {
    final mirrorApi = Directory('${root.path}/mirror-api')..createSync();
    File('${mirrorApi.path}/zuraffa_core').writeAsStringSync(
      jsonEncode({
        'versions': [
          {'version': version},
        ],
      }),
    );
    writeManifest([
      {
        'repo': 'zuraffa_core',
        'package': 'zuraffa_core',
        'dir': '\${DEV_ROOT}/zuraffa_core',
        'release': 'printf "pubdev\\n" >> "\$TRAIN_LOG"',
        'pub_api': 'file://${mirrorApi.path}/',
        'mirror_publish': 'exit 7',
        'mirror_api': 'file://${mirrorApi.path}/',
      },
    ]);

    final result = await train(['--version', version, '--wait-seconds', '1']);

    expect(result.exitCode, 1);
    expect(ran(), [
      'pubdev',
    ], reason: 'the primary published, the mirror failed');
    expect(result.stderr, contains('mirror publish exited non-zero'));
  });

  // arrrrny/zuraffa#2607: the shipped train mirrors zuraffa_core and
  // zuraffa_codegen to pub.zuzu.dev, so the fleet registry never goes stale
  // for the browser lane's resolution.
  test('the shipped manifest mirrors zuraffa_core and zuraffa_codegen to pub.zuzu.dev', () {
    final manifest = jsonDecode(
      File('release-train.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final byRepo = {
      for (final stop in manifest['stops'] as List)
        ((stop as Map<String, Object?>)['repo'] as String): stop,
    };
    for (final repo in ['zuraffa_core', 'zuraffa_codegen']) {
      final stop = byRepo[repo]!;
      expect(
        stop['mirror_publish'],
        isA<String>(),
        reason: '$repo needs a mirror_publish',
      );
      expect(stop['mirror_publish'], contains('pub.zuzu.dev'));
      expect(stop['mirror_api'], 'https://pub.zuzu.dev/api/packages');
    }
  });

  // Issue #2511: the manifest is the train's authority, so its shipped stop
  // order is pinned here, not only the per-stop behavior above.
  test('the shipped manifest keeps the extended train order', () {
    final manifest = jsonDecode(
      File('release-train.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final stops = [
      for (final stop in manifest['stops'] as List)
        (stop as Map<String, Object?>)['repo'] as String,
    ];

    expect(stops, [
      'zuraffa_core',
      'zuraffa_codegen',
      'zuraffa',
      'zuraffa_flutter',
      'zuraffa_ui',
      'zuraffa_agent',
      'zuraffa_browser_core',
      'zuraffa_browser_agent',
    ]);
  });

  // Issue #2567: zuraffa_flutter owns its publish now that its own
  // scripts/publish.sh exists (arrrrny/zuraffa_flutter#105), so the facade
  // stop must not publish it too — the flutter script hard-fails when the
  // v<VERSION> tag already exists from the facade's step 6.
  test('the shipped manifest gives zuraffa_flutter one owner', () {
    final manifest = jsonDecode(
      File('release-train.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final byRepo = {
      for (final stop in manifest['stops'] as List)
        ((stop as Map<String, Object?>)['repo'] as String): stop,
    };

    expect(
      byRepo['zuraffa_flutter']!['release'],
      './scripts/publish.sh \${VERSION}',
    );
    expect(byRepo['zuraffa_flutter']!['manual'], isNull);
    expect(
      byRepo['zuraffa']!['release'],
      './scripts/publish.sh \${VERSION} --skip-flutter',
    );
  });

  // The whole-line gate must certify the line the train released: a stop's
  // release command can move its checkout's pubspec, and re-reading that file
  // at the end would grade a version nobody released. ${VERSION} is expanded
  // by the train before the gate runs, so the shipped manifest passes it.
  test('the final gate certifies the version the train released', () async {
    writeManifest(
      stops(),
      finalGate: 'printf "gate %s\\n" "\${VERSION}" >> "\$TRAIN_LOG"',
    );

    final result = await train(['--version', version, '--no-wait']);

    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(ran().last, 'gate $version');
  });

  // A recorded manual stop means the train did not publish that package, so
  // the whole-line gate cannot certify the line: it must not run, and the run
  // must not report PASS beside a skipped gate (finding on #2536).
  test(
    'a recorded manual stop skips the final gate and is not a PASS',
    () async {
      writeManifest([
        ...stops().take(2),
        {
          'repo': 'zuraffa_flutter',
          'package': 'zuraffa_flutter',
          'dir': '\${DEV_ROOT}/zuraffa_flutter',
          'release': null,
          'manual': 'publish from the self-host gate',
        },
        stops().last,
      ], finalGate: 'printf "gate\\n" >> "\$TRAIN_LOG"');
      writeCheckout('zuraffa_flutter');

      final result = await train([
        '--version',
        version,
        '--no-wait',
        '--skip-manual',
      ]);

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(ran(), ['zuraffa_core', 'zuraffa_codegen', 'zuraffa']);
      expect(result.stdout, contains('final gate: skipped'));
      expect(result.stdout, contains('INCOMPLETE'));
      expect(result.stdout, isNot(contains('release train: PASS')));
    },
  );

  test('--dry-run prints the same final-gate decision as the run', () async {
    writeManifest([
      ...stops().take(2),
      {
        'repo': 'zuraffa_flutter',
        'package': 'zuraffa_flutter',
        'dir': '\${DEV_ROOT}/zuraffa_flutter',
        'release': null,
        'manual': 'publish from the self-host gate',
      },
      stops().last,
    ], finalGate: 'printf "gate\\n"');

    final result = await train(['--version', version, '--dry-run']);

    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stdout, contains('final gate: would skip'));
    expect(result.stdout, isNot(contains('would run: printf "gate')));
  });

  test(
    '--dry-run plans the final gate when no manual stop is selected',
    () async {
      writeManifest(stops(), finalGate: 'printf "gate\\n"');

      final result = await train(['--version', version, '--dry-run']);

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, contains('would run: printf "gate'));
    },
  );

  test('the shipped final gate grades the train version', () {
    final manifest = jsonDecode(
      File('release-train.json').readAsStringSync(),
    ) as Map<String, Object?>;

    expect(
      manifest['final'],
      allOf(
        contains('lockstep_release_gate.sh'),
        contains('--gate parity'),
        contains('--version \${VERSION}'),
        contains('update_fleet.sh'),
        contains('\${VERSION}'),
        contains('--check'),
        contains('ZURAFFA_DEV_ROOT="\${DEV_ROOT}"'),
      ),
    );

    // The fleet command must carry the published version itself: the parity
    // command's ${VERSION} must not satisfy this assertion (finding on #2702).
    final finalGate = manifest['final'] as String;
    final fleetStart = finalGate.indexOf('update_fleet.sh');
    expect(
      fleetStart,
      greaterThanOrEqualTo(0),
      reason: 'final gate must invoke update_fleet.sh',
    );
    expect(
      finalGate.substring(fleetStart),
      contains('\${VERSION}'),
      reason: 'update_fleet.sh must receive the published \${VERSION}',
    );
    expect(
      finalGate.substring(fleetStart),
      contains('--check'),
      reason: 'update_fleet.sh must run in --check mode',
    );
  });

  test('the handoff wait is bounded by --wait-seconds', () async {
    writeManifest(stops().take(1).toList());
    // No metadata file for zuraffa_core: every poll is a 404.
    final api = Directory('${root.path}/pub-api')..createSync();

    final result = await train([
      '--version',
      version,
      '--pub-api',
      'file://${api.path}',
      '--wait-seconds',
      '1',
    ]);

    expect(result.exitCode, 1);
    expect(result.stderr, contains('did not appear'));
    expect(result.stderr, isNot(contains('Traceback')));
  });

  /// Hermetic train fixture: a relative dev-root (`siblings` under [work]) with
  /// the three standard stop checkouts, and a manifest whose final gate is
  /// [finalGate] (writing to $GATE_LOG). The gate log is separate from the
  /// stops' log so an assertion is not confounded by stop release lines.
  Future<ProcessResult> runTrainFixture(
    Directory work, {
    required String finalGate,
    required List<String> extraArgs,
    Map<String, String> extraEnv = const {},
  }) async {
    final siblings = Directory('${work.path}/siblings')..createSync();
    for (final repo in ['zuraffa_core', 'zuraffa_codegen', 'zuraffa']) {
      Directory('${siblings.path}/$repo').createSync();
      File('${siblings.path}/$repo/pubspec.yaml')
          .writeAsStringSync('name: $repo\nversion: $version\n');
    }
    final manifest = File('${work.path}/release-train.json');
    manifest.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'line': '8.0.0-dev',
        'final': finalGate,
        'stops': [
          for (final repo in ['zuraffa_core', 'zuraffa_codegen', 'zuraffa'])
            {
              'repo': repo,
              'package': repo,
              'dir': '\${DEV_ROOT}/$repo',
              'release': 'printf "%s\\n" $repo >> "\$TRAIN_LOG"',
            },
        ],
      }),
    );
    File('${work.path}/train.log').writeAsStringSync('');
    File('${work.path}/gate.log').writeAsStringSync('');
    return Process.run(
      'bash',
      [
        '${Directory.current.path}/scripts/release_train.sh',
        '--manifest',
        manifest.path,
        ...extraArgs,
      ],
      workingDirectory: work.path,
      environment: {
        'PATH': Platform.environment['PATH'] ?? '/usr/local/bin:/usr/bin:/bin',
        'HOME': work.path,
        'TRAIN_LOG': '${work.path}/train.log',
        'GATE_LOG': '${work.path}/gate.log',
        'POLL_SECONDS': '0',
        ...extraEnv,
      },
    );
  }

  test('D: a relative --dev-root is absolutized before the manifest and the final gate', () async {
    final work = Directory(
      Directory.systemTemp
          .createTempSync('release-train-devroot-')
          .resolveSymbolicLinksSync(),
    );
    addTearDown(() => work.deleteSync(recursive: true));

    final result = await runTrainFixture(
      work,
      finalGate: 'printf "%s" "\${DEV_ROOT}" >> "\$GATE_LOG"',
      extraArgs: ['--version', version, '--dev-root', 'siblings', '--no-wait'],
    );

    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final gateLines = File('${work.path}/gate.log').readAsLinesSync();
    expect(
      gateLines,
      contains('${work.path}/siblings'),
      reason:
          'the final gate must receive the absolutized dev-root, not the '
          'relative "siblings" (it would look in a different directory than '
          'the one just released): $gateLines',
    );
  });

  test(
    'A: the final gate receives the selected stops as required checkouts',
    () async {
      final work = Directory(
        Directory.systemTemp
            .createTempSync('release-train-required-')
            .resolveSymbolicLinksSync(),
      );
      addTearDown(() => work.deleteSync(recursive: true));

      final result = await runTrainFixture(
        work,
        finalGate: 'printf "%s" "\$ZURAFFA_FLEET_REQUIRED" >> "\$GATE_LOG"',
        extraArgs: [
          '--version',
          version,
          '--dev-root',
          '${work.path}/siblings',
          '--no-wait',
        ],
      );

      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final joined = File('${work.path}/gate.log').readAsStringSync();
      for (final repo in ['zuraffa_core', 'zuraffa_codegen', 'zuraffa']) {
        expect(
          joined,
          contains(repo),
          reason:
              'the final gate must receive $repo as a required checkout: '
              '${File('${work.path}/gate.log').readAsStringSync()}',
        );
      }
    },
  );
}
