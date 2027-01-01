// The fast tier's sanctioned entrypoint (issue #1994; bounded parallel at the
// fleet cap since #2659 removed the last process-global `Directory.current`
// WRITERS/assignments — the remaining references are read-only readers —
// see `fastSuiteConcurrency`).
//
// WHY THIS EXISTS
// ---------------
// The fast tier runs bounded PARALLEL by default (since #2659 — see the
// `fastSuiteConcurrency` doc), and either way the cap lives HERE, not
// only in dart_test.yaml:
//
// `dart_test.yaml`'s `concurrency: N` alone does NOT hold the line:
// package:test resolves `concurrency => _concurrency ?? defaultConcurrency`
// (test_core's Configuration), so a CLI `-j 2` overrides the config
// SILENTLY. Issue #1994 is the bill for that: on a shared host under load
// ~390 the fleet-wide `dart test -j 2` produced spawn-ceiling false
// timeouts AND cross-suite CWD contamination (`pubspec.yaml not found`
// mid-setup) — every failing suite green in isolation.
//
// WHAT CHANGED IN #2221
// ---------------------
// The contamination had exactly three process-global causes, and all
// three are now gone from the fast lane (tier-integrity pins B15/B16/B17
// enforce it):
//   - suites that chdir'd the process now pass explicit `workingDirectory`
//     / `-C` scoped dispatches / injectable `projectRoot` seams;
//   - suites that reset or asserted on the global `exitCode` now read the
//     per-isolate `CliRunner.lastDispatchedExitCode` snapshot inside the
//     runner's own exit-span hold, or the hermetic
//     `test/helpers/exit_code_scope.dart` span;
//   - every dart child resolves through `Platform.resolvedExecutable`
//     (or the compiled AOT exe), never PATH.
// The standing proof is test/regression/parallel_isolation_overlap_test.dart
// (pin B18): two formerly conflicting fixtures driven CONCURRENTLY, at
// the concurrency levels #2221 names, each observing only its own files,
// output and exit status.
//
// So the default is bounded PARALLEL at the fleet cap (`-j 2`) — #2659 removed
// the last process-global `Directory.current` WRITERS/assignments (zero
// writers repo-wide; the remaining references are read-only readers in the
// sync/release tests, and the release slice is green under `-j 4`), superseding
// #2221's serial revert for the default. A parallel
// request above the bound is still REFUSED — unbounded parallelism stays off
// the table on shared hosts (fleet guard: cap 2). `--serial` remains `-j 1`
// for debugging.
//
// WHAT IT RUNS
// ------------
// The same lane CI's `dart_core` job runs — `dart test test` minus the
// `flutter` and `e2e` tiers (the slow tier stays excluded by
// dart_test.yaml's default `exclude_tags: slow`). The `e2e` suites drive
// real temp projects (`dart pub get` + `build_runner`); on a loaded host
// they are what pushes the fast tier past a two-hour window (#1994),
// while CI's fast lane measures ~12 minutes.
//
// USAGE
// -----
//   dart run tools/run_fast_suite.dart            # the fast tier, -j 2
//   dart run tools/run_fast_suite.dart --serial   # the fast tier, -j 1
//   dart run tools/run_fast_suite.dart test/core  # a subset, -j 2
//
// ENVIRONMENT
// -----------
//   ZFA_TEST_TIMEOUT_SCALE  stretch the helper budgets on a slow host (see
//                           test/README.md). The `spawn` tag's own ceiling
//                           is a fixed factor and is not affected.
//
// EXIT CODE
// ---------
//   0  the fast tier passed
//   2  a run above the bound was requested (see the message), a bad
//      concurrency value was given, or a preset was named (a preset's own
//      selector configuration wins over the CLI's, so it would take the
//      run out of the bounded fast lane)
//   *  the fast tier's own exit code
//
// The child is the SDK running this script (Platform.resolvedExecutable),
// not a `dart` resolved through PATH — the entrypoint must work on a
// host whose PATH has no `dart`.
//
// The cap lives here (not in a shell wrapper) so the fast tier's own
// tier-integrity pin can unit-test the refusal WITHOUT spawning a
// process: a fast-lane suite that spawns a child is a heavyweight suite
// under the B5 census (test/tier_integrity_test.dart).
import 'dart:io';

/// The concurrency the fast tier runs at by default. Bounded PARALLEL at the
/// fleet cap (`-j 2`) since #2659: that issue removed the last process-global
/// `Directory.current` readers (the 12 release/sync suites — verified zero
/// writers repo-wide and the release slice green under `-j 4`), so the
/// reader-hermeticity migration that forced #2221's serial default is complete
/// for the fast tier. The fleet's shared-host guard caps a parallel request at
/// this value; `--serial` remains `-j 1` for debugging.
const int fastSuiteConcurrency = 2;

/// The serial debug lane's concurrency (issue #2221: "retain serial as a
/// debugging option"). Unchanged — the default moved to parallel, the debug
/// lane stays serial.
const int fastSuiteSerialConcurrency = 1;

