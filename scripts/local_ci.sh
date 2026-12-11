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
#      `dart pub global run`. Pin it with $ZURAFFA_CI_VERSION (default ^0.3.0).
#
# The third path is what makes a fresh clone work: no sibling checkout, no
# dependency in this repository's pubspec, one activation per machine.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CI_VERSION="${ZURAFFA_CI_VERSION:-^0.3.0}"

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
#
# $CI_VERSION is a Pub version constraint, the syntax `dart pub global activate`
# accepts: a caret (^0.2.1), a range (>=0.2.0 <0.3.0, whitespace after an
# operator allowed: `>= 0.2.0`), an exact version, `any`, or a union of those
# joined by `||`. The checks below agree with Pub, so they implement SemVer
# precedence: a prerelease sorts BELOW its stable version (0.2.0-dev.1 does not
# satisfy ^0.2.0) instead of being truncated to its major.minor.patch fields,
# and an exclusive upper bound excludes prereleases of its core version
# (<0.3.0 does not satisfy 0.3.0-dev.1, like pub_semver's `max.firstPreRelease`).

# Prints -1, 0 or 1 as $1 sorts below, equal to, or above $2 (SemVer 2.0.0).
version_compare() {
    local a="${1%%+*}" b="${2%%+*}"
    local a_core="${a%%-*}" b_core="${b%%-*}"
    local a_pre='' b_pre=''
    case "$a" in *-*) a_pre="${a#*-}" ;; esac
    case "$b" in *-*) b_pre="${b#*-}" ;; esac
    local i x y
    for i in 1 2 3; do
        x="$(printf '%s' "$a_core" | cut -d. -f"$i")"
        y="$(printf '%s' "$b_core" | cut -d. -f"$i")"
        x="${x%%[!0-9]*}"; x="${x:-0}"
        y="${y%%[!0-9]*}"; y="${y:-0}"
        if [ "$x" -gt "$y" ]; then echo 1; return 0; fi
        if [ "$x" -lt "$y" ]; then echo -1; return 0; fi
    done
    # Equal cores: a version WITH a prerelease sorts below the stable one.
    if [ -z "$a_pre" ] && [ -z "$b_pre" ]; then echo 0; return 0; fi
    if [ -z "$a_pre" ]; then echo 1; return 0; fi
    if [ -z "$b_pre" ]; then echo -1; return 0; fi
    local a_rest="$a_pre" b_rest="$b_pre" a_id b_id a_num b_num
    while [ -n "$a_rest" ] || [ -n "$b_rest" ]; do
        a_id="${a_rest%%.*}"
        case "$a_rest" in *.*) a_rest="${a_rest#*.}" ;; *) a_rest='' ;; esac
        b_id="${b_rest%%.*}"
        case "$b_rest" in *.*) b_rest="${b_rest#*.}" ;; *) b_rest='' ;; esac
        # A longer prerelease list sorts above its prefix
        # (1.0.0-alpha < 1.0.0-alpha.1).
        if [ -z "$a_id" ]; then echo -1; return 0; fi
        if [ -z "$b_id" ]; then echo 1; return 0; fi
        if [ -n "${a_id##*[!0-9]*}" ] && [ -n "${b_id##*[!0-9]*}" ]; then
            # Both numeric: compare as numbers of any length.
            a_num="${a_id#"${a_id%%[!0]*}"}"; a_num="${a_num:-0}"
            b_num="${b_id#"${b_id%%[!0]*}"}"; b_num="${b_num:-0}"
            if [ "${#a_num}" -ne "${#b_num}" ]; then
                if [ "${#a_num}" -gt "${#b_num}" ]; then echo 1; else echo -1; fi
                return 0
            fi
            if [ "$a_num" != "$b_num" ]; then
                if [ "$a_num" \> "$b_num" ]; then echo 1; else echo -1; fi
                return 0
            fi
        elif [ -n "${a_id##*[!0-9]*}" ]; then
            # A numeric identifier sorts below an alphanumeric one.
            echo -1; return 0
        elif [ -n "${b_id##*[!0-9]*}" ]; then
            echo 1; return 0
        elif [ "$a_id" != "$b_id" ]; then
            # Alphanumeric: ASCII order (the C locale, not the host's).
            if [ "$(printf '%s\n%s\n' "$a_id" "$b_id" | LC_ALL=C sort | head -n1)" = "$a_id" ]; then
                echo -1
            else
                echo 1
            fi
            return 0
        fi
    done
    echo 0
}

