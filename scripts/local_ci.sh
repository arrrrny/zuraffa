#!/usr/bin/env bash
# Run this repository's CI locally, through the `zuraffa_ci` package.
#
# The model — workflow parsing, expression expansion, the job graph, verdicts,
# the merge worktree — lives in `zuraffa_ci`, so the four repositories cannot
# drift into four forked simulators. This file is the adapter: it names this
# repository as the target and passes the flags through.
#
# Usage:
#   scripts/local_ci.sh                  every job of the pull_request workflow
#   scripts/local_ci.sh --plan           print the plan with cost hints, run nothing
#   scripts/local_ci.sh --list           workflows, triggers and jobs in this repo
#   scripts/local_ci.sh --job <id>       one job (repeatable, comma-separated)
#   scripts/local_ci.sh --event push     simulate the push-triggered workflows
#   scripts/local_ci.sh --keep-going     do not stop at the first failing job
#   scripts/local_ci.sh --merge-with origin/master
#                                        grade the MERGE result, in a throwaway
#                                        worktree (what CI actually grades)
#   scripts/local_ci.sh --include-mutation
#                                        also run the mutation sweeps (hours)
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
# Where the package lives:
#   ZURAFFA_CI_PACKAGE=/path/to/zuraffa_ci scripts/local_ci.sh
# defaults to a sibling checkout next to this repository.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CI_PACKAGE="${ZURAFFA_CI_PACKAGE:-$ROOT_DIR/../zuraffa_ci}"

if [ ! -f "$CI_PACKAGE/pubspec.yaml" ]; then
    echo "local_ci: zuraffa_ci not found at $CI_PACKAGE" >&2
    echo "local_ci: set ZURAFFA_CI_PACKAGE to the package checkout" >&2
    exit 2
fi

cd "$CI_PACKAGE"
exec dart run zuraffa_ci:local_ci --repo "$ROOT_DIR" "$@"