/// The tag selector CI's `dart_core` lane runs: the `flutter` tier is
/// covered by the `test` (flutter) job and the `e2e` tier drives real
/// temp projects (#1510) — both stay off the fast lane.
const String fastSuiteExcludeTags = 'flutter || e2e';

/// The message an over-bound parallel run prints. Names the knob, the
/// bound and the reason (the #1632/#1682 process-global hazards the
/// fast lane migrated away from — and the ones that remain the reason
/// the bound is 2 and not the core count).
String concurrencyRefusal(int requested) =>
    '''
run_fast_suite: REFUSING concurrency=$requested.

The fast tier is BOUNDED at -j $fastSuiteConcurrency (the fleet shared-host
   cap; parallel since #2659 removed the last Directory.current WRITERS/assignments — read-only readers remain — and the causes are migrated to explicit seams): the
process-global CWD/exitCode causes are gone from the fast lane (migrated
to explicit workingDirectory/projectRoot seams, the per-isolate exit
snapshot and resolved-executable children — pins B15/B16/B17), and the
overlap regression (test/regression/parallel_isolation_overlap_test.dart,
pin B18) proves two formerly conflicting fixtures stay isolated at the
named levels. What the bound still protects: the fleet's shared-host
resource ceiling (cap 2) — an unbounded fan on a loaded host reproduces
the #1994 spawn ceilings, whatever the isolation state.

dart_test.yaml pins `concurrency: $fastSuiteConcurrency`, but a CLI -j
overrides that pin silently (package:test: concurrency => _concurrency ??
defaultConcurrency) — the cap is only real where it is enforced, here.

Run the fast tier through this entrypoint (it pins -j $fastSuiteConcurrency,
or --serial for the debugging lane), or run a single suite directly:
  dart test test/core/result_test.dart
''';

/// The concurrency requested on the command line, or null when the
/// invocation does not ask for one (package:test then uses
/// dart_test.yaml's `concurrency: 1`).
///
/// Accepts every spelling package:test accepts: `-j N`, `-jN`,
/// `--concurrency N` and `--concurrency=N`. The RAW text is returned so
/// an unparsable value is reported instead of silently ignored.
///
/// The LAST `-j`/`--concurrency` wins — the same value `package:test` keeps
/// for repeated options (see `fastSuiteCommand`, whose appended `-j` is last
/// so it wins). Reading only the first made `-j 2 -j 1` run with two workers
/// and silently ignore the caller's final `-j 1` (CodeRabbit review on
/// #2671). The cap check and the appended `-j` both read this one effective
/// value, so they cannot disagree.
///
/// A flag with NO value (a trailing `-j`) returns the empty string — a
/// bad value, not "no concurrency requested". Reporting "not requested"
/// would let the next token be swallowed as the option's value, so
/// `--exclude-tags` would become the value of `-j` and the tag selector
/// would fall through as a positional path.
String? requestedConcurrencyArg(List<String> args) {
  String? result;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-j' || arg == '--concurrency') {
      if (i + 1 >= args.length) {
        result = ''; // trailing flag with no value: a bad value
        continue;
      }
      // The next token must be the VALUE: a token that is itself a flag
      // (`--exclude-tags`) means the option has no value at all, and
      // swallowing the flag would take the tag selector as the value.
      if (args[i + 1].startsWith('--')) {
        result = '';
        continue;
      }
      result = args[i + 1];
      i++; // consume the value so it is not re-read as a positional
      continue;
    }
    if (arg.startsWith('-j') && arg.length > 2) {
      result = arg.substring(2);
      continue;
    }
    if (arg.startsWith('--concurrency=')) {
      result = arg.substring('--concurrency='.length);
      continue;
    }
  }
  return result;
}

/// The preset requested on the command line, or null when the invocation
/// does not name one.
///
/// Accepts every spelling package:test accepts: `--preset=<name>`,
/// `--preset <name>`, `-P <name>` and `-P<name>`.
String? requestedPresetArg(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg.startsWith('--preset=')) {
      return arg.substring('--preset='.length);
    }
    if (arg == '--preset' || arg == '-P') {
      if (i + 1 >= args.length) return '';
      return args[i + 1];
    }
    if (arg.startsWith('-P') && arg.length > 2) {
      return arg.substring(2);
    }
  }
  return null;
}

/// The `dart test` invocation for the fast tier: [args] (paths and flags)
/// plus the CI lane's tag selector and the explicit concurrency flag.
///
/// The concurrency flag is EXPLICIT on purpose: an implicit default is
/// exactly what a fleet-wide `-j 4` overrides. It comes LAST so it wins
/// over any duplicate `-j` in [args] (package:test keeps the last value).
/// [concurrency] is the effective, already-validated concurrency: the
/// caller's request when it supplied one (1…fastSuiteConcurrency), else
/// [serial] selects `-j 1`, else `fastSuiteConcurrency`. A request above
/// the cap is refused in `decideFastSuite` before this is called, so the
/// appended value never exceeds the bound and never overrides a valid
/// lower request (an explicit `-j 1` must survive — no hardcoded cap).
List<String> fastSuiteCommand(
  List<String> args, {
  bool serial = false,
  int? concurrency,
}) => [
  ...args,
  '--exclude-tags',
  fastSuiteExcludeTags,
  '-j',
  '${concurrency ?? (serial ? fastSuiteSerialConcurrency : fastSuiteConcurrency)}',
];

