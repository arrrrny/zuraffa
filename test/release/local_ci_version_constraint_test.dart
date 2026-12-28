// Issue #2394: the version-constraint adapter of scripts/local_ci.sh.
//
// The adapter runs the published zuraffa_ci engine when no sibling checkout
// exists, and re-activates it when the already-activated version does not
// satisfy $ZURAFFA_CI_VERSION. That decision is graded here black-box: a fake
// `dart` on PATH records every pub call, so the script runs end to end without
// touching the real global activation state.
//
// Two review findings on PR #2392 are pinned:
//   * a prerelease sorts BELOW its stable version (0.2.0-dev.1 does not
//     satisfy ^0.2.0), and
//   * $ZURAFFA_CI_VERSION is a Pub constraint (>=0.2.0 <0.3.0), not always a
//     caret string, and must never reach arithmetic parsing as ">=0".
//
// PR #2630 findings are pinned here too:
//   * the fixture must copy zci_engine.sh alongside local_ci.sh, because the
//     adapter sources it (without it the guard fails to source);
//   * the fake `dart` must implement `zci version --satisfies` (exit 0/1 per
//     the constraint) and record activations, because the adapter now decides
//     satisfaction through that probe instead of an inline copy;
//   * the probe-unavailable fallback (probe exit 2) must enforce the FULL
//     constraint, not just its floor -- 1.0.0 is outside ^0.2.0, 0.2.0 is not
//     >0.2.0, and 0.3.0 is outside >=0.2.0 <0.3.0.
import 'dart:io';

import 'package:test/test.dart';

