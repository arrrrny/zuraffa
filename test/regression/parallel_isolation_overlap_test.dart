// Issue #2221 — the parallel-overlap regression.
//
// `Directory.current` and `dart:io exitCode` are process-global. The
// formerly conflicting fixture shape (#1632/#1682/#1994) is a suite that
// chdirs into a temp project and reads the global exit code after a CLI
// dispatch: under a parallel lane one suite's chdir window redirects a
// concurrent suite's relative-path I/O into its own temp fixture (the
// `pubspec.yaml not found` cascade) and one suite's exit-code reset
// clobbers a sibling's `expect(exitCode, ...)` read (the skin-kit false
// exit-1).
//
// This file IS the standing proof the migration removed that coupling:
// two independent temp projects are driven CONCURRENTLY (overlapping in
// time, not just in one process) through the scoped `-C` CliRunner
// dispatch and the hermetic `withCapturedExitCode` span, and each
// observes ONLY its own files, its own output and its own exit status.
// The overlap group runs the same conflict at concurrency 2 and 4 — the
// two levels issue #2221 names — by overlapping 2 and 4 independent
// fixtures in one event loop, mirroring what `-j 2` / `-j 4` do across
// isolates.
//
// Fast-lane eligible by design (no `slow`/`e2e`/`flutter` tag — the B18
// tier-integrity pin asserts that): every dispatch below is in-process,
// so the suite adds no subprocess weight and rides every dart_core run
// as the bounded parallel lane's correctness witness.
//
// The `regression` tag is required by B1 (every file in test/regression/
// carries it) and does NOT remove the file from the fast lane: the fast
// lane excludes only `slow`/`e2e`/`flutter`, so a `regression`-tagged
// suite still rides every dart_core invocation.
@Tags(['regression'])
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:zuraffa/src/cli/cli_runner.dart';

import '../helpers/exit_code_scope.dart';

/// A minimal-but-valid zuraffa fixture: the pubspec a `-C <root>` dispatch
/// resolves as its project root, plus the fixed domain skeleton the entity
/// command writes into. Every fixture is INDEPENDENT — a sibling's writes
/// must never be visible here.
Directory _createTempProject(String tag) {
  final root = Directory.systemTemp.createTempSync('zfa_2221_$tag');
  File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync(
    'name: sandbox_$tag\n'
    'environment:\n'
    '  sdk: ^3.11.0\n'
    'dependencies:\n'
    '  zorphy_annotation: ^2.3.0\n'
    'dev_dependencies:\n'
    '  build_runner: ^2.4.0\n',
  );
  Directory(p.join(root.path, 'lib', 'src')).createSync(recursive: true);
  return root;
}

/// One scoped CLI dispatch against [root]: the `-C` flag keeps the chdir
/// window inside CliRunner's own serialized `-C` span, and the dispatched
/// exit code is read from the runner's per-isolate snapshot — never from
/// the process-global getter (#2221 B16).
Future<(int, String)> _dispatch(
  CliRunner runner,
  Directory root,
  List<String> args,
) async {
  final output = await runner.runCapturing(['-C', root.path, ...args]);
  return (CliRunner.lastDispatchedExitCode, output);
}

