// Issue #2644: the version gate in scripts/check_coverage.sh.
//
// The gate decided activation with a literal `!=` against a Pub constraint:
//
//   if [ "$activated" != "$CI_VERSION" ]; then
//
// where `activated` is a concrete version (1.5.9) and `CI_VERSION` is a
// constraint (^1.0.0). The comparison is therefore always true, so the script
// re-activates zuraffa_ci on every run that has no sibling checkout — a
// redundant network `dart pub global activate`, and a hard failure when the
// run is offline. A satisfying engine was never recognized.
//
// The gate is graded here black-box, the same way
// test/release/local_ci_version_constraint_test.dart grades local_ci.sh: a
// fake `dart` on PATH records every pub call and answers the engine's own
// `zci version --satisfies` probe through the production matcher in
// scripts/zci_engine.sh, so the fixed script runs end to end without touching
// the real global activation state.
//
// PR #2630 findings are pinned too:
//   * the fixture copies zci_engine.sh beside the adapter, because the fixed
//     adapter sources it (without it the guard fails to source);
//   * the fake `dart` implements `zci version --satisfies` (exit 0/1 per the
//     constraint) and records activations, because the adapter now decides
//     satisfaction through that probe instead of an inline copy;
//   * the probe-unavailable fallback (probe exit 2) enforces the FULL
//     constraint, not just its floor.
//
// The issue's own pin is ^1.0.0, and the engine's default is ^1.5.7: both are
// exercised, so the adapter defers to the engine's pin instead of a literal.
import 'dart:io';

import 'package:test/test.dart';

const _fakeDart = r'''#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DART_LOG"
state="${DART_LOG}.activated"

_activated() {
  if [ -f "$state" ]; then cat "$state"; else printf '%s' "${FAKE_ACTIVATED:-1.5.9}"; fi
}
set_activated() { printf '%s' "$1" > "$state"; }

# Satisfaction via the production matcher in zci_engine.sh (the fixture copies
# it beside the adapter), so the probe path and the fallback share one
# implementation instead of a second, drifting copy.
_satisfies() {
  # shellcheck source=/dev/null
  . "${ZCI_ENGINE_SH:?}"
  zci_engine_constraint_satisfies "$1" "$2"
}

# Resolve a pin to a concrete version that satisfies it: the smallest version
# mentioned in the pin, then minimal bumps.
_resolve() {
  local base v
  base="$(printf '%s\n' "$2" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | sort -V | head -1)"
  if [ -z "$base" ]; then printf '0.0.0'; return; fi
  for v in "$base" \
    "$(printf '%s' "$base" | awk -F. '{print $1"."$2"."($3+1)}')" \
    "$(printf '%s' "$base" | awk -F. '{print $1"."($2+1)".0"}')" \
    "$(printf '%s' "$base" | awk -F. '{print ($1+1)".0.0"}')"; do
    if _satisfies "$v" "$2"; then printf '%s' "$v"; return; fi
  done
  printf '%s' "$base"
}

case "$1 $2 $3" in
  "pub global list")
    printf 'zuraffa_ci %s\n' "$(_activated)"
    ;;
  "pub global activate")
    if [ -n "${FAKE_ACTIVATE_FAIL:-}" ]; then
      printf 'fake: activation failed\n' >&2
      exit 1
    fi
    if [ -n "${FAKE_ACTIVATE_STUCK:-}" ]; then
      # "Succeeds" but leaves an engine that still does not satisfy the pin:
      # the guard must catch the unsatisfied re-check and fail closed.
      set_activated '0.1.0'
      exit 0
    fi
    set_activated "$(_resolve "$4" "$5")"
    ;;
  "pub global run")
    if [ "$4" = "zuraffa_ci:zci" ] && [ "$5" = "version" ] && [ "$6" = "--satisfies" ]; then
      if [ -n "${FAKE_PROBE_EXIT:-}" ]; then exit "$FAKE_PROBE_EXIT"; fi
      if _satisfies "$(_activated)" "$7"; then exit 0; else exit 1; fi
    fi
    echo "RAN"
    ;;
esac
exit 0
''';