/// The `dart test` argv the entrypoint executes: the `test` subcommand
/// plus [command].
///
/// Lifted out of `main` so the fast tier's own tier-integrity pin can
/// assert the SPAWNED argv without spawning a process — the pin has to
/// see the exact flags the child receives, not just the decision that
/// produced them.
List<String> fastSuiteArgv(List<String> command) => ['test', ...command];

/// The entrypoint's decision for [args]: either the `dart test`
/// invocation to run, or a refusal (the message to print and the exit
/// code to return).
///
/// The decision is a pure function so the fast tier's own tier-integrity
/// pin can assert the refusal — the same code path `main` takes — without
/// spawning a process.
class FastSuiteDecision {
  const FastSuiteDecision.run(this.command) : refusal = null, exitCode = 0;

  const FastSuiteDecision.refuse(this.refusal) : command = null, exitCode = 2;

  /// The `dart test` arguments to run, or null when the run is refused.
  final List<String>? command;

  /// The refusal message, or null when the run proceeds.
  final String? refusal;

  /// The exit code the entrypoint returns.
  final int exitCode;
}

/// Decides what the entrypoint does with [args].
FastSuiteDecision decideFastSuite(List<String> args) {
  final raw = requestedConcurrencyArg(args);
  final serial = args.contains('--serial');
  if (raw != null) {
    final requested = int.tryParse(raw);
    if (requested == null) {
      return FastSuiteDecision.refuse(
        raw.isEmpty
            ? 'run_fast_suite: the concurrency flag has no value (expected '
                  'an integer >= 1).\n'
            : 'run_fast_suite: bad concurrency value "$raw" (expected an '
                  'integer >= 1).\n',
      );
    }
    if (requested < 1) {
      return FastSuiteDecision.refuse(
        'run_fast_suite: bad concurrency value $requested (expected >= 1).\n',
      );
    }
    if (requested > fastSuiteConcurrency) {
      return FastSuiteDecision.refuse(concurrencyRefusal(requested));
    }
  }

  // A preset carries its OWN selector configuration, and that configuration
  // WINS over the CLI's tag selectors (verified against package/test:
  // `--preset=<p> --tags <t>` runs <p>'s include_tags, not <t>'s). Every
  // preset in dart_test.yaml lifts the default `exclude_tags: slow` and
  // most pin an `include_tags` — so a preset would silently replace the
  // appended `--exclude-tags 'flutter || e2e'` and take the run OUT of the
  // bounded fast lane (the `all` preset re-admits the whole tree).
  final preset = requestedPresetArg(args);
  if (preset != null) {
    return FastSuiteDecision.refuse(
      preset.isEmpty
          ? 'run_fast_suite: the preset flag has no value.\n'
          : 'run_fast_suite: REFUSING preset "$preset".\n\n'
                "A preset's own selector configuration WINS over the CLI's "
                'tag selectors (package/test), so a preset would replace the '
                "fast lane's `--exclude-tags '$fastSuiteExcludeTags'` and take "
                'the run outside the bounded lane.\n\n'
                'Run the fast tier through this entrypoint (no preset):\n'
                '  dart run tools/run_fast_suite.dart\n\n'
                'Run a heavy tier directly, with its own lane:\n'
                '  dart test --preset=regression\n',
    );
  }

  // The caller's validated request (1…fastSuiteConcurrency) wins over the
  // default; `--serial` selects 1; no request uses the fast-tier default.
  // An explicit `-j 1` must survive: the appended `-j` carries the effective
  // value, not a hardcoded cap, or a serial request would be silently
  // overridden by a parallel one.
  final effectiveConcurrency = serial
      ? fastSuiteSerialConcurrency
      : (raw != null
            ? (int.tryParse(raw) ?? fastSuiteConcurrency)
            : fastSuiteConcurrency);
  return FastSuiteDecision.run(
    fastSuiteCommand(
      args.isEmpty ? ['test'] : args.where((a) => a != '--serial').toList(),
      serial: serial,
      concurrency: effectiveConcurrency,
    ),
  );
}

Future<void> main(List<String> args) async {
  final decision = decideFastSuite(args);
  if (decision.refusal != null) {
    stderr.write(decision.refusal!);
    exitCode = decision.exitCode;
    return;
  }

  // The child is the SDK that is RUNNING this script, not a `dart` looked
  // up on PATH: `Process.start('dart', ...)` dies with an unhandled
  // ProcessException on any host whose PATH has no `dart` (this fleet has
  // lost its /usr/local/bin/dart symlink before).
  final process = await Process.start(
    Platform.resolvedExecutable,
    fastSuiteArgv(decision.command!),
    mode: ProcessStartMode.inheritStdio,
  );
  exitCode = await process.exitCode;
}