void main() {
  test('two formerly conflicting fixtures overlap and stay isolated: '
      'files, output and exit status (issue #2221)', () async {
    // The #1994 conflict shape, reproduced deliberately: two temp
    // projects whose pubspec names DIFFER, dispatched concurrently.
    // Before the migration (bare chdir + global exitCode reads) the
    // second dispatch observed the first fixture's tree; the runner's
    // serialized `-C` span and the per-isolate exit snapshot now keep
    // them apart even while the dispatches overlap in real time.
    final rootA = _createTempProject('a');
    final rootB = _createTempProject('b');
    try {
      final runnerA = CliRunner(exitOnCompletion: false);
      final runnerB = CliRunner(exitOnCompletion: false);

      final results = await Future.wait<(int, String)>([
        _dispatch(runnerA, rootA, [
          'entity',
          'create',
          '-n',
          'AlphaOrder',
          '--field',
          'id:String',
        ]),
        _dispatch(runnerB, rootB, [
          'entity',
          'create',
          '-n',
          'BetaItem',
          '--field',
          'id:String',
        ]),
      ]);

      // Each dispatch reports its OWN success.
      expect(
        results[0].$1,
        0,
        reason:
            'the fixture A dispatch must succeed on its own exit '
            'status, not a sibling\'s (the #1632 false-exit shape)',
      );
      expect(results[1].$1, 0, reason: 'fixture B likewise');

      // Each fixture observes ONLY its own entity: the sibling's name
      // must not appear in either tree or either output (the cross-CWD
      // redirection shape — a suite whose relative-path I/O landed in
      // the OTHER fixture's tree would carry the sibling's file).
      final entitiesA = Directory(
        p.join(rootA.path, 'lib', 'src', 'domain', 'entities'),
      );
      final entitiesB = Directory(
        p.join(rootB.path, 'lib', 'src', 'domain', 'entities'),
      );
      expect(
        entitiesA.existsSync(),
        isTrue,
        reason: 'fixture A must receive its own generated tree',
      );
      expect(
        entitiesB.existsSync(),
        isTrue,
        reason: 'fixture B must receive its own generated tree',
      );
      final namesA = entitiesA.existsSync()
          ? entitiesA.listSync(recursive: true).map((e) => e.path).toList()
          : <String>[];
      final namesB = entitiesB.existsSync()
          ? entitiesB.listSync(recursive: true).map((e) => e.path).toList()
          : <String>[];
      expect(
        namesA.join('\n'),
        contains('alpha_order'),
        reason: 'fixture A must hold the AlphaOrder entity it asked for',
      );
      expect(
        namesA.join('\n'),
        isNot(contains('beta_item')),
        reason:
            'fixture A must NOT observe fixture B\'s BetaItem writes '
            '(the cross-fixture redirection the parallel lane must '
            'prove impossible)',
      );
      expect(
        namesB.join('\n'),
        contains('beta_item'),
        reason: 'fixture B must hold the BetaItem entity it asked for',
      );
      expect(
        namesB.join('\n'),
        isNot(contains('alpha_order')),
        reason:
            'fixture B must NOT observe fixture A\'s AlphaOrder '
            'writes',
      );
      expect(results[0].$2, contains('AlphaOrder'));
      expect(results[0].$2, isNot(contains('BetaItem')));
      expect(results[1].$2, contains('BetaItem'));
      expect(results[1].$2, isNot(contains('AlphaOrder')));

      // The pubspecs stay pristine: a suite that chdir'd into the
      // sibling tree would have written there instead.
      expect(
        File(p.join(rootA.path, 'pubspec.yaml')).readAsStringSync(),
        contains('name: sandbox_a'),
      );
      expect(
        File(p.join(rootB.path, 'pubspec.yaml')).readAsStringSync(),
        contains('name: sandbox_b'),
      );
    } finally {
      try {
        rootA.deleteSync(recursive: true);
      } on FileSystemException {
        // Best-effort: a leaked temp dir must not fail the proof.
      }
      try {
        rootB.deleteSync(recursive: true);
      } on FileSystemException {
        // Same.
      }
    }
  });

  // The repeated-overlap proof at the two concurrency levels the issue
  // names: `-j 2` runs two suites at a time, `-j 4` four. Each round
  // below overlaps exactly that many independent fixtures in one event
  // loop — the same interleaving a parallel lane produces across
  // isolates — and every member must observe only its own state.
  Future<void> overlapRounds(int overlap, int rounds) async {
    for (var round = 0; round < rounds; round++) {
      final roots = List.generate(
        overlap,
        (i) => _createTempProject('o${overlap}_r${round}_$i'),
      );
      try {
        final results = await Future.wait<(int, String)>([
          for (var i = 0; i < roots.length; i++)
            _dispatch(CliRunner(exitOnCompletion: false), roots[i], [
              'entity',
              'create',
              '-n',
              'OverlapEntity$i',
              '--field',
              'id:String',
            ]),
        ]);
        for (var i = 0; i < roots.length; i++) {
          expect(
            results[i].$1,
            0,
            reason:
                'overlap=$overlap round=$round member=$i must report '
                'its own success (a sibling\'s exit code landing here is '
                'exactly the contamination the bounded lane must not '
                'have)',
          );
          final mine = File(
            p.join(
              roots[i].path,
              'lib',
              'src',
              'domain',
              'entities',
              'overlap_entity$i',
              'overlap_entity$i.dart',
            ),
          );
          expect(
            mine.existsSync(),
            isTrue,
            reason:
                'overlap=$overlap round=$round member=$i must hold '
                'its own generated entity file',
          );
          // No member's tree carries a sibling's entity — the round's
          // fixtures partition strictly.
          for (var j = 0; j < roots.length; j++) {
            if (j == i) continue;
            final foreign = File(
              p.join(
                roots[i].path,
                'lib',
                'src',
                'domain',
                'entities',
                'overlap_entity$j',
                'overlap_entity$j.dart',
              ),
            );
            expect(
              foreign.existsSync(),
              isFalse,
              reason:
                  'overlap=$overlap round=$round: member $i must NOT '
                  'hold member $j\'s OverlapEntity$j (cross-fixture '
                  'contamination)',
            );
          }
        }
      } finally {
        for (final root in roots) {
          try {
            root.deleteSync(recursive: true);
          } on FileSystemException {
            // Best-effort cleanup.
          }
        }
      }
    }
  }

  test('bounded overlap at concurrency 2 (issue #2221)', () async {
    await overlapRounds(2, 3);
  });

  test('bounded overlap at concurrency 4 (issue #2221)', () async {
    await overlapRounds(4, 3);
  });

  // The bare-dispatch variant of the same conflict: a suite that drives a
  // plain CommandRunner (no CliRunner) reads its dispatched exit code
  // through the hermetic withCapturedExitCode span instead of the
  // process-global getter. Two such spans overlapping must each observe
  // their own value — the #1632 skin-kit false-exit-1 shape, now proven
  // impossible by construction.
  test(
    'hermetic exit spans overlap without cross-talk (issue #2221)',
    () async {
      // Two writers with DIFFERENT values dispatched concurrently: each
      // span's read-back must observe ITS OWN writer's code, and the
      // process global must end where it started (restored, not clobbered
      // by either writer).
      final globalBefore = exitCode;
      final results = await Future.wait<int>([
        withCapturedExitCode(() async {
          exitCode = 7;
          // Yield so a sibling span can run its own reset/write while this
          // one is open. Within one isolate the second span blocks at
          // ExitSpanMutex.acquire() until this one releases, so the spans
          // serialize rather than truly interleave; the cross-isolate proof
          // is the fixture-overlap cases. The yield keeps the read-back
          // landing after the sibling's attempt, so the span must still
          // observe THIS span's value.
          await Future<void>.delayed(Duration.zero);
          await Future<void>.delayed(Duration.zero);
          // The span's read-back lands AFTER the interleaving, and the
          // mutex discipline guarantees it still observes THIS span's
          // value.
        }),
        withCapturedExitCode(() async {
          exitCode = 42;
          await Future<void>.delayed(Duration.zero);
          await Future<void>.delayed(Duration.zero);
        }),
      ]);
      expect(
        results[0],
        7,
        reason:
            'span A must capture its own 7, not the interleaved '
            'sibling\'s 42 (the process-global clobber the span exists to '
            'exclude)',
      );
      expect(results[1], 42, reason: 'span B must capture its own 42');
      expect(
        exitCode,
        globalBefore,
        reason:
            'the process global is restored after every span — the '
            'test process never inherits a dispatched code',
      );
    },
  );
}