ge() { [ "$(version_compare "$1" "$2")" -ge 0 ]; }

# True when $1 is below the exclusive upper bound $2 the way Pub reads it:
# pub_semver normalizes an exclusive stable max to max.firstPreRelease, so
# <0.3.0 (and the ^0.2.0 upper bound) also excludes 0.3.0-dev.1.
exclusive_upper_allows() {
    local version="$1" bound="$2" bound_core="${2%%+*}"
    if [ "$(version_compare "$version" "$bound")" -ge 0 ]; then return 1; fi
    case "$version" in
        *-*)
            case "$bound_core" in
                *-*) ;; # a prerelease bound compares as written
                *)
                    if [ "${version%%-*}" = "$bound_core" ]; then return 1; fi
                    ;;
            esac
            ;;
    esac
    return 0
}

# True when $1 satisfies the caret constraint ^$2 (Pub's rule: the upper bound
# bumps the leftmost non-zero component).
satisfies_caret() {
    local version="$1" base="$2" major minor rest patch upper
    major="${base%%.*}"
    rest="${base#*.}"; minor="${rest%%.*}"
    rest="${rest#*.}"; patch="${rest%%.*}"
    major="${major%%[!0-9]*}"; major="${major#"${major%%[!0]*}"}"; major="${major:-0}"
    minor="${minor%%[!0-9]*}"; minor="${minor#"${minor%%[!0]*}"}"; minor="${minor:-0}"
    patch="${patch%%[!0-9]*}"; patch="${patch#"${patch%%[!0]*}"}"; patch="${patch:-0}"
    if [ "$(version_compare "$version" "$base")" -lt 0 ]; then return 1; fi
    if [ "$major" -ne 0 ]; then
        upper="$((major + 1)).0.0"
    elif [ "$minor" -ne 0 ]; then
        upper="0.$((minor + 1)).0"
    else
        upper="0.0.$((patch + 1))"
    fi
    exclusive_upper_allows "$version" "$upper"
}

# True when $1 satisfies the single constraint term $2.
satisfies_term() {
    local version="$1" term="$2" op='=' bound order
    case "$term" in
        any) return 0 ;;
        '^'*) satisfies_caret "$version" "${term#^}"; return ;;
        '>='*) op='>=' ;;
        '<='*) op='<=' ;;
        '>'*) op='>' ;;
        '<'*) op='<' ;;
    esac
    bound="$term"
    if [ "$op" != '=' ]; then bound="${term#"$op"}"; fi
    order="$(version_compare "$version" "$bound")"
    case "$op" in
        '>=') [ "$order" -ge 0 ] ;;
        '<=') [ "$order" -le 0 ] ;;
        '>') [ "$order" -gt 0 ] ;;
        '<') exclusive_upper_allows "$version" "$bound" ;;
        '=') [ "$order" -eq 0 ] ;;
    esac
}

# True when $1 satisfies the Pub constraint $2 (a union of intersections:
# ">=1.0.0 <2.0.0 || ^3.0.0").
satisfies() {
    local version="$1" alternatives="$2" alternative term ok pending
    while :; do
        alternative="${alternatives%%||*}"
        case "$alternatives" in *'||'*) alternatives="${alternatives#*||}" ;; *) alternatives='' ;; esac
        ok=1
        pending=''
        for term in $alternative; do
            # Pub ignores whitespace between an operator and its version
            # (`>= 0.2.0`): glue such a token to the term that follows it.
            case "$term" in
                '>='|'<='|'>'|'<'|'^'|'=')
                    pending="$term"
                    continue
                    ;;
            esac
            if ! satisfies_term "$version" "$pending$term"; then ok=0; break; fi
            pending=''
        done
        # A trailing operator is not a constraint Pub accepts.
        if [ -n "$pending" ]; then ok=0; fi
        if [ "$ok" -eq 1 ]; then return 0; fi
        if [ -z "$alternatives" ]; then return 1; fi
    done
}

activated="$(dart pub global list 2>/dev/null | awk '$1=="zuraffa_ci"{print $2; exit}')"
if [ -z "$activated" ] || ! satisfies "$activated" "$CI_VERSION"; then
    echo "local_ci: activating zuraffa_ci $CI_VERSION (had ${activated:-none})" >&2
    dart pub global activate zuraffa_ci "$CI_VERSION"
fi

cd "$ROOT_DIR"
exec dart pub global run zuraffa_ci:local_ci --repo "$ROOT_DIR" "$@"
