#!/usr/bin/env bash
# check_coverage.sh — the line-coverage gate, through `zuraffa_ci`.
#
# The gate itself lives in `zuraffa_ci` (`zci coverage`): one published
# implementation, a one-line adapter per repository. This file is that adapter —
# and this repository had no coverage gate at all, so it is also the whole of
# what was added locally. Nothing here measures anything: it hands off.
#
# What the engine does, i.e. what used to be ~120 lines in `zuraffa_core`:
#
#   * it runs the suite with coverage collection and formats the report to lcov;
#   * it measures ONLY this package's own `lib/` — the lcov also carries every
#     transitive dependency (pub-cache) and the test files themselves, and
#     summing those measures nothing;
#   * it closes the completeness hole: `dart test --coverage` records only the
#     files that were COMPILED, so a lib source no test imports is absent from
#     the report and would pass vacuously. A throwaway bootstrap test importing
#     every non-generated, non-`part of` lib source joins the same run. It lives
#     in a temp directory, never in this checkout — and the tree is
#     byte-identical afterwards;
#   * it names every uncovered line, and treats a red suite as no verdict at all.
#
# Usage:
#   bash scripts/check_coverage.sh [--min <percent>] [--lcov <path>]
#
# `--min` defaults to 100. The committed floor is `coverage-floor.txt`; CI reads
# it — `bash scripts/check_coverage.sh --min "$(cat coverage-floor.txt)"` — and
# `test/release/coverage_floor_ratchet_test.dart` is the ratchet that keeps that
# number from going down.
#
# Exit codes: 0 pass (or nothing to cover yet), 1 below --min, 2 usage, 3 the
# suite itself failed red.
#
# Where the engine comes from, in order:
#   1. $ZURAFFA_CI_PACKAGE        — an explicit checkout
#   2. a sibling ../zuraffa_ci    — the usual development layout
#   3. the published package      — the zci_engine.sh guard activates the
#      pin once (when the installed engine does not satisfy it), then runs
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The pin is a Pub constraint, and so is the satisfaction decision: both live
# in scripts/zci_engine.sh (default ^1.5.16, as local_ci.sh uses). A caret is
# not a version, so no literal comparison can decide activation.
ZURAFFA_CI_VERSION="${ZURAFFA_CI_VERSION:-^1.5.16}"; export ZURAFFA_CI_VERSION

MIN=100
LCOV="coverage/lcov.info"
while [ $# -gt 0 ]; do
    case "$1" in
        --min)
            [ $# -ge 2 ] || { echo "check_coverage: --min needs a value" >&2; exit 2; }
            MIN="$2"; shift 2 ;;
        --lcov)
            [ $# -ge 2 ] || { echo "check_coverage: --lcov needs a value" >&2; exit 2; }
            LCOV="$2"; shift 2 ;;
        -h|--help) sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "check_coverage: unknown argument: $1" >&2; exit 2 ;;
    esac
done

command -v dart >/dev/null 2>&1 || { echo "check_coverage: dart is required" >&2; exit 2; }

args=(coverage --min "$MIN" --lcov "$LCOV")

PACKAGE_DIR=""
if [ -n "${ZURAFFA_CI_PACKAGE:-}" ]; then
    PACKAGE_DIR="$ZURAFFA_CI_PACKAGE"
elif [ -f "$ROOT_DIR/../zuraffa_ci/pubspec.yaml" ]; then
    PACKAGE_DIR="$ROOT_DIR/../zuraffa_ci"
fi

if [ -n "$PACKAGE_DIR" ]; then
    if [ ! -f "$PACKAGE_DIR/pubspec.yaml" ]; then
        echo "check_coverage: no zuraffa_ci at $PACKAGE_DIR" >&2
        echo "check_coverage: unset ZURAFFA_CI_PACKAGE or point it at a checkout" >&2
        exit 2
    fi
    cd "$PACKAGE_DIR"
    # Pin the absolute path: the caller's relative PACKAGE_DIR means something
    # else once we return to ROOT_DIR below.
    PACKAGE_DIR="$PWD"
    # Name the revision being run. The ceiling keeps `git rev-parse` inside the
    # package: without it a package that is not its own checkout reports the
    # consumer's HEAD.
    echo "check_coverage: zuraffa_ci $(GIT_CEILING_DIRECTORIES="$PWD/.." git rev-parse --short HEAD 2>/dev/null || echo unknown)" >&2
    # `zci coverage` measures the package it is STARTED in, so run from the
    # consumer root. The sibling's entrypoint is addressed by path: its own
    # package config resolves there, while `dart run zuraffa_ci:zci` would
    # resolve from this package, which does not depend on zuraffa_ci.
    cd "$ROOT_DIR"
    exec dart run "$PACKAGE_DIR/bin/zci.dart" "${args[@]}"
fi

# 3. the published package. Engine resolution lives in scripts/zci_engine.sh
# (canonical zuraffa_ci guard, ZURAFFA_CI_VERSION default ^1.5.16): it
# activates the pin whenever the activated engine does not satisfy it -- not
# only when nothing is installed -- and fails with the remedy instead of
# running a stranger. Satisfaction is decided by the engine itself
# (`zci version --satisfies`), so the contract and the engine never disagree
# about semver, and a constraint is never compared to a version literally.
. "$ROOT_DIR/scripts/zci_engine.sh"
zci_engine_guard || exit 2

cd "$ROOT_DIR"
exec dart pub global run zuraffa_ci:zci "${args[@]}"
