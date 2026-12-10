#!/usr/bin/env bash
# Run this repository's CI locally, through the `zuraffa_ci` package.
#
# The model — workflow parsing, expression expansion, the job graph, verdicts,
# the merge worktree — lives in `zuraffa_ci`, so the four repositories cannot
# drift into four forked simulators. This file is the adapter: it finds the
# engine, names this repository as the target, and passes the flags through.
#
# Usage:
#   scripts/local_ci.sh                  every job of the pull_request workflow
#   scripts/local_ci.sh --plan           the plan with cost hints, run nothing
#   scripts/local_ci.sh --list           workflows, triggers and jobs in this repo
#   scripts/local_ci.sh --job <id>       one job (repeatable, comma-separated)
#   scripts/local_ci.sh --event push     simulate the push-triggered workflows
#   scripts/local_ci.sh --keep-going     do not stop at the first failing job
#   scripts/local_ci.sh --merge-with origin/master
#                                        grade the MERGE result in a throwaway
#                                        worktree (the tree CI actually grades)
#   scripts/local_ci.sh --mutation       the whole mutation chain, graded: the
#                                        scope decision, the partition, every
#                                        slice, and the aggregate (hours)
#   scripts/local_ci.sh --include-mutation
#                                        the same chain inside the full run
#   scripts/local_ci.sh --diff-only      grade only the pushed range instead of
#                                        the whole scope a PR run judges
#   scripts/local_ci.sh --json           machine-readable report
#
# `--plan` and `--dry-run` are the same thing. `--repo` is this repository.
#
# What it does not reproduce, and says so per job instead of guessing:
#   * a `uses:` step other than checkout / setup-dart is a note, and the job is
#     PARTIAL — never PASS;
#   * `${{ github.event.* }}`, `${{ secrets.* }}`, `${{ steps.*.outputs.* }}`
#     skip that step with the expression named in the reason. There is no
#     LOCAL_CI_SECRET_* support yet: a step that needs a real secret reports
#     PARTIAL rather than running with a guessed value;
#   * jobs run sequentially, and matrix `include` / `exclude` are not expanded.
#
# Where the engine comes from, in order:
#   1. $ZURAFFA_CI_PACKAGE            — an explicit checkout
#   2. a sibling `../zuraffa_ci`      — the usual development layout
#   3. the published package          — `dart pub global activate` once, then
#      `dart pub global run`. Pin it with $ZURAFFA_CI_VERSION (default ^0.2.0).
#
# The third path is what makes a fresh clone work: no sibling checkout, no
# dependency in this repository's pubspec, one activation per machine.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CI_VERSION="${ZURAFFA_CI_VERSION:-^0.2.0}"

# 1. explicit checkout, 2. the development sibling.
PACKAGE_DIR=""
if [ -n "${ZURAFFA_CI_PACKAGE:-}" ]; then
    PACKAGE_DIR="$ZURAFFA_CI_PACKAGE"
elif [ -f "$ROOT_DIR/../zuraffa_ci/pubspec.yaml" ]; then
    PACKAGE_DIR="$ROOT_DIR/../zuraffa_ci"
fi

if [ -n "$PACKAGE_DIR" ]; then
    if [ ! -f "$PACKAGE_DIR/pubspec.yaml" ]; then
        echo "local_ci: no zuraffa_ci at $PACKAGE_DIR" >&2
        echo "local_ci: unset ZURAFFA_CI_PACKAGE or point it at a checkout" >&2
        exit 2
    fi
    cd "$PACKAGE_DIR"
    exec dart run zuraffa_ci:local_ci --repo "$ROOT_DIR" "$@"
fi

# 3. the published package. Activate once (the same remedy the fleet applies to
# the `zorphy` CLI), then run it; nothing is added to this repository.
#
# The activation is checked against $CI_VERSION rather than merely for presence.
# A machine that once activated an older release would otherwise keep running
# that release forever - `--help` succeeds, so nothing re-activates - and the
# fleet splits into engines that disagree about what CI means.
ge() { # $1 >= $2, as major.minor.patch
    local want_i have_i
    for i in 1 2 3; do
        have_i="$(printf '%s' "$1" | cut -d. -f"$i")"
        want_i="$(printf '%s' "$2" | cut -d. -f"$i")"
        have_i="${have_i%%[!0-9]*}"; have_i="${have_i:-0}"
        want_i="${want_i%%[!0-9]*}"; want_i="${want_i:-0}"
        [ "$have_i" -gt "$want_i" ] && return 0
        [ "$have_i" -lt "$want_i" ] && return 1
    done
    return 0
}
satisfies() { # $1 = activated, $2 = the ^X.Y.Z requirement
    local want="${2#^}" w_major="${2#^}"
    w_major="${w_major%%.*}"
    local w_rest="${2#^}"; w_rest="${w_rest#*.}"
    local w_minor="${w_rest%%.*}"
    local upper
    ge "$1" "$want" || return 1
    # The upper bound is exclusive: ^0.2.0 means < 0.3.0, not <= 0.3.0.
    if [ "$w_major" -eq 0 ]; then
        upper="0.$((w_minor + 1)).0"
    else
        upper="$((w_major + 1)).0.0"
    fi
    ! ge "$1" "$upper"
}

activated="$(dart pub global list 2>/dev/null | awk '$1=="zuraffa_ci"{print $2; exit}')"
if [ -z "$activated" ] || ! satisfies "$activated" "$CI_VERSION"; then
    echo "local_ci: activating zuraffa_ci $CI_VERSION (had ${activated:-none})" >&2
    dart pub global activate zuraffa_ci "$CI_VERSION"
fi

cd "$ROOT_DIR"
exec dart pub global run zuraffa_ci:local_ci --repo "$ROOT_DIR" "$@"
