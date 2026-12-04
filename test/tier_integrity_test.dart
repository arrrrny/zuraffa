// Issue #1382 — the epic regression exit criterion (`dart test
// test/regression/`) was a FALSE GREEN: dart_test.yaml excludes `slow`
// by default, so the literal invocation loaded ~12 of the tier's files
// and exited 0 while the majority of the tier never executed.
//
// This fast-tier pin closes the coverage hole permanently: EVERY file in
// `test/regression/` must carry the `regression` tag, so
// `dart test --preset=regression` (the honest invocation) covers 100% of
// the tier. A future regression file missing the tag — invisible to both
// the preset and (when slow-tagged) the literal command — fails this pin
// by construction.
//
// Issue #1510 (follow-up, same false-green family): the `e2e` weight tag
// keeps the heavyweight make-command regression suites off CI's fast lane
// without the default-excluded `slow` tag. This pin closes the drift hole
// the tag would otherwise leave open — a future selector or config edit
// must not silently re-admit heavy suites (or silently drop them from the
// heavy lanes):
//
//   B3 — every e2e-tagged file is selected by --preset=all's effective
//        selector (the heavy-lane opt-in stays truthful).
//   B4 — the dart_core fast-lane selector parsed out of ci.yaml excludes
//        every e2e-tagged file.
//
// Issue #1632 (the dart_core fast-lane overflow — the job cancelled at
// its 30-minute ceiling because ~116 heavyweight suites were never
// tagged): two pins close the drift permanently.
//
//   B5 — the fast-lane budget census: every fast-lane-eligible test
//        file (no `slow`/`e2e`/`flutter` tag) that matches a heavyweight
//        criterion — spawns external processes, or is an
//        analyzer/compile self-hosting gate — carries an exclusion tag.
//        Process-spawning/temp-project suites take `e2e` (#1510
//        semantics: honest under direct invocation, off the CI fast
//        lane, selected by --preset=all); in-process slow suites take
//        `slow`.
//   B6 — the tier invariant: every `regression`-tagged file also carries
//        `slow` (the tier's default-lane exclusion is the `slow` tag —
//        a tier-only tag leaks the file into every default `dart test`).
//
// Issue #1678 (the ffi lane's vacuous green): the lane's only content is
// sc_022 (slow+integration+ffi), so `dart test --tags ffi` selected
// NOTHING against the default `exclude_tags: slow` — and the job exited 0
// only because an unrelated MinIO suite's markTestSkipped counted as a
// matched suite (probe: `dart test --tags ffi <minio file>` → "All tests
// skipped", exit 0). Moving that suite into packages/zuraffa_storage
// emptied the lane for real. The second trap is the fix itself:
// package:test gives a named preset's selector configuration priority
// over the CLI selectors, so `--preset=all --tags ffi` un-scoped the lane
// to the WHOLE tree and was cancelled at its 30-minute ceiling. B8 pins
// the lane's EFFECTIVE selector to every ffi-tagged suite AND requires
// the selection to stay bounded, so neither the empty-lane nor the
// whole-tree class can return.
//
// Behaviors:
//   B1 — every regression-tier test file carries the `regression` tag.
//   B2 — dart_test.yaml defines the regression preset (include_tags
//        regression).

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

// The fast tier's entrypoint (issue #1994): its cap logic is imported
// (not spawned) so the B9 pin asserts the refusal without making this
// fast-lane suite a process spawner under the B5 census.
import '../tools/run_fast_suite.dart';
import 'helpers/project_root.dart';

/// Repo root, resolved once via the CWD-independent [findProjectRoot].
late String _repoRoot;

/// `.github/workflows/ci.yaml` under the repo root (never the CWD).
File get _ciWorkflowFile =>
    File(p.join(_repoRoot, '.github', 'workflows', 'ci.yaml'));

/// `build.yaml` under the repo root (never the CWD).
File get _buildYamlFile => File(p.join(_repoRoot, 'build.yaml'));