void main() {
  late Directory root;
  late Directory scriptsDir;
  late File dartLog;
  late String path;

  setUp(() {
    root = Directory.systemTemp.createTempSync('check-coverage-version-2644-');
    final bin = Directory('${root.path}/bin')..createSync();
    final dart = File('${bin.path}/dart')..writeAsStringSync(_fakeDart);
    Process.runSync('chmod', ['+x', dart.path]);
    dartLog = File('${root.path}/dart.log');
    path = '${bin.path}:${Platform.environment['PATH']}';
    // The adapter under test lives in its own work tree so the sibling
    // ../zuraffa_ci lookup stays under this fixture's control. Copy the guard
    // too: the fixed adapter sources scripts/zci_engine.sh, and without it the
    // fixture fails before the guard ever runs (PR #2630 finding).
    final scripts = Directory('${root.path}/work/scripts')
      ..createSync(recursive: true);
    scriptsDir = scripts;
    File('scripts/check_coverage.sh')
        .copySync('${scripts.path}/check_coverage.sh');
    File('scripts/zci_engine.sh').copySync('${scripts.path}/zci_engine.sh');
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<ProcessResult> runScript({
    required String constraint,
    required String activated,
    int? probeExit,
    String? activateFail,
    String? activateStuck,
    bool omitConstraint = false,
  }) {
    final environment = <String, String>{
      'PATH': path,
      'ZURAFFA_CI_PACKAGE': '',
      'ZURAFFA_CI_VERSION': constraint,
      'FAKE_ACTIVATED': activated,
      'DART_LOG': dartLog.path,
      'ZCI_ENGINE_SH': '${scriptsDir.path}/zci_engine.sh',
      // Force the probe to exit with this code (2 = an engine too old to
      // answer `version --satisfies`), exercising the fallback path.
      if (probeExit != null) 'FAKE_PROBE_EXIT': '$probeExit',
      // Fail the activation itself, or "succeed" while leaving an engine that
      // still does not satisfy the pin: the guard must fail closed either way.
      if (activateFail != null) 'FAKE_ACTIVATE_FAIL': activateFail,
      if (activateStuck != null) 'FAKE_ACTIVATE_STUCK': activateStuck,
    };
    if (omitConstraint) environment.remove('ZURAFFA_CI_VERSION');
    return Process.run(
      'bash',
      [
        'scripts/check_coverage.sh',
        '--min',
        '0',
        '--lcov',
        '${root.path}/lcov.info',
      ],
      workingDirectory: '${root.path}/work',
      environment: environment,
    );
  }

  bool activated() =>
      dartLog.existsSync() &&
      dartLog.readAsLinesSync().any((c) => c.startsWith('pub global activate'));

  bool ranCoverage() =>
      dartLog.existsSync() &&
      dartLog.readAsLinesSync().any(
        (c) =>
            c ==
            'pub global run zuraffa_ci:zci coverage --min 0 --lcov ${root.path}/lcov.info',
      );

  String output(ProcessResult r) => '${r.stdout}${r.stderr}';

  group('the issue pin: ^1.0.0', () {
    test('installed 1.5.9 satisfies ^1.0.0: no re-activation', () async {
      final result = await runScript(constraint: '^1.0.0', activated: '1.5.9');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse, reason: '1.5.9 satisfies ^1.0.0');
      expect(ranCoverage(), isTrue, reason: 'the gate must still hand off');
    });

    test('installed 0.9.0 does NOT satisfy ^1.0.0: re-activates', () async {
      final result = await runScript(constraint: '^1.0.0', activated: '0.9.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
      expect(
        dartLog.readAsLinesSync().any(
          (c) => c == 'pub global activate zuraffa_ci ^1.0.0',
        ),
        isTrue,
        reason: 'the activation must carry the constraint, not a literal',
      );
      expect(ranCoverage(), isTrue);
    });

    test(
      'installed 1.0.0-dev.1 does NOT satisfy ^1.0.0: re-activates',
      () async {
        final result = await runScript(
          constraint: '^1.0.0',
          activated: '1.0.0-dev.1',
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(
          activated(),
          isTrue,
          reason: 'a prerelease at the lower bound is not in ^1.0.0',
        );
        expect(ranCoverage(), isTrue);
      },
    );

    test('installed 1.0.0 satisfies ^1.0.0 (lower bound inclusive): no re-activation', () async {
      final result = await runScript(constraint: '^1.0.0', activated: '1.0.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
      expect(ranCoverage(), isTrue);
    });

    test(
      'installed 2.0.0 does NOT satisfy ^1.0.0 (upper bound): re-activates',
      () async {
        final result = await runScript(
          constraint: '^1.0.0',
          activated: '2.0.0',
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isTrue);
        expect(ranCoverage(), isTrue);
      },
    );

    test('installed 2.0.0-dev.1 does NOT satisfy ^1.0.0 (upper-bound prerelease): re-activates', () async {
      final result = await runScript(
        constraint: '^1.0.0',
        activated: '2.0.0-dev.1',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(
        activated(),
        isTrue,
        reason: 'a prerelease at the exclusive upper bound is not in ^1.0.0',
      );
      expect(ranCoverage(), isTrue);
    });

    test('installed 1.9.9 satisfies ^1.0.0: no re-activation', () async {
      final result = await runScript(constraint: '^1.0.0', activated: '1.9.9');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
      expect(ranCoverage(), isTrue);
    });
  });

  group('the pin is a constraint, not a version', () {
    test('range >=1.0.0 <2.0.0 accepts 1.5.9 without re-activation', () async {
      final result = await runScript(
        constraint: '>=1.0.0 <2.0.0',
        activated: '1.5.9',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse, reason: '1.5.9 is inside the range');
      expect(ranCoverage(), isTrue);
    });

    test('range >=1.0.0 <2.0.0 rejects 2.0.0 and re-activates', () async {
      final result = await runScript(
        constraint: '>=1.0.0 <2.0.0',
        activated: '2.0.0',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
      expect(ranCoverage(), isTrue);
    });

    test('exact 1.5.9 accepts itself and rejects 1.5.8', () async {
      final ok = await runScript(constraint: '1.5.9', activated: '1.5.9');
      expect(ok.exitCode, 0, reason: output(ok));
      expect(activated(), isFalse);

      final bad = await runScript(constraint: '1.5.9', activated: '1.5.8');
      expect(bad.exitCode, 0, reason: output(bad));
      expect(activated(), isTrue);
    });

    test('a union accepts a version from its second alternative', () async {
      final result = await runScript(
        constraint: '^1.0.0 || ^2.0.0',
        activated: '2.3.4',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
      expect(ranCoverage(), isTrue);
    });

    test('any accepts any installed engine', () async {
      final result = await runScript(constraint: 'any', activated: '0.1.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
      expect(ranCoverage(), isTrue);
    });
  });

  group('probe unavailable (exit 2) falls back to the FULL constraint', () {
    test('^1.0.0 accepts 1.5.9 through the fallback', () async {
      final result = await runScript(
        constraint: '^1.0.0',
        activated: '1.5.9',
        probeExit: 2,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
      expect(ranCoverage(), isTrue);
    });

    test('^1.0.0 rejects 2.0.0 through the fallback (upper bound)', () async {
      final result = await runScript(
        constraint: '^1.0.0',
        activated: '2.0.0',
        probeExit: 2,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue, reason: 'a floor would wrongly accept 2.0.0');
      expect(ranCoverage(), isTrue);
    });

    test('^1.0.0 rejects 1.0.0-dev.1 through the fallback (lower-bound prerelease)', () async {
      final result = await runScript(
        constraint: '^1.0.0',
        activated: '1.0.0-dev.1',
        probeExit: 2,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
      expect(ranCoverage(), isTrue);
    });

    test('^1.0.0 accepts 1.6.0-dev through the fallback (prerelease above the lower bound)', () async {
      final result = await runScript(
        constraint: '^1.0.0',
        activated: '1.6.0-dev',
        probeExit: 2,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse, reason: '1.6.0-dev satisfies ^1.0.0');
      expect(ranCoverage(), isTrue);
    });

    test('^1.0.0 rejects 0.9.0 through the fallback', () async {
      final result = await runScript(
        constraint: '^1.0.0',
        activated: '0.9.0',
        probeExit: 2,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
      expect(ranCoverage(), isTrue);
    });
  });

  group('fails closed when the engine cannot be resolved', () {
    test(
      'a failed activation exits non-zero and never runs the gate',
      () async {
        final result = await runScript(
          constraint: '^1.0.0',
          activated: '0.9.0',
          activateFail: '1',
        );
        expect(result.exitCode, 2, reason: output(result));
        expect(
          ranCoverage(),
          isFalse,
          reason: 'no gate may run without a resolving engine',
        );
        expect(output(result), contains('activation failed'));
      },
    );

    test('an activation that leaves a stranger still exits non-zero', () async {
      final result = await runScript(
        constraint: '^1.0.0',
        activated: '0.9.0',
        activateStuck: '1',
      );
      expect(result.exitCode, 2, reason: output(result));
      expect(
        ranCoverage(),
        isFalse,
        reason: 'no gate may run on an unsatisfied engine',
      );
      expect(output(result), contains('still does not satisfy'));
    });
  });

  group('the pin default is the engine\'s (no ZURAFFA_CI_VERSION set)', () {
    test('an engine below the engine default ^1.5.16 re-activates', () async {
      final result = await runScript(
        constraint: '',
        activated: '1.2.0',
        omitConstraint: true,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(
        activated(),
        isTrue,
        reason:
            'with no pin exported the engine default ^1.5.16 applies, and '
            '1.2.0 does not satisfy it',
      );
      expect(ranCoverage(), isTrue);
    });

    test('the engine default ^1.5.16 accepts 1.5.16', () async {
      final result = await runScript(
        constraint: '',
        activated: '1.5.16',
        omitConstraint: true,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse, reason: '1.5.16 satisfies ^1.5.16');
      expect(ranCoverage(), isTrue);
    });
  });
}
