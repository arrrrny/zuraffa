#!/usr/bin/env bash
# mutation_gate.sh — 100% mutation merge gate (ZFA-001, arrrrrny/zuraffa#2325;
# the unified fleet shape shared with zuraffa_core ZFC-017 / PR #68 and zorphy
# #415/#423).
#
# The TDD gate is only real if the mutation score is enforced, not baselined:
# a PR that touches the emitted Layer 3 facade's lib sources MUST carry
# evidence that the scoped mutation sweep still kills 100% of its mutants.
# Deterministic, no LLM — it diffs the PR's changed paths against the mutation
# scope and reads the committed mutation-test xunit report; it fails closed —
# a missing, stale or gapped report is a gap, never an assumption.
#
# Scope: `lib/` is the emitted runtime facade (pure-unit runtime-only
# adapters, byte-locked by `zfa self-host verify --strict`) and `test/` holds
# its suites (the facade carries `test` as a dev dependency, so the sweep's test
# command runs `dart test` from the repo root). What is actually mutated is
# `mutation-scope.xml`, the single source of truth, and today it covers the link
# axis only (ZFA-005): a changed lib source the manifest does not list is NOT
# mutated, so this gate proves nothing about it yet. Adding a source (with its
# suite) to the manifest is how an axis joins the gate. The manifest itself is
# one of the gated paths, so narrowing or widening the scope also requires a
# fresh report.
#
# Usage:
#   bash scripts/mutation_gate.sh --base <ref> --head <ref> [--report <path>]
#       [--require-report] [--scope <manifest>] [--lib-path <dir>]...
#       [--shard <i>/<n>]
#   bash scripts/mutation_gate.sh [--scope <manifest>] --list-scope
#   bash scripts/mutation_gate.sh --emit-shard-config <i>/<n> <out.xml>
#
# `--list-scope` prints the manifest's <file> targets and exits 1 if any of
# them (or any test path its <command> names) does not exist. A stale manifest
# is a sweep that grades nothing, so the check fails closed.
#
# `--base`/`--head` default to the current branch's merge base with the default
# branch and HEAD, so CI can call it with no arguments on a PR checkout.
# `--report` defaults to `mutation-out/mutation-test.xunit.xml` at the repo root.
# `--scope` overrides the scope manifest (default `mutation-scope.xml`).
# `--lib-path` (repeatable) replaces the default protected trees
# (`lib` and `test`), so the same gate can be invoked per package.
# `--shard i/n` restricts the completeness pass to shard i of n (sorted files,
# entry k -> shard k % n); `--emit-shard-config i/n <out>` writes the matching
# per-shard sweep manifest so the sweep and the gate agree by construction.
#
# Exit 0 = pass (no lib change, or a 100% report for the scope).
# Exit 1 = fail (lib change below 100%, or a missing/stale report).
set -euo pipefail

# The repository under test is the current working directory (CI runs this from
# the PR checkout; the test runs it with the temp repo as cwd).
ROOT_DIR="$(pwd)"

BASE=""
HEAD="HEAD"
REPORT="mutation-out/mutation-test.xunit.xml"
SCOPE_FILE="mutation-scope.xml"
REQUIRE_REPORT=0
LIST_SCOPE=0
LIB_PATHS_OVERRIDE=()
SHARD_I=-1
SHARD_N=0
EMIT_SHARD=""
EMIT_OUT=""
# Per-run bound for the emitted shard manifests' <command> timeouts, in
# seconds. Empty = leave each manifest's own timeout value untouched. Set by
# --command-timeout or by the package-level MUTATION_COMMAND_TIMEOUT.
COMMAND_TIMEOUT="${MUTATION_COMMAND_TIMEOUT:-}"

# Parses "<i>/<n>" into the global pair; anything else is a hard error.
parse_shard() {
    local spec="$1"
    if ! [[ "$spec" =~ ^([0-9]+)/([0-9]+)$ ]]; then
        echo "mutation_gate: malformed shard spec '$spec' (expected <i>/<n>)" >&2
        exit 2
    fi
    SHARD_I="${BASH_REMATCH[1]}"
    SHARD_N="${BASH_REMATCH[2]}"
    if [ "$SHARD_N" -lt 1 ]; then
        echo "mutation_gate: shard count must be >= 1 (got $SHARD_N)" >&2
        exit 2
    fi
    if [ "$SHARD_I" -ge "$SHARD_N" ]; then
        echo "mutation_gate: shard index $SHARD_I out of range for $SHARD_N shards" >&2
        exit 2
    fi
}