const _fakeDart = r'''#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DART_LOG"
state="${DART_LOG}.activated"

_activated() {
  if [ -f "$state" ]; then cat "$state"; else printf '%s' "${FAKE_ACTIVATED:-0.2.0}"; fi
}
set_activated() { printf '%s' "$1" > "$state"; }

# Satisfaction via the production matcher in zci_engine.sh (the fixture copies
# it next to local_ci.sh), so the probe path and the probe-unavailable fallback
# share one implementation instead of a second, drifting copy.
_satisfies() {
  # shellcheck source=/dev/null
  . "${ZCI_ENGINE_SH:?}"
  zci_engine_constraint_satisfies "$1" "$2"
}

# Resolve a pin to a concrete version that satisfies it, for the fake's
# "activate": the smallest version mentioned in the pin, then minimal bumps.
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
    root = Directory.systemTemp.createTempSync('local-ci-version-2394-');
    final bin = Directory('${root.path}/bin')..createSync();
    final dart = File('${bin.path}/dart')..writeAsStringSync(_fakeDart);
    Process.runSync('chmod', ['+x', dart.path]);
    dartLog = File('${root.path}/dart.log');
    path = '${bin.path}:${Platform.environment['PATH']}';
    // The adapter under test lives in its own work tree so the sibling
    // ../zuraffa_ci lookup stays under this fixture's control. Copy the guard
    // too: local_ci.sh sources scripts/zci_engine.sh, and without it the
    // fixture fails before the guard ever runs (PR #2630 finding).
    final scripts = Directory('${root.path}/work/scripts')
      ..createSync(recursive: true);
    scriptsDir = scripts;
    File('scripts/local_ci.sh').copySync('${scripts.path}/local_ci.sh');
    File('scripts/zci_engine.sh').copySync('${scripts.path}/zci_engine.sh');
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<ProcessResult> runScript({
    required String constraint,
    required String activated,
    int? probeExit,
  }) {
    return Process.run(
      'bash',
      ['scripts/local_ci.sh'],
      workingDirectory: '${root.path}/work',
      environment: {
        'PATH': path,
        'ZURAFFA_CI_PACKAGE': '',
        'ZURAFFA_CI_VERSION': constraint,
        'FAKE_ACTIVATED': activated,
        'DART_LOG': dartLog.path,
        'ZCI_ENGINE_SH': '${scriptsDir.path}/zci_engine.sh',
        // Force the probe to exit with this code (2 = an engine too old to
        // answer `version --satisfies`), exercising the fallback path.
        if (probeExit != null) 'FAKE_PROBE_EXIT': '$probeExit',
      },
    );
  }

  bool activated() =>
      dartLog.existsSync() &&
      dartLog.readAsLinesSync().any((c) => c.startsWith('pub global activate'));

  String output(ProcessResult r) => '${r.stdout}${r.stderr}';

  group('caret constraint', () {
    test('stable 0.2.0 satisfies ^0.2.0 without re-activation', () async {
      final result = await runScript(constraint: '^0.2.0', activated: '0.2.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('0.2.5 satisfies ^0.2.0 without re-activation', () async {
      final result = await runScript(constraint: '^0.2.0', activated: '0.2.5');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('a prerelease does NOT satisfy ^0.2.0 and re-activates', () async {
      final result = await runScript(
        constraint: '^0.2.0',
        activated: '0.2.0-dev.1',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test('0.3.0 does not satisfy ^0.2.0 and re-activates', () async {
      final result = await runScript(constraint: '^0.2.0', activated: '0.3.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test('a prerelease of the upper bound does NOT satisfy ^0.2.0', () async {
      final result = await runScript(
        constraint: '^0.2.0',
        activated: '0.3.0-dev.1',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });
  });

  group('range constraint', () {
    test('>=0.2.0 <0.3.0 accepts 0.2.0 (no arithmetic parsing)', () async {
      final result = await runScript(
        constraint: '>=0.2.0 <0.3.0',
        activated: '0.2.0',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
      expect(output(result), isNot(contains('syntax error')));
    });

    test('>=0.2.0 <0.3.0 rejects 0.3.0 and re-activates', () async {
      final result = await runScript(
        constraint: '>=0.2.0 <0.3.0',
        activated: '0.3.0',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test(
      'whitespace after an operator: >= 0.2.0 < 0.3.0 accepts 0.2.5',
      () async {
        final result = await runScript(
          constraint: '>= 0.2.0 < 0.3.0',
          activated: '0.2.5',
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isFalse);
      },
    );

    test('>=0.2.0 <0.3.0 rejects the upper bound prerelease', () async {
      final result = await runScript(
        constraint: '>=0.2.0 <0.3.0',
        activated: '0.3.0-dev.1',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });
  });

  group('other constraint forms', () {
    test('any accepts the activated version', () async {
      final result = await runScript(constraint: 'any', activated: '9.9.9');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('an exact version accepts itself', () async {
      final result = await runScript(constraint: '0.2.0', activated: '0.2.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('>0.2.0 rejects 0.2.0 and re-activates', () async {
      final result = await runScript(constraint: '>0.2.0', activated: '0.2.0');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test('<=0.2.5 accepts 0.2.5 (inclusive max)', () async {
      final result = await runScript(constraint: '<=0.2.5', activated: '0.2.5');
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });

    test('a union accepts a version from its second alternative', () async {
      final result = await runScript(
        constraint: '^1.0.0 || ^2.0.0',
        activated: '2.3.4',
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isFalse);
    });
  });

  group('probe unavailable (exit 2) falls back to the FULL constraint', () {
    // PR #2630: the probe-unavailable fallback used to compare against the
    // pin's floor only, which accepted engines outside the constraint
    // (1.0.0 for ^0.2.0, 0.2.0 for >0.2.0, 0.3.0 for <0.3.0). Each of these
    // must reject and re-activate; the last test pins that in-range versions
    // still pass without a spurious activation.
    test(
      '^0.2.0 rejects 1.0.0 through the fallback (floor would accept)',
      () async {
        final result = await runScript(
          constraint: '^0.2.0',
          activated: '1.0.0',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isTrue);
      },
    );

    test(
      '>0.2.0 rejects 0.2.0 through the fallback (strict lower bound)',
      () async {
        final result = await runScript(
          constraint: '>0.2.0',
          activated: '0.2.0',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isTrue);
      },
    );

    test(
      '>=0.2.0 <0.3.0 rejects 0.3.0 through the fallback (upper bound)',
      () async {
        final result = await runScript(
          constraint: '>=0.2.0 <0.3.0',
          activated: '0.3.0',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isTrue);
      },
    );

    test('an exact 0.2.0 rejects 0.2.1 through the fallback', () async {
      final result = await runScript(
        constraint: '0.2.0',
        activated: '0.2.1',
        probeExit: 2,
      );
      expect(result.exitCode, 0, reason: output(result));
      expect(activated(), isTrue);
    });

    test(
      'in-range versions are accepted without re-activation under the fallback',
      () async {
        for (final c in [
          ('^0.2.0', '0.2.5'),
          ('>0.2.0', '0.2.1'),
          ('>=0.2.0 <0.3.0', '0.2.5'),
          ('0.2.0', '0.2.0'),
        ]) {
          final result = await runScript(
            constraint: c.$1,
            activated: c.$2,
            probeExit: 2,
          );
          expect(
            result.exitCode,
            0,
            reason: '${c.$1}/${c.$2}: ${output(result)}',
          );
          expect(
            activated(),
            isFalse,
            reason: '${c.$1}/${c.$2} should not re-activate',
          );
        }
      },
    );
  });

  group(
    'PR #2630 late review: build metadata / union n clobber / pub prerelease',
    () {
      // finding 1: build metadata retained and ordered (1.5.7+1 < 1.5.7+2)
      test('>=1.5.7+2 rejects activated 1.5.7+1 via the fallback (build suffixes ordered)', () async {
        final result = await runScript(
          constraint: '>=1.5.7+2',
          activated: '1.5.7+1',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(
          activated(),
          isTrue,
          reason: '1.5.7+1 < 1.5.7+2; lower bound must re-activate',
        );
      });
      test(
        '>=1.5.7+2 accepts activated 1.5.7+2 without re-activation',
        () async {
          final result = await runScript(
            constraint: '>=1.5.7+2',
            activated: '1.5.7+2',
            probeExit: 2,
          );
          expect(result.exitCode, 0, reason: output(result));
          expect(activated(), isFalse, reason: '1.5.7+2 satisfies >=1.5.7+2');
        },
      );
      // finding 2: cmp_ver temps local — the union's 2nd alternative is not skipped
      test('^2.0.0-beta || ^2.0.0-alpha accepts 2.0.0-alpha via the 2nd alternative (no n clobber)', () async {
        final result = await runScript(
          constraint: '^2.0.0-beta || ^2.0.0-alpha',
          activated: '2.0.0-alpha',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(
          activated(),
          isFalse,
          reason: '2.0.0-alpha should satisfy the union via ^2.0.0-alpha',
        );
      });
      // finding 3: pub-compatible prerelease semantics
      test('^1.5.7 accepts 1.6.0-dev via the fallback (prerelease in range above lower bound)', () async {
        final result = await runScript(
          constraint: '^1.5.7',
          activated: '1.6.0-dev',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isFalse, reason: '1.6.0-dev satisfies ^1.5.7');
      });
      test('any accepts 1.0.0-dev.1 via the fallback', () async {
        final result = await runScript(
          constraint: 'any',
          activated: '1.0.0-dev.1',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(activated(), isFalse, reason: 'any accepts prereleases');
      });
      // guards: the fix must NOT over-accept excluded prereleases
      test('^1.5.7 rejects 2.0.0-dev via the fallback (upper-bound prerelease excluded)', () async {
        final result = await runScript(
          constraint: '^1.5.7',
          activated: '2.0.0-dev',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(
          activated(),
          isTrue,
          reason: '2.0.0-dev must not satisfy ^1.5.7',
        );
      });
      test('>=1.5.7 <2.0.0 rejects 2.0.0-dev via the fallback (exclusive upper bound)', () async {
        final result = await runScript(
          constraint: '>=1.5.7 <2.0.0',
          activated: '2.0.0-dev',
          probeExit: 2,
        );
        expect(result.exitCode, 0, reason: output(result));
        expect(
          activated(),
          isTrue,
          reason: '2.0.0-dev must not satisfy <2.0.0',
        );
      });
      test(
        '^0.2.0 rejects 0.2.0-dev via the fallback (lower-bound prerelease)',
        () async {
          final result = await runScript(
            constraint: '^0.2.0',
            activated: '0.2.0-dev',
            probeExit: 2,
          );
          expect(result.exitCode, 0, reason: output(result));
          expect(
            activated(),
            isTrue,
            reason: '0.2.0-dev must not satisfy ^0.2.0',
          );
        },
      );
      test(
        '^0.2.0 rejects 0.3.0-dev via the fallback (upper-bound prerelease)',
        () async {
          final result = await runScript(
            constraint: '^0.2.0',
            activated: '0.3.0-dev',
            probeExit: 2,
          );
          expect(result.exitCode, 0, reason: output(result));
          expect(
            activated(),
            isTrue,
            reason: '0.3.0-dev must not satisfy ^0.2.0',
          );
        },
      );
    },
  );
}