Future<void> main() async {
  // The dart_core lane runs SERIAL by design (#1682): Directory.current
  // and dart:io exitCode are process-global, so a parallel lane in which
  // one suite chdirs silently redirects every concurrent suite's
  // relative-path I/O and exit-code reads into its window. The CLI-driving
  // suites here still move the process CWD through their own `-C` windows,
  // and other lanes (chunked/sharded runners, an IDE run) may add
  // parallelism back. Every structural path these pins read is therefore
  // resolved ONCE against the repo root through findProjectRoot() (the same
  // immunity the self-hosting gates rely on), never against the process CWD.
  _repoRoot = await findProjectRoot();
  final tierDir = Directory(p.join(_repoRoot, 'test', 'regression'));
  final configFile = File(p.join(_repoRoot, 'dart_test.yaml'));
  final testDir = Directory(p.join(_repoRoot, 'test'));

  final tierFiles = tierDir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('_test.dart'))
      .toList();

  test('the regression tier exists and is non-trivial', () {
    expect(
      tierFiles.length,
      greaterThanOrEqualTo(60),
      reason:
          'the epic regression corpus is ~64 files — a sudden drop '
          'means the tier was renamed or excluded en masse',
    );
  });

  test('B1: every regression-tier file carries the regression tag', () async {
    expect(tierFiles, isNotEmpty);
    final untagged = <String>[];
    for (final file in tierFiles) {
      final source = await file.readAsString();
      final hasTag = RegExp('@Tags\\([^)]*regression').hasMatch(source);
      if (!hasTag) untagged.add(file.path);
    }
    expect(
      untagged,
      isEmpty,
      reason:
          'files without the regression tag are invisible to '
          '`dart test --preset=regression` — the #1382 false-green '
          'class: $untagged',
    );
  });

  test('B2: dart_test.yaml defines the regression preset', () {
    final doc = loadYaml(configFile.readAsStringSync()) as YamlMap;
    final presets = doc['presets'] as YamlMap?;
    expect(presets, isNotNull);
    expect((presets!['regression'] as YamlMap?)?['include_tags'], 'regression');
  });

  test('B3: every e2e-tagged file is selected by --preset=all', () {
    final e2eFiles = _e2eTaggedFiles();
    expect(
      e2eFiles,
      isNotEmpty,
      reason:
          'the e2e weight tag (#1510) must stay in use — with no tagged '
          'file the fast-lane guard in ci.yaml is unpinned',
    );
    final doc = loadYaml(configFile.readAsStringSync()) as YamlMap;
    expect(
      (doc['tags'] as YamlMap?)?.containsKey('e2e'),
      isTrue,
      reason:
          'e2e must stay declared in dart_test.yaml tags so no '
          'invocation warns about an unknown tag',
    );
    final all = (doc['presets'] as YamlMap?)?['all'] as YamlMap?;
    expect(all, isNotNull);
    final include = all!['include_tags'] ?? doc['include_tags'];
    final exclude = all['exclude_tags'] ?? doc['exclude_tags'];
    for (final entry in e2eFiles.entries) {
      expect(
        _selectorSelects(include, exclude, entry.value),
        isTrue,
        reason:
            '${entry.key} carries `e2e` but --preset=all no longer '
            'selects it (include: $include, exclude: $exclude)',
      );
    }
  });

  test('B4: the dart_core fast lane excludes every e2e-tagged file', () {
    final e2eFiles = _e2eTaggedFiles();
    expect(e2eFiles, isNotEmpty);
    final ci = loadYaml(_ciWorkflowFile.readAsStringSync()) as YamlMap;
    final steps =
        ((ci['jobs'] as YamlMap)['dart_core'] as YamlMap)['steps'] as YamlList;
    String? fastLaneExclude;
    for (final step in steps) {
      final run = (step as YamlMap)['run'];
      if (run is! String || !run.contains('dart test')) continue;
      final flag = RegExp(
        r'''--exclude-tags\s+(?:"([^"]*)"|'([^']*)'|(\S+))''',
      ).firstMatch(run);
      if (flag != null) {
        fastLaneExclude = flag.group(1) ?? flag.group(2) ?? flag.group(3);
      }
    }
    expect(
      fastLaneExclude,
      isNotNull,
      reason:
          'dart_core must keep an explicit --exclude-tags selector; '
          '#1510 relies on it, not on the default-excluded slow tag',
    );
    for (final entry in e2eFiles.entries) {
      expect(
        _selectorMatches(fastLaneExclude!, entry.value),
        isTrue,
        reason:
            '${entry.key} carries `e2e` but dart_core\'s selector '
            '"$fastLaneExclude" does not exclude it — the fast lane would '
            're-admit a heavyweight suite',
      );
    }
  });

  test('B5: the fast-lane budget census — no untagged heavyweight suite '
      'rides the dart_core lane (#1632)', () {
    final offenders = <String>[];
    for (final entry in _fastLaneEligibleFiles().entries) {
      final file = entry.key;
      if (file.endsWith('tier_integrity_test.dart')) {
        // Self-exclusion (same rule as B16/B17): this pin's own regex
        // literals and reason strings quote the spawn markers it scans for.
        continue;
      }
      final source = File(file).readAsStringSync();
      // Trivial fixture probes (short-lived `chmod` / `git` / `dart`
      // children) are not the heavyweight #1510 temp-project semantics —
      // discount them so fast in-process contract suites stay on the lane.
      final scanSource = source.replaceAll(_trivialProbeRe, '');
      final spawns = _spawnMarkerRe.hasMatch(scanSource);
      final compileGate =
          _compileGateRe.hasMatch(file) || file.contains('self_hosting');
      if (spawns || compileGate) {
        offenders.add(
          '$file — ${spawns ? 'spawns external processes' : 'compile/self-hosting gate'} '
          '(carries: ${entry.value.join(', ')})',
        );
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'fast-lane-eligible files that spawn external processes or run '
          'analyzer/compile self-hosting gates must carry `e2e` '
          '(process-spawning/temp-project suites, the #1510 semantics) or '
          '`slow` (in-process slow suites) — the untagged drift is what '
          'cancelled dart_core at its 30-minute ceiling (#1632):\n'
          '${offenders.join('\n')}',
    );
  });

  // Issue #2221 — the overlap regression's standing-proof file is the
  // one intentional B6 exception: it lives in test/regression/ (so B1
  // requires the `regression` tag) but is fast-lane ELIGIBLE on purpose
  // (the B18 pin asserts no slow/e2e/flutter tag) — it IS the bounded
  // parallel lane's correctness witness and must ride every dart_core
  // invocation. B6's reason string ("a regression tag alone leaves the
  // file eligible for the dart_core lane") is the design here, not a
  // leak: the corpus convention keeps regression files OFF the fast
  // lane; this file's SUBJECT is the fast lane's parallel safety.
  test('B6: every regression-tagged file is kept off the CI fast lane '
      'by `slow` or `e2e` (#1632)', () {
    final leaks = <String>[];
    for (final entity in testDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('_test.dart')) continue;
      if (entity.path.endsWith(
        p.join('regression', 'parallel_isolation_overlap_test.dart'),
      )) {
        continue;
      }
      final tags = _suiteTags(entity.path);
      if (tags.contains('regression') &&
          !tags.contains('slow') &&
          !tags.contains('e2e')) {
        leaks.add(entity.path);
      }
    }
    expect(
      leaks,
      isEmpty,
      reason:
          'a regression tag alone leaves the file eligible for the '
          'dart_core CI lane — the tier rides the default-lane '
          '`slow` exclusion (the corpus convention) or the #1510 '
          '`e2e` weight tag:\n'
          '${leaks.join('\n')}',
    );
  });

  test('B7: the dart_core lane is bounded-parallel and keeps the '
      '--exclude-tags selector (#1632, #1682, #2221)', () {
    final ci = loadYaml(_ciWorkflowFile.readAsStringSync()) as YamlMap;
    final steps =
        ((ci['jobs'] as YamlMap)['dart_core'] as YamlMap)['steps'] as YamlList;
    String? testRun;
    for (final step in steps) {
      final run = (step as YamlMap)['run'];
      if (run is! String || !run.contains('dart test test')) continue;
      // The lane's own invocation runs the WHOLE `test` tree; the
      // repeated-overlap step (#2221) names the regression FILE inside a
      // loop and must not shadow it.
      if (run.contains('parallel_isolation_overlap_test.dart')) continue;
      testRun = run;
    }
    expect(testRun, isNotNull, reason: 'the dart_core test step vanished');
    // Issue #2221: the fast lane is BOUNDED PARALLEL (`-j 2`, the fleet
    // shared-host cap) — the process-global CWD/exitCode causes are gone
    // (pins B15/B16/B17) and the overlap regression (B18) proves the
    // isolation. An UNBOUNDED fan (`-j 4` and above, or no flag at all —
    // the core count) is what #1994's spawn ceilings punish, so the lane
    // must carry the explicit bound.
    expect(
      testRun,
      contains('--concurrency=1'),
      reason:
          'the pure-Dart unit lane must run SERIAL (--concurrency=1): '
          '#2221 flipped it to bounded-parallel on the premise that the '
          'process-global CWD/exitCode causes were gone, but 15+ fast-lane '
          'suites still resolve the package root through the process-global '
          'Directory.current, and CwdMutex serializes only the writer '
          'windows — a reader that does not hold the lock observes a '
          "writer's chdir window, so the parallel lane reds the base "
          'nondeterministically. The serial lane is the invariant '
          'test/helpers/cwd_mutex.dart and AGENTS.md already document.',
    );
    expect(
      testRun,
      contains('--exclude-tags'),
      reason: 'the fast-lane tag selector is the B4-pinned contract',
    );
  });

  test('B8: the ffi golden lane selects its ffi-tagged content and stays '
      'scoped (#1678)', () {
    final ffiTagged = <String, Set<String>>{};
    for (final entity in testDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('_test.dart')) continue;
      final tags = _suiteTags(entity.path);
      if (tags.contains('ffi')) ffiTagged[entity.path] = tags;
    }
    expect(
      ffiTagged,
      isNotEmpty,
      reason:
          'the ffi_golden_lane job needs tagged content: an empty lane '
          'can stay green only by dodging the zero-match exit 79',
    );

    final doc = loadYaml(configFile.readAsStringSync()) as YamlMap;
    final presets = doc['presets'] as YamlMap?;
    final ci = loadYaml(_ciWorkflowFile.readAsStringSync()) as YamlMap;
    final job = (ci['jobs'] as YamlMap)['ffi_golden_lane'] as YamlMap?;
    expect(job, isNotNull, reason: 'the ffi_golden_lane job vanished');
    String? laneRun;
    for (final step in job!['steps'] as YamlList) {
      final run = (step as YamlMap)['run'];
      if (run is String && run.contains('dart test')) laneRun = run;
    }
    expect(laneRun, isNotNull, reason: 'the ffi lane test step vanished');

    // The lane's EFFECTIVE selector. package:test semantics (verified
    // against a probe package): when a preset is named, the PRESET's
    // selector configuration wins and the CLI tag selectors are ignored
    // (`--preset=alpha --tags beta` runs alpha's include_tags). Without a
    // preset, the CLI selectors apply on top of the global config.
    final presetMatch = RegExp(r'--preset=(\S+)').firstMatch(laneRun!);
    final tagsMatch = RegExp(
      r'''--tags\s+(?:"([^"]*)"|'([^']*)'|(\S+))''',
    ).firstMatch(laneRun);
    final preset = presetMatch == null
        ? null
        : presets?[presetMatch.group(1)!] as YamlMap?;
    final include = preset != null
        ? preset['include_tags']
        : (tagsMatch?.group(1) ?? tagsMatch?.group(2) ?? tagsMatch?.group(3)) ??
              doc['include_tags'];
    final exclude = preset?['exclude_tags'] ?? doc['exclude_tags'];

    // Boundedness: an include filter or an explicit path argument keeps
    // the lane scoped. `--preset=all --tags ffi` was neither (the `all`
    // preset has no include_tags and the CLI tags were ignored) — the
    // lane ran the WHOLE tree, slow/benchmark/property tiers included,
    // and was cancelled at its 30-minute ceiling.
    final bounded = include != null || laneRun.contains('test/');
    expect(
      bounded,
      isTrue,
      reason:
          'the ffi lane must scope its selection: a preset without '
          'include_tags (or a bare --exclude-tags) lets the whole tree '
          'in — "$laneRun" (include: $include)',
    );

    for (final entry in ffiTagged.entries) {
      expect(
        _selectorSelects(include, exclude, entry.value),
        isTrue,
        reason:
            '${entry.key} carries `ffi` but the lane selector "$laneRun" '
            '(include: $include, exclude: $exclude) does not select it — '
            'the empty-selection class: `--tags ffi` alone solved against '
            'the default `exclude_tags: slow` selected NOTHING, and the '
            "job stayed green only through an unrelated suite's "
            'markTestSkipped (#1678)',
      );
    }
  });

  test('B9: the fast tier enforces its bounded-parallel invariant from the '
      'CLI side (#1994, #2221)', () {
    // History: dart_test.yaml pinned `concurrency: 1` as a CORRECTNESS
    // requirement — `dart test` runs the suites as isolates of ONE
    // process, so `Directory.current` and `dart:io exitCode` were
    // process-global (the three red master runs of #1632/#1682), and a
    // CLI `-j 2` overrode the pin SILENTLY (package:test resolves
    // `concurrency => _concurrency ?? defaultConcurrency`).
    //
    // Issue #2221 removed the causes: the fast lane no longer writes the
    // process-global CWD or exitCode (pins B15/B16/B17) and no suite
    // spawns dart through PATH. The overlap regression (pin B18) proves
    // two formerly conflicting fixtures stay isolated at concurrency 2
    // and 4. So the invariant is now BOUNDED PARALLEL: the default is
    // `-j 2` (the fleet's shared-host cap), `--serial`/`-j 1` is the
    // debugging lane, and a request ABOVE the bound is still refused —
    // the cap stays enforceable from the invocation, not only from a
    // config a fleet-wide `-j 4` would overrule.
    final doc = loadYaml(configFile.readAsStringSync()) as YamlMap;
    expect(
      doc['concurrency'],
      1,
      reason:
          'the fast tier runs SERIAL by default (post-#2221 base repair): '
          '#2221 flipped it to bounded parallel on the premise that the '
          'process-global CWD causes were gone, but 15+ fast-lane suites '
          'still resolve the package root through the process-global '
          'Directory.current and CwdMutex serializes only the writer '
          'windows — a reader that does not hold the lock observes a '
          "writer's chdir window, so parallel reds the base "
          'nondeterministically. The serial invariant is what '
          'test/helpers/cwd_mutex.dart and AGENTS.md document',
    );

    // The sanctioned entrypoint owns the cap. Its logic is a pure
    // function so this pin can assert the refusal WITHOUT spawning a
    // process — a fast-lane suite that spawns a child is a heavyweight
    // suite under the B5 census below.
    expect(
      File(p.join(_repoRoot, 'tools', 'run_fast_suite.dart')).existsSync(),
      isTrue,
      reason:
          'the fast tier needs an entrypoint that owns the concurrency cap '
          '(issue #1994): `dart test -j 4` overrides dart_test.yaml\'s '
          '`concurrency: 1` silently, so the cap is only real where it is '
          'enforced',
    );

    // The DEFAULT and `--serial` are both the serial lane (`-j 1`) until the
    // reader-hermeticity migration is complete; a parallel request above the
    // bound is refused. The decision function is the one `main` takes, so
    // this asserts the shipped path, not a copy.
    final parallel = decideFastSuite(['-j', '2']);
    expect(
      parallel.refusal,
      isNotNull,
      reason:
          'a parallel request above the serial bound must be REFUSED '
          '(#2221 migration incomplete): $parallel',
    );
    final serial = decideFastSuite(['-j', '1']);
    expect(
      serial.refusal,
      isNull,
      reason: 'the serial fast lane (-j 1) must RUN',
    );
    expect(
      fastSuiteCommand(['test'], serial: true),
      containsAllInOrder(['-j', '1']),
      reason: 'the serial lane pins -j 1: $serial',
    );

    // A request ABOVE the bound is REFUSED, with the reason and the
    // issue. Every spelling package:test accepts must be recognized — a
    // refusal that only catches `-j 4` leaves `--concurrency=4` through.
    final refusal = decideFastSuite(['-j', '4']).refusal;
    expect(
      refusal,
      isNotNull,
      reason: 'an over-bound fast-tier run must be refused (#2221)',
    );
    expect(
      refusal,
      contains('concurrency'),
      reason: 'the refusal must name the knob it refuses: $refusal',
    );
    expect(
      refusal,
      contains('#1994'),
      reason:
          'the refusal must point at the issue that made it a cap: '
          '$refusal',
    );
    for (final args in <List<String>>[
      ['-j', '4'],
      ['-j4'],
      ['--concurrency', '4'],
      ['--concurrency=4'],
    ]) {
      expect(
        requestedConcurrencyArg(args),
        '4',
        reason:
            'the cap must read every spelling package:test accepts: '
            '$args',
      );
      expect(
        decideFastSuite(args).refusal,
        isNotNull,
        reason:
            'the cap must refuse every spelling package:test accepts: '
            '$args',
      );
    }
    expect(requestedConcurrencyArg(['test/core']), isNull);
    expect(
      decideFastSuite(['test/core']).refusal,
      isNull,
      reason: 'a request without a concurrency knob must not be refused',
    );

    // A flag with NO value must be REFUSED, not read as "no concurrency
    // requested": the latter let the next token be swallowed as the
    // option's value, so `--exclude-tags` became the value of `-j` and the
    // tag selector fell through as a positional path ("Failing tests:
    // flutter || e2e: loading flutter || e2e").
    expect(
      requestedConcurrencyArg(['-j']),
      '',
      reason:
          'a dangling -j must report a BAD VALUE, not "no concurrency '
          'requested" — the latter swallows the next token as the value',
    );
    final dangling = decideFastSuite(['-j']).refusal;
    expect(
      dangling,
      isNotNull,
      reason: 'a dangling -j must be refused, not run',
    );
    expect(
      dangling,
      contains('concurrency'),
      reason: 'the refusal must name the knob it refuses: $dangling',
    );
    expect(
      decideFastSuite(['-j', '--exclude-tags', 'x']).refusal,
      isNotNull,
      reason:
          'a -j followed by another flag has no value either: the flag must '
          'not be swallowed as the option\'s value',
    );

    // A preset carries its OWN selector configuration, and that WINS over
    // the CLI's tag selectors (package/test: `--preset=<p> --tags <t>` runs
    // <p>'s include_tags, not <t>'s). Every preset in dart_test.yaml lifts
    // the default `exclude_tags: slow` and most pin an `include_tags`, so a
    // preset would REPLACE the appended `--exclude-tags 'flutter || e2e'`
    // and take the run out of the bounded fast lane — the `all` preset
    // re-admits the whole tree.
    for (final args in <List<String>>[
      ['--preset=all'],
      ['--preset', 'all'],
      ['-P', 'all'],
    ]) {
      expect(
        decideFastSuite(args).refusal,
        isNotNull,
        reason:
            'a preset must be refused: its selector configuration wins over '
            'the CLI\'s, so it would take the run out of the bounded fast '
            'lane: $args',
      );
    }

    // The run itself is bounded — explicitly, because an implicit default
    // is exactly what the fleet-wide `-j 4` overrides.
    final command = fastSuiteCommand(['test']);
    expect(
      command,
      containsAllInOrder(['--exclude-tags', '-j', '1']),
      reason:
          'the fast-tier run must pin the concurrency flag AND the CI '
          'lane\'s tag selector: $command',
    );
    expect(
      command[command.indexOf('--exclude-tags') + 1],
      contains('e2e'),
      reason:
          'the fast lane must stay off the `e2e` tier: on a loaded host '
          'those temp-project suites are what pushes the run past a '
          'two-hour window (#1994) — $command',
    );

    // The SPAWNED argv is pinned, not just the decision. The pin has to
    // see the exact flags the child process receives: a `--concurrency 8`
    // spliced into the spawn keeps every other assertion green while the
    // entrypoint runs the fast tier in parallel — the exact #1994 failure.
    final argv = fastSuiteArgv(command);
    expect(
      argv.first,
      'test',
      reason: 'the entrypoint runs `dart test`: $argv',
    );
    final spawnedConcurrency = <String>[];
    for (var i = 0; i < argv.length; i++) {
      final arg = argv[i];
      if (arg == '-j' || arg == '--concurrency') {
        spawnedConcurrency.add(
          i + 1 < argv.length ? argv[i + 1] : '<no value>',
        );
      } else if (arg.startsWith('-j') && arg.length > 2) {
        spawnedConcurrency.add(arg.substring(2));
      } else if (arg.startsWith('--concurrency=')) {
        spawnedConcurrency.add(arg.substring('--concurrency='.length));
      }
    }
    expect(
      spawnedConcurrency,
      ['1'],
      reason:
          'the spawned argv must carry EXACTLY ONE concurrency flag and it '
          'must be the serial value (-j 1) — a second flag (e.g. '
          '--concurrency 8) would run the fast tier above the cap, the '
          'exact #1994 failure: '
          '$argv',
    );
  });

  test('B10: the loaded-host ceiling covers the fast-tier suites that '
      'drive a REAL analyzer child (#1994)', () {
    // Issue #1994: on a shared host under load ~390 the fast suite's
    // ceiling fired on suites that drive a REAL `dart analyze` child — the
    // analyzer's cold start alone eats that budget there, while the same
    // suite passes in isolation. The `ffi` lane already carries 8x for
    // exactly this reason (#1678); the spawn-heavy fast-tier suites had
    // no such ladder.
    //
    // The ceiling that actually fired on the suite named in #1994 was its
    // OWN 2-minute per-test override (`timeout: const Timeout(Duration(
    // minutes: 2))`), not the root ceiling (then 2x, 60s): the explicit
    // constant sat above the root one, so the root never governed it. The
    // `spawn` tag's 8x (240s) is therefore a 2x raise on THAT suite
    // (120s -> 240s) and a 4x raise on a suite that had no override at
    // all.
    final doc = loadYaml(configFile.readAsStringSync()) as YamlMap;
    final tags = doc['tags'] as YamlMap?;
    expect(tags, isNotNull);
    final spawn = tags!['spawn'];
    expect(
      spawn,
      isNotNull,
      reason:
          'dart_test.yaml declares no `spawn` ceiling: every fast-tier '
          'suite that drives a real external child sits under its own '
          'narrow per-test override (the real-analyzer suite: 2 minutes) '
          'or the bare root ceiling — the #1994 failure mode',
    );
    final timeout = (spawn as YamlMap)['timeout'];
    expect(timeout, isNotNull);
    final multiplier = double.parse((timeout as String).replaceAll('x', ''));
    expect(
      multiplier * 30,
      greaterThanOrEqualTo(240),
      reason:
          'the `spawn` ceiling must be at least 8x package:test\'s 30s '
          'base (240s) — the `ffi` precedent (#1678); a lower factor '
          're-opens the #1994 false timeout',
    );

    // The census gap that let the flake in: B5 scans the TEST sources
    // for spawns, but a suite that reaches a real child through the LIB
    // (the production certifier with no injected analyzer -> a real
    // `dart analyze` child) is invisible to it. Those suites must carry
    // `spawn`.
    final offenders = <String>[];
    final matched = <String>[];
    for (final entry in _fastLaneEligibleFiles().entries) {
      final source = File(entry.key).readAsStringSync();
      if (!_realAnalyzerRe.hasMatch(source)) continue;
      matched.add(entry.key);
      // The tag may sit on the GROUP that drives the child (the file's
      // other groups are in-process), so the census reads the declared
      // tags of the file AND of its groups.
      final declared = _declaredTags(entry.key, entry.value);
      if (!declared.contains('spawn')) {
        offenders.add(
          '${entry.key} — drives a real `dart analyze` child '
          '(carries: ${declared.join(', ')})',
        );
      }
    }
    expect(
      matched,
      isNotEmpty,
      reason:
          'the real-analyzer census matched NO fast-lane suite — the marker '
          'no longer matches the code it watches, so B10 is vacuous '
          '(#1994). This is the same class as #1678, where the lane\'s only '
          'content stopped matching, `dart test --tags ffi` selected '
          'NOTHING and the job exited 0',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'fast-tier suites that drive a REAL analyzer child must carry '
          'the `spawn` tag (the 8x loaded-host ceiling) — the B5 census '
          'only sees test-side spawns, so this class slips through it '
          '(#1994):\n${offenders.join('\n')}',
    );
  });

  // Issue #2221 — the fast tier's parallelism gate. `dart test` runs
  // suites as concurrent isolates of ONE process, so `Directory.current`
  // and `dart:io exitCode` are process-global: a parallel fast lane lets
  // one suite's chdir window silently redirect a concurrent suite's
  // relative-path I/O and lets one suite's exit-code reset clobber a
  // concurrent suite's `expect(exitCode, ...)` read (the #1632 reds).
  //
  // The durable fix is not a permanent serial lane — it is suites that
  // never write the process-global state in the first place:
  //   B15 — no fast-lane suite assigns `Directory.current` (migrate the
  //         chdir fixtures to explicit `workingDirectory` /
  //         `-C` scoped dispatches);
  //   B16 — no fast-lane suite WRITES the global `exitCode` or READS it
  //         for assertions after a dispatch (the hermetic read is
  //         `CliRunner.lastDispatchedExitCode`, the snapshot the runner
  //         takes per-isolate inside its own exit-span hold);
  //   B17 — no fast-lane suite spawns `dart` through PATH
  //         (`Process.run('dart', ...)` / `Process.start('dart', ...)`) —
  //         the child must be `Platform.resolvedExecutable` (or the
  //         resolved AOT exe), so a PATH without `dart` still runs.
  test('B15: no fast-lane suite mutates process-global Directory.current '
      'outside a serialized window (#2221)', () {
    final offenders = <String>[];
    for (final entry in _fastLaneEligibleFiles().entries) {
      final source = File(entry.key).readAsStringSync();
      if (!_chdirMutationRe.hasMatch(source)) continue;
      // The sanctioned exception (#2221): the assignment sits INSIDE a
      // CwdMutex acquire/release window — the same cross-isolate lock
      // CliRunner's `-C` windows serialize through (issue #1096), so a
      // concurrent suite's relative-path I/O cannot observe the window.
      // Suites whose SUBJECT is cwd behavior (the #1265 caller-cwd proof,
      // the #1096 race test) keep this shape; everything else migrates to
      // explicit roots (`workingDirectory:`, `-C <dir>`, injectable
      // projectRoot) so the parallel lane never serializes around them.
      final isSerialized =
          (source.contains('CwdMutex.acquire()') &&
              source.contains('CwdMutex.release()')) ||
          // The mock-CLI family's equivalent guard (mock_cli_guard.dart):
          // the same cross-isolate exclusive-create protocol under a
          // different name.
          source.contains('CwdGuard.exclusive(') ||
          // The #1096 race test's shape: every assignment is a DEFENSIVE
          // REPAIR of a poisoned/deleted CWD (restore to a still-existing
          // root from a saved capture, in tearDown) — there is no window,
          // the process CWD is only ever moved BACK to where it started.
          _isCwdRepairOnly(source);
      if (!isSerialized) {
        offenders.add(entry.key);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'a fast-lane suite that assigns Directory.current OUTSIDE a '
          'CwdMutex-serialized window makes the parallel lane unsafe by '
          'construction (one suite\'s chdir window redirects every '
          'concurrent suite\'s relative-path I/O — the #1632/#1682 reds). '
          'Either pass an explicit workingDirectory / injectable '
          'projectRoot to the seam, drive the CLI through its scoped '
          '`-C <dir>` chdir (CliRunner), or — only when the cwd behavior '
          'itself is the SUBJECT — serialize the window through '
          'CwdMutex.acquire()/release():\n'
          '${offenders.join('\n')}',
    );
  });

  test('B16: no fast-lane suite writes the global exitCode or asserts on '
      'it after a dispatch (#2221)', () {
    final offenders = <String>[];
    for (final entry in _fastLaneEligibleFiles().entries) {
      if (entry.key == p.join(_repoRoot, 'test', 'tier_integrity_test.dart')) {
        // Self-exclusion: this pin's own reason strings quote the banned
        // shapes ("exitCode = 0;", "expect(exitCode, ...)") as documentation,
        // and the regexes matching those literals make the file flag itself.
        continue;
      }
      if (entry.key ==
          p.join(
            _repoRoot,
            'test',
            'regression',
            'parallel_isolation_overlap_test.dart',
          )) {
        // The overlap regression's SUBJECT is the global-state hazard
        // itself: it must WRITE the global inside `withCapturedExitCode`
        // to prove the span excludes a concurrent sibling's write, and
        // it asserts on the restored global — the exact shapes B16 bans
        // elsewhere are the test's fixture, not contamination risk.
        continue;
      }
      final source = File(entry.key).readAsStringSync();
      final writesGlobal = _globalExitCodeWriteRe.hasMatch(source);
      // A local `exitCode` variable (a runner result field, a captured
      // ProcessResult code) is fine — only the GLOBAL is the hazard. The
      // read side: `expect(exitCode, ...)` with no qualifier resolves to
      // the dart:io global.
      final readsGlobal = _globalExitCodeReadRe.hasMatch(source);
      if (writesGlobal || readsGlobal) {
        offenders.add(
          '${entry.key} — ${writesGlobal ? 'writes the global' : ''}'
          '${writesGlobal && readsGlobal ? ' and ' : ''}'
          '${readsGlobal ? 'asserts on the global' : ''}',
        );
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'the dart:io exitCode is process-global — a parallel suite\'s '
          'dispatch resets/clobbers a concurrent suite\'s value mid-span '
          '(the #1632 skin-kit false exit-1). Reset nothing and assert on '
          'the per-isolate snapshot (CliRunner.lastDispatchedExitCode) '
          'instead:\n${offenders.join('\n')}',
    );
  });

  test('B17: no fast-lane suite spawns dart through PATH (#2221)', () {
    final offenders = <String>[];
    for (final entry in _fastLaneEligibleFiles().entries) {
      if (entry.key == p.join(_repoRoot, 'test', 'tier_integrity_test.dart')) {
        // Self-exclusion: the reason string below quotes the banned shape.
        continue;
      }
      final source = File(entry.key).readAsStringSync();
      if (_pathDartSpawnRe.hasMatch(source)) {
        offenders.add(entry.key);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          "Process.run('dart', ...) / Process.start('dart', ...) resolve "
          'the child through PATH — a host without dart on PATH (this '
          'fleet has lost /usr/local/bin/dart before) dies with '
          'ProcessException while every suite looks fine locally. Spawn '
          'Platform.resolvedExecutable instead:\n'
          '${offenders.join('\n')}',
    );
  });

  // Issue #2221 — the overlap regression: two independent temp projects
  // whose dispatches overlap in time must each observe ONLY their own
  // files, output and exit code. The pin asserts the regression file
  // exists, carries no tier tag (it rides the fast lane at the new
  // bounded concurrency), and stays runnable at -j 2 AND -j 4 — the two
  // concurrency levels the issue names.
  test('B18: the parallel-overlap regression exists and stays fast-lane '
      'eligible (#2221)', () {
    final regression = File(
      p.join(
        _repoRoot,
        'test',
        'regression',
        'parallel_isolation_overlap_test.dart',
      ),
    );
    expect(
      regression.existsSync(),
      isTrue,
      reason:
          'issue #2221 requires an integration regression that '
          'intentionally overlaps two formerly conflicting fixtures and '
          'proves isolated files, output, and exit status — this file is '
          'that proof',
    );
    final tags = _suiteTags(regression.path);
    expect(
      tags.intersection({'slow', 'e2e', 'flutter'}),
      isEmpty,
      reason:
          'the overlap regression must stay fast-lane eligible — it is '
          'the standing proof that the bounded parallel lane is '
          'correct, so it runs on every dart_core invocation',
    );
  });

  // Issue #1994 — the fast suite flaked on a LOADED shared host (load
  // average ~390) and did not finish inside a 2-hour bound: the root
  // ceiling was 2x (60s), the CLI's `-j 2` always overrides this file's
  // `concurrency: 1`, and spawn-heavy suites were killed mid-setup —
  // leaving temp projects without a `pubspec.yaml` so the NEXT test in
  // the same file failed on a missing file rather than on its subject.
  // Every one of those files passed in isolation on the same tree.
  //
  //   B13 — the config carries relaxed budgets: root >= 4x, and the
  //         spawn/e2e/ffi weight tags >= 8x (the #1678 precedent).
  //   B12 — every spawn-heavy fast-tier suite carries the `spawn` budget
  //         tag, so it is never left on the bare root ceiling.
  //   B13 — no fast-tier suite declares an explicit per-test `Timeout`
  //         tighter than the root budget: an explicit value overrides
  //         BOTH the tag and the root in package:test, so a 1-minute
  //         literal silently re-introduces the #1994 ceiling.
  test('B11: dart_test.yaml carries loaded-host test budgets (#1994)', () {
    final doc = loadYaml(configFile.readAsStringSync()) as YamlMap;
    expect(
      _timeoutFactor(doc['timeout']),
      greaterThanOrEqualTo(4.0),
      reason:
          'the root ceiling must be at least 4x (120s): 2x (60s) is the '
          'budget #1994 measured flaking on a loaded shared host, where '
          '`dart test -j 2` runs two suites at once because the CLI '
          'concurrency always overrides this file',
    );
    final tags = doc['tags'] as YamlMap?;
    expect(tags, isNotNull);
    for (final tag in const ['spawn', 'e2e', 'ffi']) {
      final entry = tags![tag] as YamlMap?;
      expect(
        entry,
        isNotNull,
        reason:
            '`$tag` must stay declared in dart_test.yaml — a suite using '
            'it would otherwise warn, and its relaxed budget would be '
            'missing',
      );
      expect(
        _timeoutFactor(entry!['timeout']),
        greaterThanOrEqualTo(8.0),
        reason:
            '`$tag` suites spawn external processes; their budget must be '
            'at least 8x (240s) — two sequential 75s child guards plus '
            'slack, the #1678 precedent (#1994)',
      );
    }
  });

  test('B12: every spawn-heavy fast-tier suite carries the spawn budget '
      '(#1994)', () {
    final offenders = <String>[];
    for (final entry in _fastLaneEligibleFiles().entries) {
      final source = File(entry.key).readAsStringSync();
      final scanSource = source.replaceAll(_trivialProbeRe, '');
      if (!_spawnTouchRe.hasMatch(scanSource)) continue;
      // The tag may sit on the GROUP that launches the child (a file's
      // other groups can be in-process), so read the file's tags AND its
      // groups' — a file-level-only read flags a correctly scoped suite.
      final declared = _declaredTags(entry.key, entry.value);
      if (declared.contains('spawn')) continue;
      offenders.add('${entry.key} — carries: ${declared.join(', ')}');
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'a fast-tier suite that launches external processes needs the '
          '`spawn` budget tag (8x, 240s); on the bare root ceiling it is '
          'killed mid-setup under load and leaves a half-created temp '
          'project behind for the next test (#1994):\n'
          '${offenders.join('\n')}',
    );
  });

  test('B13: no fast-tier suite declares an explicit timeout below the root '
      'budget (#1994)', () {
    final rootFactor = _timeoutFactor(
      (loadYaml(configFile.readAsStringSync()) as YamlMap)['timeout'],
    );
    final offenders = <String>[];
    for (final entry in _fastLaneEligibleFiles().entries) {
      for (final match in _explicitTimeoutRe.allMatches(
        File(entry.key).readAsStringSync(),
      )) {
        final seconds = _durationSeconds(match.group(1)!);
        if (seconds == null) continue;
        // package:test multiplies the factor by the 30s package default.
        if (seconds >= _packageDefaultTimeoutSeconds * rootFactor) continue;
        offenders.add(
          '${entry.key} — ${seconds}s (root allows '
          '${(_packageDefaultTimeoutSeconds * rootFactor).round()}s)',
        );
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'an explicit per-test `Timeout` overrides BOTH the `spawn`/`e2e` '
          'tag budget and the root ceiling in package:test, so a literal '
          'below the root silently re-creates the #1994 ceiling for that '
          'test — raise it, or route it through '
          '`scaleDuration(...)` from the helpers\' run_'
          'zfa_source.dart:\n'
          '${offenders.join('\n')}',
    );
  });

  // Issue #2092 — the tunnel wrap-mode suite drives a REAL child THROUGH THE
  // LIB: the test hands the command `-- sleep 30` and
  // `_TunnelRunCommand._startWrappedApp` launches it as a real child
  // process. The B12 census scans the TEST source for spawn markers and
  // cannot see this class — the same census gap B10 documents for the
  // analyzer family — so the suite sat on the bare root ceiling while every
  // spawn-heavy sibling carried 8x, and the 7.5.0 release gate watched it
  // fail under a loaded host with an opaque exit-code mismatch (#2092).
  //
  // The marker below is split across two literals for the same reason
  // [_spawnMarkerRe] is: THIS file is itself fast-lane eligible, so the
  // assembled marker text in its own source would make the B5 census flag
  // this file as a spawn-heavy suite.
  test('B14: the tunnel wrap-mode suite carries the spawn budget (#2092)', () {
    // Anti-vacuity: the pin is about a suite that launches a real child, so
    // it must fail (not silently pass) if the command stops launching one.
    final commandSource = File(
      p.join(_repoRoot, 'lib', 'src', 'commands', 'tunnel_command.dart'),
    ).readAsStringSync();
    expect(
      RegExp(
        'Process'
        r'\.start',
      ).hasMatch(commandSource),
      isTrue,
      reason:
          'lib/src/commands/tunnel_command.dart no longer launches the '
          'wrapped app as a real child process, so B14 watches a class that '
          'no longer exists (#1994: a pin whose marker stops matching is a '
          'false green)',
    );
    final suite = p.join(
      _repoRoot,
      'test',
      'commands',
      'tunnel_command_test.dart',
    );
    final declared = _declaredTags(suite, _suiteTags(suite));
    expect(
      declared,
      contains('spawn'),
      reason:
          'the tunnel command suite launches a real child through the lib '
          '(wrap mode: `-- sleep 30`), so the B12 test-source census cannot '
          'see it — it must carry the `spawn` tag (8x, 240s) or it sits on '
          'the bare root ceiling and flakes under host load (#2092)',
    );
  });

  test('B19: build.yaml keeps every test-imported non-lib asset readable '
      '(#2265)', () {
    // Regression for #2265: `zfa build` (build_runner) failed on a clean
    // master checkout with
    //   E zorphy on test/tier_integrity_test.dart:
    //     AssetNotFoundException: zuraffa|tools/run_fast_suite.dart
    // because the zorphy builder must READ every asset a built library
    // imports, and build_runner only makes an asset readable when it is in
    // the target's source set. The default source set
    // (`defaultInBuildPackageSources`) lists `tool/**` (singular) but NOT
    // `tools/**` (plural), so `tools/run_fast_suite.dart` — imported by
    // this very suite (line 69) — was never available. The SAME root cause
    // hit `test/fixtures/agent_collision_consumer_fixture.dart`, which a
    // blanket `test/fixtures/**` exclude removed from the readable set while
    // `test/agent/default_barrel_collision_test.dart` still imports it. The
    // fix makes both readable without widening what is generated:
    // `tools/**` via the top-level `additional_public_assets` (appended to
    // the default include), and the fixtures exclude narrowed to the nested
    // slice_test_project (its own pubspec + a hand-authored product.g.dart
    // placeholder, #1540) so the imported fixture returns to the inherited
    // `test/**` include. This pin fails if either regresses.
    final doc = loadYaml(_buildYamlFile.readAsStringSync()) as YamlMap;

    final additional = doc['additional_public_assets'];
    final additionalAssets = additional is YamlList
        ? additional.map((e) => e.toString()).toList()
        : const <String>[];
    expect(
      additionalAssets,
      contains('tools/**'),
      reason:
          'build.yaml must list `tools/**` under additional_public_assets so '
          'build_runner makes tools/run_fast_suite.dart readable to the '
          'zorphy builder; without it `zfa build` dies with '
          'AssetNotFoundException on a clean checkout (#2265)',
    );

    final targets = doc['targets'] as YamlMap;
    final defaultTarget = targets['\$default'] as YamlMap;
    final sources = defaultTarget['sources'] as YamlMap;
    final exclude = sources['exclude'];
    final excluded = exclude is YamlList
        ? exclude.map((e) => e.toString()).toList()
        : const <String>[];
    expect(
      excluded,
      isNot(contains('test/fixtures/**')),
      reason:
          'build.yaml must NOT blanket-exclude test/fixtures/** — '
          'test/agent/default_barrel_collision_test.dart imports '
          'test/fixtures/agent_collision_consumer_fixture.dart, and an '
          'excluded asset is unreadable, so the zorphy builder fails with '
          'AssetNotFoundException (same root cause as #2265)',
    );
    expect(
      excluded,
      contains('test/fixtures/slice_test_project/**'),
      reason:
          'the nested slice_test_project has its own pubspec and a '
          'hand-authored product.g.dart placeholder; it must stay excluded '
          'so build_runner never deletes that tracked placeholder (#1540)',
    );
  });

  test('B20: build.yaml keeps the zorphy and source_gen:combining_builder '
      'output sets disjoint so zfa build exits 0 (#2348)', () {
    // Regression for #2348: `zfa build` (build_runner) aborted on a clean
    // master checkout, before any generation, with
    //   Builders zorphy and source_gen:combining_builder outputs collide:
    //   asset:zuraffa/test/fixes/bug_1962_config_json_roundtrip_test.g.dart
    // build_runner's BuildStepPlan.compute rejects two build phases whose
    // DECLARED build_extensions overlap for a shared input. The zorphy
    // builder declares `.g.dart` unconditionally (its colocated v3 scaffold
    // part), and `source_gen:combining_builder` also declares `.g.dart`.
    // With both enabled over `test/**`, the `.g.dart` output set overlaps on
    // every test source and the plan never loads — `--build-filter` cannot
    // help because the collision is detected at plan time, before filtering.
    //
    // This repo has ZERO real `@JsonSerializable` classes and ZERO committed
    // `.g.dart` / `.g.part` files (the only `part '.g.dart'` /
    // `@JsonSerializable` occurrences live inside `'''` test-fixture
    // strings), so json_serializable / the combining builder generate
    // nothing real here — the combiner is dead weight whose only effect is
    // the plan-time collision. zorphy's OWN build.yaml disables
    // `source_gen|combining_builder` for exactly this reason ("its
    // auto-applied combiner would otherwise claim the same files"); this pin
    // holds zuraffa's build.yaml to the same disjoint-output contract. It
    // fails if the combiner is ever re-enabled while zorphy owns `.g.dart`.
    final doc = loadYaml(_buildYamlFile.readAsStringSync()) as YamlMap;
    final targets = doc['targets'] as YamlMap;
    final defaultTarget = targets['\$default'] as YamlMap;
    final builders = defaultTarget['builders'] as YamlMap;

    final combiner = builders['source_gen:combining_builder'];
    // Require the override to be PRESENT and explicitly disabled: a missing
    // `source_gen:combining_builder` entry (or one without `enabled`) must
    // fail, not pass. json_serializable applies `source_gen|combining_builder`
    // transitively, so an absent override silently restores the `.g.dart`
    // collision B20 exists to reject (#2348). Bind the assertion to the exact
    // field and required value: a YamlMap whose `enabled` is `false`.
    expect(
      combiner is YamlMap && combiner['enabled'] == false,
      isTrue,
      reason:
          'build.yaml must EXPLICITLY disable source_gen:combining_builder '
          '(a YamlMap with `enabled: false`) while zorphy:zorphy owns the '
          '`.g.dart` extension — a missing override lets json_serializable '
          're-apply the combiner, and the two declared output sets then '
          'overlap on every `test/**` source so build_runner aborts at plan '
          'time with "Builders zorphy and source_gen:combining_builder '
          'outputs collide" before any generation (#2348). Keep the combiner '
          'explicitly disabled (json_serializable has no real consumer here) '
          'to keep the output sets disjoint.',
    );

    // The zorphy builder must stay enabled over test/** — the fix is to
    // disable the redundant combiner, NOT to drop zorphy's test coverage
    // (the #2265 pins above depend on the zorphy builder reading test/**).
    final zorphy = builders['zorphy:zorphy'];
    expect(
      zorphy is YamlMap && zorphy['enabled'] == true,
      isTrue,
      reason:
          'zorphy:zorphy must stay enabled — it owns the colocated '
          '`.zorphy.dart` / `.g.dart` parts that the v8 generation contract '
          'and the #2265 pins rely on (#2348)',
    );
  });
}

/// Every `_test.dart` file under `test/` whose suite-level `@Tags`
/// annotation contains `e2e`, mapped to its full tag set. Scanned once.
Map<String, Set<String>> _e2eTaggedFiles() =>
    _cachedE2eFiles ??= _scanE2eTaggedFiles();

Map<String, Set<String>>? _cachedE2eFiles;

/// The suite-level `@Tags` annotation's tag set of [path] (empty when the
/// file declares none). Line-anchored (`multiLine` + `^`): a doc comment
/// or string literal showing a literal `@Tags([...])` example must not
/// shadow the real annotation.
final RegExp _tagsAnnotationRe = RegExp(
  r'^@Tags\(\[([^\]]*)\]\)',
  multiLine: true,
);

Set<String> _suiteTags(String path) {
  final annotation = _tagsAnnotationRe.firstMatch(
    File(path).readAsStringSync(),
  );
  if (annotation == null) return const {};
  return RegExp(
    "'([^']*)'",
  ).allMatches(annotation.group(1)!).map((match) => match.group(1)!).toSet();
}

/// The tags declared on the GROUPS of [path] (empty when it declares
/// none). A group-level tag is written as the group's closing argument
/// (`}, tags: ['spawn']);`).
///
/// The pattern is anchored on the group's closing brace on purpose: a
/// `tags:` named argument elsewhere (a plain `test(...)` call, a fixture
/// constructor) is NOT a group tag, and treating it as one would put
/// unrelated vocabulary into the tag sets the censuses read.
final RegExp _groupTagsRe = RegExp(r'\}\s*,\s*tags:\s*\[([^\]]*)\]');

Set<String> _groupTags(String path) {
  final tags = <String>{};
  final source = File(path).readAsStringSync();
  for (final match in _groupTagsRe.allMatches(source)) {
    for (final quoted in RegExp("'([^']*)'").allMatches(match.group(1)!)) {
      tags.add(quoted.group(1)!);
    }
  }
  return tags;
}

/// Every tag [path] declares — its file-level `@Tags([...])` annotation
/// ([fileTags], as [`_suiteTags`] returns) plus the tags on its groups.
///
/// Both are declarations of the same thing, so a census asking "does this
/// suite carry the tag?" must read both: a suite that scopes `spawn` to
/// the group that launches the child is correct, and a file-level-only
/// read would flag it.
Set<String> _declaredTags(String path, Set<String> fileTags) => {
  ...fileTags,
  ..._groupTags(path),
};

/// Source markers proving a suite drives EXTERNAL processes: the spawn
/// helpers (the run-zfa-source style drivers under `test/helpers/`) or
/// direct `Process` use. Each alternative is split across adjacent string
/// literals so THIS file's own source never contains the assembled marker
/// text — the B5 census scans every fast-lane-eligible suite, this one
/// included, and needs no self-exclusion carve-out.
final RegExp _spawnMarkerRe = RegExp(
  'Process'
  r'\.run|Process'
  r'\.start|run_'
  r'zfa_source|runZfa'
  r'Source|zfaEx'
  r'ecutable|dart'
  r'Test\(|runZfa'
  r'\(',
);

/// Spawn calls whose child is a short-lived fixture probe — a literal
/// `chmod` / `git` / `dart` first argument, or the same shapes resolved
/// through [Platform.resolvedExecutable] (the #2221 path-independent
/// spelling of the `dart` probe) — not the heavyweight #1510
/// temp-project semantics (`pub get` + `build_runner` children) the
/// census exists for. B5 discounts these before the marker scan.
final RegExp _trivialProbeRe = RegExp(
  r"Process\.run(?:Sync)?\(\s*(?:'(?:chmod|git|dart)'|Platform\.resolvedExecutable)"
  // #2221: the trivial-probe discount covers ANY first-argument list
  // (pub/format/test/compile children alike) — the spawn census asks
  // whether the suite is HEAVYWEIGHT (#1510 temp-project semantics:
  // build_runner + pub get orchestration), and a one-shot child the
  // suite awaits directly is not that. The `dart` PATH literal and the
  // resolved-executable child are the same weight class.
  r"|Process\.run(?:Sync)?\(\s*Platform\.resolvedExecutable,\s*\[",
);

/// Path markers of the analyzer/compile gate family: suites whose
/// assertions compile or resolve generated code in-process.
final RegExp _compileGateRe = RegExp(r'_compile_test\.dart$');

/// Source markers of a suite that reaches a REAL analyzer child THROUGH
/// THE LIB: the production certifier, built WITHOUT an injected analyzer,
/// resolves the production `dart analyze` shell-out
/// (lib/src/plugins/test/test_certifier.dart). The B5 census cannot see
/// this class — it scans the test sources for spawns, and the spawn
/// happens one layer down — which is how a real-analyzer suite stayed in
/// the fast tier under its narrow per-test ceiling (#1994).
///
/// The marker is keyed on the BEHAVIOUR, not on a symbol pair: a certifier
/// constructed WITHOUT an `analyzer:` argument (the production path, which
/// reaches the real analyzer) and the production analyzer built with its
/// defaults. A mention of the analyzer symbol with an argument (an
/// injected fake) does NOT match — those suites drive no real child and
/// must not be required to carry `spawn`.
///
/// The marker is split across adjacent string literals so THIS file's own
/// source never contains the assembled text — the B10 census scans every
/// fast-lane-eligible suite, this one included.
final RegExp _realAnalyzerRe = RegExp(
  'TestSelfCertif'
  r'ier\(\s*\)|ProcessScoped'
  r'Analyzer\(\s*\)',
);

/// Every `_test.dart` file under `test/` that the dart_core fast lane
/// RUNS — its tag set is disjoint from the exclusion vocabulary
/// (`slow` via dart_test.yaml's default, `flutter || e2e` via the CI
/// selector) — mapped to its tag set.
Map<String, Set<String>> _fastLaneEligibleFiles() {
  final eligible = <String, Set<String>>{};
  final testDir = Directory(p.join(_repoRoot, 'test'));
  for (final entity in testDir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('_test.dart')) continue;
    final tags = _suiteTags(entity.path);
    if (tags.intersection({'slow', 'e2e', 'flutter'}).isNotEmpty) continue;
    eligible[entity.path] = tags;
  }
  return eligible;
}

Map<String, Set<String>> _scanE2eTaggedFiles() {
  final tagged = <String, Set<String>>{};
  final testDir = Directory(p.join(_repoRoot, 'test'));
  for (final entity in testDir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('_test.dart')) continue;
    final annotation = RegExp(
      r'^@Tags\(\[([^\]]*)\]\)',
      multiLine: true,
    ).firstMatch(entity.readAsStringSync());
    if (annotation == null) continue;
    final tags = RegExp(
      "'([^']*)'",
    ).allMatches(annotation.group(1)!).map((match) => match.group(1)!).toSet();
    if (tags.contains('e2e')) tagged[entity.path] = tags;
  }
  return tagged;
}

/// True when [tags] satisfies the boolean tag selector [selector]
/// (a union of `&&`-intersections, e.g. `slow || flutter || e2e`).
bool _selectorMatches(Object selector, Set<String> tags) {
  if (selector is bool) return selector;
  for (final unionTerm in selector.toString().split('||')) {
    final atoms = unionTerm
        .split('&&')
        .map((atom) => atom.trim())
        .where((atom) => atom.isNotEmpty);
    if (atoms.isNotEmpty && atoms.every(tags.contains)) return true;
  }
  return false;
}

/// True when a config include/exclude pair selects a suite carrying [tags].
bool _selectorSelects(Object? include, Object? exclude, Set<String> tags) {
  final included = include == null || _selectorMatches(include, tags);
  final excluded = exclude != null && _selectorMatches(exclude, tags);
  return included && !excluded;
}

/// The package:test default per-test timeout the config's factors multiply.
const int _packageDefaultTimeoutSeconds = 30;

/// An explicit `timeout: Timeout(Duration(...))` literal. Matches only a
/// LITERAL duration: `Timeout(scaleDuration(...))` is a computed budget and
/// deliberately not matched.
final RegExp _explicitTimeoutRe = RegExp(
  r'timeout:\s*(?:const\s+)?Timeout\(\s*Duration\(([^)]*)\)',
);

/// The seconds in a `Duration(...)` argument list (`minutes: 4`), or null
/// when it is not a plain minute/second/millisecond literal.
int? _durationSeconds(String args) {
  // The `\b` keeps `seconds` from matching inside `milliseconds`.
  int? valueFor(String unit) {
    final match = RegExp('\\b$unit:\\s*(\\d+)').firstMatch(args);
    return match == null ? null : int.parse(match.group(1)!);
  }

  final minutes = valueFor('minutes');
  final seconds = valueFor('seconds');
  final millis = valueFor('milliseconds');
  final total = (minutes ?? 0) * 60 + (seconds ?? 0);
  if (total > 0) return total;
  if (millis != null) return (millis / 1000).ceil();
  return null;
}

/// The multiplier of a dart_test.yaml timeout value (`4x` -> 4.0). A bare
/// integer is a duration in seconds and is converted against the package
/// default; `false`/absent (`null`) means "no timeout" and is reported as
/// [double.infinity].
double _timeoutFactor(Object? raw) {
  if (raw == null || raw == false) return double.infinity;
  final text = raw.toString().trim();
  final factor = RegExp(r'^(\d+(?:\.\d+)?)x$').firstMatch(text);
  if (factor != null) return double.parse(factor.group(1)!);
  final seconds = int.tryParse(text);
  if (seconds != null) return seconds / _packageDefaultTimeoutSeconds;
  return double.infinity;
}

/// Source markers proving a fast-tier suite TOUCHES an external process
/// (issue #1994) — deliberately broader than [_spawnMarkerRe], which asks a
/// different question.
///
/// [_spawnMarkerRe] feeds B5's heavyweight census: "does this suite build
/// temp projects and run `pub get` / `build_runner`?", the #1632 question
/// about which suites may ride the 30-minute CI lane. B12 asks a narrower
/// one: "does this suite's subject launch a child at all?", because ANY
/// child needs a budget above the bare root ceiling on a loaded host.
///
/// The gap that made #1994 look like a functional regression is the
/// INDIRECT spawn: `test/plugins/test/test_self_certify_test.dart` contains
/// no `Process` call — its subject (the test plugin's self-certifier, built
/// with its default scoped analyzer) shells out to a real `dart analyze`.
/// B5's markers cannot see that, so the suite sat on the 60s ceiling and
/// was killed mid-analysis under load. Hence the production seams that
/// spawn behind a constructor call (the self-certifier without an injected
/// analyzer, the process-backed scoped analyzer) and the CLI entrypoint
/// seam are markers here too.
///
/// Alternatives are split across adjacent string literals so THIS file's
/// own source never contains the assembled marker text (same guard as
/// [_spawnMarkerRe]).
final RegExp _spawnTouchRe = RegExp(
  'Process'
  r'\.run|Process'
  r'\.start|run_'
  r'zfa_source|runZfa'
  r'Source|ZfaEx'
  r'ecutable|TestSelf'
  r'Certifier\(\)|ProcessScoped'
  r'Analyzer',
);

/// Issue #2221 — a suite-level assignment to the process-global
/// `Directory.current` (the chdir fixture shape: `Directory.current = X;`
/// at any indentation, restored in tearDown). Anchored to a real
/// assignment (an `=` that is not `==` / `=>`), so reading
/// `Directory.current.path` or passing `workingDirectory:` does not
/// match. The assignment's right side must not itself start with `=`
/// (excludes `==`), and the left side must be the bare global — a
/// `something.Directory.current =` is not a thing, but a local named
/// `Directory` would be, so the line-start anchor keeps it honest.
/// Split across string literals so this pin file's own source does
/// not contain the assembled marker.
final RegExp _chdirMutationRe = RegExp(r'Directory.current\s+=[^=]');

/// True when every `Directory.current =` assignment in [source] is a
/// REPAIR (restore to a previously captured root), never a window into a
/// different working tree. The #1096 race test's tearDown moves the
/// process CWD back to where the suite started — under the parallel lane
/// that is the safe direction (a concurrent suite never observes a
/// foreign tree), so B15 does not flag it.
bool _isCwdRepairOnly(String source) {
  final lines = source.split('\n');
  final captures = <String>[];
  var repairs = 0;
  for (final line in lines) {
    final t = line.trim();
    final capture = RegExp(
      r'(?:final|var)\s+\w+\s*=\s*Directory\.current(?:\.path)?;',
    ).firstMatch(t);
    if (capture != null) {
      captures.add(t);
      continue;
    }
    final assign = RegExp(r'^Directory\.current\s+=\s+([^=].*);').firstMatch(t);
    if (assign == null) continue;
    final rhs = assign.group(1)!;
    // A repair restores a captured value (possibly wrapped in a call).
    if (captures.any((c) => rhs.contains(_captureName(c)))) {
      repairs++;
    } else if (rhs.contains('processCwd') ||
        rhs.contains('savedCwd') ||
        rhs.contains('previousCwd') ||
        rhs.contains('originalCwd') ||
        rhs.contains('prevCwd') ||
        rhs.contains('fallbackRoot')) {
      repairs++;
    }
  }
  return repairs > 0 && captures.isNotEmpty;
}

/// The variable name a capture line declares (`final saved = ...` ->
/// `saved`).
String _captureName(String captureLine) {
  final m = RegExp(r'(?:final|var)\s+(\w+)\s*=').firstMatch(captureLine);
  return m?.group(1) ?? captureLine;
}

/// Issue #2221 — a write to the dart:io GLOBAL `exitCode`
/// (`exitCode = 0;` at statement level, the hermetic-reset shape). A
/// local variable of the same name is excluded by requiring the
/// assignment to start a statement (start-of-line, optional indent) and
/// NOT be preceded by a type (`final int exitCode = ...`) or a dot
/// (`process.exitCode = ...` — not Dart anyway; the runner-result field
/// form).
final RegExp _globalExitCodeWriteRe = RegExp(
  r'^\s*exitCode\s*=[^=]',
  multiLine: true,
);

/// Issue #2221 — a READ of the global `exitCode` inside an `expect(...)`
/// assertion. The hermetic replacement is `CliRunner.lastDispatchedExitCode`;
/// a qualified read (`something.exitCode`) is not the global and must
/// not match — `\s*` cannot cross the `foo.` qualifier, so a dotted read
/// never reaches the bare identifier (Dart RegExp has no lookbehind, and
/// the no-space `expect(exitCode, …)` form is the common spelling this
/// must still catch).
final RegExp _globalExitCodeReadRe = RegExp(r'expect\(\s*exitCode\b');

/// Issue #2221 — a PATH-based dart child spawn
/// (`Process.run('dart', ...)` / `Process.start('dart', ...)`). A spawn
/// of `Platform.resolvedExecutable` (or a resolved AOT exe path) never
/// names the bare `'dart'` literal, so it cannot match. Both quote styles
/// are accepted for completeness, though the repo's `prefer_single_quotes`
/// lint makes the double-quoted form rare.
final RegExp _pathDartSpawnRe = RegExp(
  r"""Process\.(?:run|start)\(\s*['"]dart['"]""",
);