# Every <file> target in the scope manifest, one per line. A <file> entry the
# extraction cannot match (nested elements) is a hard error, never a silent skip.
scope_file_targets() {
    local total matched
    total="$(grep -o '<file>' "$SCOPE_FILE" | wc -l | tr -d ' ' || true)"
    matched="$(grep -o '<file>[^<]*</file>' "$SCOPE_FILE" | wc -l | tr -d ' ' || true)"
    if [ "$total" != "$matched" ]; then
        echo "mutation_gate: FAIL — $SCOPE_FILE has <file> entries this gate cannot parse (nested elements inside <file> are unsupported)." >&2
        exit 1
    fi
    grep -o '<file>[^<]*</file>' "$SCOPE_FILE" \
        | sed 's:^<file>\(.*\)</file>$:\1:' || true
}

# Every <command> body in the scope manifest, one per line.
scope_command_texts() {
    grep -o '<command[^>]*>[^<]*</command>' "$SCOPE_FILE" \
        | sed 's:^<command[^>]*>::; s:</command>$::' || true
}

# True when a test-command token names a filesystem path: it carries a
# separator, is the `test` directory itself, or ends in `.dart`. Option flags
# and their values (`-j 1`) carry none of those shapes.
is_command_path() {
    case "$1" in
        -*) return 1 ;;
        test|*/*|*.dart) return 0 ;;
        *) return 1 ;;
    esac
}

# The shard's slice of the scope: sorted targets, entry k -> shard k % n. The
# same partition the CI sweep uses via --emit-shard-config, so sweep and gate
# agree by construction.
shard_targets() {
    scope_file_targets | LC_ALL=C sort \
        | awk -v i="$SHARD_I" -v n="$SHARD_N" '{ if ((NR - 1) % n == i) print }'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --base) BASE="$2"; shift 2 ;;
        --head) HEAD="$2"; shift 2 ;;
        --report) REPORT="$2"; shift 2 ;;
        --scope) SCOPE_FILE="$2"; shift 2 ;;
        --lib-path) LIB_PATHS_OVERRIDE+=("$2"); shift 2 ;;
        --require-report) REQUIRE_REPORT=1; shift ;;
        --list-scope) LIST_SCOPE=1; shift ;;
        --shard) parse_shard "$2"; shift 2 ;;
        --emit-shard-config)
            parse_shard "$2"
            EMIT_SHARD=1
            EMIT_OUT="$3"
            shift 3
            ;;
        --command-timeout)
            # Bound each mutant's test command in the manifest this run emits, so a
            # machine sweeping several shards at once does not turn verdicts into
            # timeouts. Falls back to $MUTATION_COMMAND_TIMEOUT in the package.
            # Requires a positive integer; anything else exits 2 (fail closed)
            # instead of being silently ignored or crashing on an unbound value.
            if [ $# -lt 2 ]; then
                echo "mutation_gate: --command-timeout requires a positive integer seconds value" >&2
                exit 2
            fi
            if ! [[ "$2" =~ ^[1-9][0-9]*$ ]]; then
                echo "mutation_gate: --command-timeout expects a positive integer seconds, got '$2'" >&2
                exit 2
            fi
            COMMAND_TIMEOUT="$2"
            shift 2
            ;;
        *) echo "mutation_gate: unknown argument: $1" >&2; exit 2 ;;
    esac
done

# Validate the resolved bound (flag or environment) once every argument has
# been parsed and before any manifest is emitted. The flag already carries a
# validated positive integer and overrides the environment value; a bare
# environment value is copied verbatim above, so an invalid one (non-integer
# or XML-sensitive) would otherwise be emitted verbatim into the manifest —
# breaking the XML or being silently accepted. Empty means no bound (no-op).
if [ -n "$COMMAND_TIMEOUT" ] && ! [[ "$COMMAND_TIMEOUT" =~ ^[1-9][0-9]*$ ]]; then
    echo "mutation_gate: COMMAND_TIMEOUT expects a positive integer seconds, got '$COMMAND_TIMEOUT'" >&2
    exit 2
fi

# --list-scope: print the scope's file targets and fail on any entry that names
# nothing on disk. The test command's paths are checked too: a scope whose
# <command> names a deleted suite cannot pass on unmodified code, so it is the
# same stale-manifest failure. Existing targets are named on stdout; every
# missing one is reported on stderr and the run exits 1.
if [ "$LIST_SCOPE" -eq 1 ]; then
    if [ ! -f "$SCOPE_FILE" ]; then
        echo "mutation_gate: FAIL — mutation scope manifest is missing at $SCOPE_FILE." >&2
        exit 1
    fi
    MISSING=0
    # Capture the extraction first: a here-string discards its command
    # substitution's exit status, so an unparseable manifest would print the
    # FAIL line and still exit 0.
    targets="$(scope_file_targets)" || exit 1
    while IFS= read -r target; do
        [ -z "$target" ] && continue
        if [ -e "$target" ]; then
            printf '%s\n' "$target"
        else
            echo "mutation_gate: FAIL — scope names a missing file: $target" >&2
            MISSING=1
        fi
    done <<< "$targets"
    while IFS= read -r command_text; do
        [ -z "$command_text" ] && continue
        for token in $command_text; do
            if is_command_path "$token" && [ ! -e "$token" ]; then
                echo "mutation_gate: FAIL — test command names a missing path: $token" >&2
                MISSING=1
            fi
        done
    done <<< "$(scope_command_texts)"
    exit "$MISSING"
fi

# Emit a per-shard scope manifest (the full manifest minus the files this shard
# does not own) so the CI sweep mutates exactly this shard's files. One <file>
# entry per line is required so the filter is unambiguous.
if [ -n "$EMIT_SHARD" ]; then
    if [ ! -f "$SCOPE_FILE" ]; then
        echo "mutation_gate: FAIL — mutation scope manifest is missing at $SCOPE_FILE." >&2
        exit 1
    fi
    owned="$(shard_targets)"
    if [ -z "$owned" ]; then
        echo "mutation_gate: FAIL — shard $SHARD_I/$SHARD_N owns zero scope files." >&2
        exit 1
    fi
    if grep -Eq '</file>.*<file>' "$SCOPE_FILE"; then
        echo "mutation_gate: FAIL — $SCOPE_FILE packs multiple <file> entries on one line; emit needs one entry per line." >&2
        exit 1
    fi
    GATE_OWNED="$owned" GATE_TIMEOUT="$COMMAND_TIMEOUT" awk '
        BEGIN {
            n = split(ENVIRON["GATE_OWNED"], arr, "\n")
            for (k = 1; k <= n; k++) if (arr[k] != "") keep[arr[k]] = 1
        }
        /<command / && ENVIRON["GATE_TIMEOUT"] != "" {
            gsub(/timeout="[0-9]*"/, "timeout=\"" ENVIRON["GATE_TIMEOUT"] "\"")
            print
            next
        }
        /<file>/ {
            path = $0
            sub(/^.*<file>/, "", path)
            sub(/<\/file>.*$/, "", path)
            if (path in keep) print
            next
        }
        { print }
    ' "$SCOPE_FILE" > "$EMIT_OUT"
    echo "mutation_gate: shard $SHARD_I/$SHARD_N config written to $EMIT_OUT ($(printf '%s\n' "$owned" | grep -c . || true) files)"
    exit 0
fi

# Resolve the base ref when the caller did not name one: the merge base with the
# default branch (origin/master, else master). A missing base is a hard error —
# the gate cannot fail closed against an unknown diff.
if [ -z "$BASE" ]; then
    if git -C "$ROOT_DIR" rev-parse --verify -q origin/master >/dev/null; then
        DEFAULT_REF="origin/master"
    elif git -C "$ROOT_DIR" rev-parse --verify -q master >/dev/null; then
        DEFAULT_REF="master"
    else
        echo "mutation_gate: no base ref and no origin/master|master to diff against" >&2
        exit 2
    fi
    BASE="$(git -C "$ROOT_DIR" merge-base "$DEFAULT_REF" "$HEAD" 2>/dev/null || true)"
    if [ -z "$BASE" ]; then
        echo "mutation_gate: could not compute merge base with $DEFAULT_REF" >&2
        exit 2
    fi
fi

# The protected tree whose behavior the gate defends: the emitted Layer 3
# facade AND the suites that prove its kill rate. A change under any of these
# without a 100% report for the mutation scope fails the gate — a PR that
# deletes or weakens a transport suite under `test/` must re-sweep, not slip
# through because `lib/` is untouched (the kill result depends on the suite, so
# weakening it is a real change to what the gate proves). `--lib-path` replaces
# the default for a per-package invocation.
LIB_PATHS=("lib" "test")
if [ -n "${LIB_PATHS_OVERRIDE[*]:-}" ]; then
    LIB_PATHS=("${LIB_PATHS_OVERRIDE[@]}")
fi

# Changed paths in the PR (base..head), scoped to the protected trees plus the
# scope manifest itself: a manifest-only change narrows or widens what the gate
# proves, so it must carry a fresh report exactly like a lib change. A failed
# comparison (an invalid base ref, a git error) is propagated as a hard error —
# never suppressed into an empty result that would silently pass the gate.
if ! CHANGED_PATHS="$(
    git -C "$ROOT_DIR" diff --name-only "$BASE..$HEAD" -- "${LIB_PATHS[@]}" "$SCOPE_FILE"
)"; then
    echo "mutation_gate: FAIL — git diff $BASE..$HEAD failed (invalid base ref?)." >&2
    exit 2
fi

# No gated change → nothing to gate (unless a report is explicitly required).
if [ -z "$CHANGED_PATHS" ] && [ "$REQUIRE_REPORT" -eq 0 ]; then
    echo "mutation_gate: no lib/, test/ or scope-manifest change in $BASE..$HEAD — pass"
    exit 0
fi

# The report must exist. Fail closed: a lib change with no report is a gap, not
# an assumption. The path is relative to the repo (cwd), matching the committed
# `mutation-out/mutation-test.xunit.xml` the CI job generates.
if [ ! -f "$REPORT" ]; then
    echo "mutation_gate: FAIL — protected paths changed but no mutation report at $REPORT." >&2
    echo "  Changed paths:" >&2
    printf '%s\n' "$CHANGED_PATHS" | sed 's/^/    /' >&2
    echo "  Generate one at the commit under review, as described in mutation-scope.xml. Do not commit it: mutation-out/ is git-ignored, and a commit moves HEAD away from the run marker." >&2
    exit 1
fi

if [ ! -f "$SCOPE_FILE" ]; then
    echo "mutation_gate: FAIL — mutation scope manifest is missing at $SCOPE_FILE." >&2
    exit 1
fi

HTML_REPORT="$(dirname "$REPORT")/mutation-test-report.html"
if [ ! -f "$HTML_REPORT" ]; then
    echo "mutation_gate: FAIL — HTML completeness report is missing at $HTML_REPORT." >&2
    exit 1
fi

# Bind the report pair to the exact commit under review. CI generates both
# reports in a fresh output directory and writes this marker after the sweep, so
# stale reports from another commit cannot satisfy the completeness fallback.
RUN_HEAD_FILE="$(dirname "$REPORT")/mutation-run.head"
if [ ! -f "$RUN_HEAD_FILE" ]; then
    echo "mutation_gate: FAIL — mutation run marker is missing at $RUN_HEAD_FILE." >&2
    exit 1
fi
REPORT_HEAD="$(tr -d '[:space:]' < "$RUN_HEAD_FILE")"
EXPECTED_HEAD="$(git -C "$ROOT_DIR" rev-parse "$HEAD")"
if [ "$REPORT_HEAD" != "$EXPECTED_HEAD" ]; then
    echo "mutation_gate: FAIL — mutation report $REPORT_HEAD does not match HEAD $EXPECTED_HEAD." >&2
    echo "  Regenerate the report pair from the exact commit under review." >&2
    exit 1
fi

# The shard's owned targets when --shard is set, else the whole scope. The
# completeness check below then validates exactly the files this shard swept.
if [ "$SHARD_N" -gt 0 ]; then
    SCOPE_TARGETS="$(shard_targets)"
    if [ -z "$SCOPE_TARGETS" ]; then
        echo "mutation_gate: FAIL — shard $SHARD_I/$SHARD_N owns zero scope files." >&2
        exit 1
    fi
else
    SCOPE_TARGETS="$(scope_file_targets)"
fi
if [ -z "$SCOPE_TARGETS" ]; then
    echo "mutation_gate: FAIL — mutation scope manifest $SCOPE_FILE lists no files." >&2
    exit 1
fi

ZERO_MUTANT_FILES="$(
    # mutation_test 1.8.1 emits each file row across multiple lines and nests a
    # detection-rate table inside it. Track row depth so the nested </tr> does
    # not end the file row before its killed / total counts are reached.
    awk '
        /<td[^>]*class="FileLink"/ {
            path = $0
            sub(/^.*<a [^>]*>/, "", path)
            sub(/<\/a>.*$/, "", path)
            current = path
            depth = 1
            if ($0 ~ /0 \/ 0/) zero[current] = 1
            next
        }
        depth > 0 {
            if ($0 ~ /0 \/ 0/) zero[current] = 1
            opens = gsub(/<tr[ >]/, "")
            closes = gsub(/<\/tr>/, "")
            depth += opens - closes
            if (depth <= 0) { depth = 0; current = "" }
        }
        END { for (path in zero) print path }
    ' "$HTML_REPORT"
)"

MISSING_SCOPE_FILES=""
while IFS= read -r target; do
    [ -z "$target" ] && continue
    if grep -Fq "classname=\"$target\"" "$REPORT"; then
        continue
    fi
    if grep -Fxq "$target" <<< "$ZERO_MUTANT_FILES"; then
        continue
    fi
    MISSING_SCOPE_FILES="${MISSING_SCOPE_FILES}${target}"$'\n'
done <<< "$SCOPE_TARGETS"

if [ -n "$MISSING_SCOPE_FILES" ]; then
    echo "mutation_gate: FAIL — report $REPORT does not include every scoped source file:" >&2
    printf '%s' "$MISSING_SCOPE_FILES" | sed 's/^/    /' >&2
    exit 1
fi

# Parse the xunit totals mutation_test emits (`-f xunit`): one <testsuite>
# per mutation rule, each carrying tests="N" failures="F" errors="E".
# `tests` counts every mutant. In mutation_test's xunit the per-suite
# attributes are:
#   failures = undetectedCount            (survivors — tests passed anyway)
#   errors   = blockedCount = timeout + notCovered
# so `failures + errors` is the NOT-killed count; a killed mutant contributes
# to neither. Killed = tests - failures - errors. Sum across ALL suites.
TESTS="$(
    grep -o 'tests="[0-9]*"' "$REPORT" | grep -o '[0-9]*' \
        | awk '{s+=$1} END {print s+0}' || true
)"
FAILURES="$(
    grep -o 'failures="[0-9]*"' "$REPORT" | grep -o '[0-9]*' \
        | awk '{s+=$1} END {print s+0}' || true
)"
ERRORS="$(
    grep -o 'errors="[0-9]*"' "$REPORT" | grep -o '[0-9]*' \
        | awk '{s+=$1} END {print s+0}' || true
)"

if [ -z "$TESTS" ] || [ -z "$FAILURES" ] || [ -z "$ERRORS" ]; then
    echo "mutation_gate: FAIL — could not parse xunit totals from $REPORT." >&2
    echo "  Expected a mutation_test -f xunit report with tests/failures/errors." >&2
    exit 1
fi

# 0 mutants is a VACUOUS PASS, but only here — after every integrity check above
# (report exists, HTML exists, run marker matches HEAD, scope manifest lists
# files, every scoped file is present in the report or recorded 0/0). A sweep
# that genuinely ran and found no mutable construct (today's emitted adapters
# are empty `final class`es) lands here; a broken/empty sweep fails closed
# earlier. The message says so explicitly — never a silent green. The gate
# becomes load-bearing from the first emitted adapter that carries behavior
# (ZFA-003 persistence adapters, #2327).
if [ "$TESTS" -eq 0 ]; then
    echo "mutation_gate: VACUOUS PASS — 0 mutants in the mutation scope (scaffold)."
    echo "  Nothing mutable yet; the 100% gate enforces from the first mutant."
    exit 0
fi

# `failures + errors` is the NOT-killed count (survivors + blocked); a mutant
# is killed only when it appears in neither. Fail closed unless every mutant
# was killed — i.e. failures + errors must be 0.
NOT_KILLED=$(( FAILURES + ERRORS ))
if [ "$NOT_KILLED" -ne 0 ]; then
    echo "mutation_gate: FAIL — $NOT_KILLED mutant(s) of $TESTS NOT killed in the mutation scope" >&2
    echo "  ($FAILURES undetected survivor(s) + $ERRORS blocked/timeout(s))." >&2
    echo "  Changed paths:" >&2
    printf '%s\n' "$CHANGED_PATHS" | sed 's/^/    /' >&2
    echo "  Every lib mutant must be killed; see $REPORT for the survivors." >&2
    exit 1
fi

echo "mutation_gate: pass — 100% of $TESTS mutants killed in the mutation scope"
exit 0
