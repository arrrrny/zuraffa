#!/usr/bin/env bash
# gate-timeout: 5400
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
CI_VERSION="${ZURAFFA_CI_VERSION:-^1.0.0}"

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
# $ZURAFFA_CI_VERSION is a Pub version constraint (^0.2.1, ">=0.2.0 <0.3.0",
# "any", ...), not necessarily a caret. The activated engine satisfies it only
# when Pub's own SemVer rules say so: a prerelease sorts BELOW its stable
# version, so 0.2.0-dev.1 never satisfies a ^0.2.0 floor. The comparison and
# the constraint parsing live here because the gate decides offline, before
# anything is activated.
_semver_core() { # $1 = version -> "major minor patch" (short forms default to 0)
    local core="${1%%+*}"
    core="${core%%-*}"
    local major minor patch rest
    major="${core%%.*}"
    rest="${core#*.}"
    if [ "$rest" = "$core" ]; then
        minor=0; patch=0
    else
        minor="${rest%%.*}"
        patch="${rest#*.}"
        [ "$patch" = "$rest" ] && patch=0
    fi
    major="${major%%[!0-9]*}"; major="${major:-0}"
    minor="${minor%%[!0-9]*}"; minor="${minor:-0}"
    patch="${patch%%[!0-9]*}"; patch="${patch:-0}"
    printf '%s %s %s\n' "$major" "$minor" "$patch"
}
_semver_ids_cmp() { # $1 <=> $2, dot-separated identifiers; prints -1, 0 or 1
    # SemVer identifiers are ASCII and Pub compares them by code unit (Dart
    # String.compareTo), not by the host's locale collation: under
    # LANG=en_US.UTF-8 "RC1" sorts after "dev", while Pub orders RC1 < dev.
    local LC_ALL=C
    local -a a_ids b_ids
    IFS=. read -r -a a_ids <<< "$1"
    IFS=. read -r -a b_ids <<< "$2"
    local shared=${#a_ids[@]}
    [ "${#b_ids[@]}" -lt "$shared" ] && shared=${#b_ids[@]}
    local k a_i b_i
    for (( k=0; k<shared; k++ )); do
        a_i="${a_ids[k]}"; b_i="${b_ids[k]}"
        if [[ "$a_i" =~ ^[0-9]+$ && "$b_i" =~ ^[0-9]+$ ]]; then
            a_i=$((10#$a_i)); b_i=$((10#$b_i))
            if [ "$a_i" -gt "$b_i" ]; then echo 1; return; fi
            if [ "$a_i" -lt "$b_i" ]; then echo -1; return; fi
            continue
        elif [[ "$a_i" =~ ^[0-9]+$ ]]; then
            echo -1; return   # numeric identifiers sort below alphanumeric
        elif [[ "$b_i" =~ ^[0-9]+$ ]]; then
            echo 1; return
        fi
        if [[ "$a_i" > "$b_i" ]]; then echo 1; return; fi
        if [[ "$a_i" < "$b_i" ]]; then echo -1; return; fi
    done
    if [ "${#a_ids[@]}" -gt "${#b_ids[@]}" ]; then echo 1; return; fi
    if [ "${#a_ids[@]}" -lt "${#b_ids[@]}" ]; then echo -1; return; fi
    echo 0
}
_semver_cmp() { # $1 <=> $2 by Pub's SemVer precedence; prints -1, 0 or 1
    local a_raw="$1" b_raw="$2"
    local a="${a_raw%%+*}" b="${b_raw%%+*}"
    local a_build="" b_build=""
    [ "${a_raw#*+}" != "$a_raw" ] && a_build="${a_raw#*+}"
    [ "${b_raw#*+}" != "$b_raw" ] && b_build="${b_raw#*+}"
    local a_core="${a%%-*}" b_core="${b%%-*}"
    local a_pre="" b_pre=""
    [ "$a" != "$a_core" ] && a_pre="${a#*-}"
    [ "$b" != "$b_core" ] && b_pre="${b#*-}"
    local a_major a_minor a_patch b_major b_minor b_patch
    read -r a_major a_minor a_patch <<< "$(_semver_core "$a_core")"
    read -r b_major b_minor b_patch <<< "$(_semver_core "$b_core")"
    local i a_i b_i cmp
    for i in 0 1 2; do
        case "$i" in
            0) a_i="$a_major"; b_i="$b_major" ;;
            1) a_i="$a_minor"; b_i="$b_minor" ;;
            *) a_i="$a_patch"; b_i="$b_patch" ;;
        esac
        a_i=$((10#$a_i)); b_i=$((10#$b_i))
        if [ "$a_i" -gt "$b_i" ]; then echo 1; return; fi
        if [ "$a_i" -lt "$b_i" ]; then echo -1; return; fi
    done
    # A prerelease sorts below the stable version it precedes.
    if [ -z "$a_pre" ] && [ -z "$b_pre" ]; then
        :
    elif [ -z "$a_pre" ]; then
        echo 1; return
    elif [ -z "$b_pre" ]; then
        echo -1; return
    else
        cmp="$(_semver_ids_cmp "$a_pre" "$b_pre")"
        [ "$cmp" != 0 ] && { echo "$cmp"; return; }
    fi
    # Build metadata is the last tie-breaker, exactly as Pub orders it.
    if [ -z "$a_build" ] && [ -n "$b_build" ]; then echo -1; return; fi
    if [ -n "$a_build" ] && [ -z "$b_build" ]; then echo 1; return; fi
    if [ -z "$a_build" ] && [ -z "$b_build" ]; then echo 0; return; fi
    _semver_ids_cmp "$a_build" "$b_build"
}
_semver_ge() { [ "$(_semver_cmp "$1" "$2")" -ge 0 ]; }
_semver_lt() { [ "$(_semver_cmp "$1" "$2")" -lt 0 ]; }
# True when $1 satisfies the Pub constraint $2: a union of ranges joined by
# `||` (">=1.0.0 <2.0.0 || ^3.0.0"), each range graded by satisfies_range.
satisfies() {
    local version="$1" alternatives="$2" alternative
    while :; do
        alternative="${alternatives%%||*}"
        case "$alternatives" in
            *'||'*) alternatives="${alternatives#*||}" ;;
            *) alternatives='' ;;
        esac
        satisfies_range "$version" "$alternative" && return 0
        [ -z "$alternatives" ] && return 1
    done
}

satisfies_range() { # $1 = activated version, $2 = a single Pub range
    local version="$1" constraint="$2"
    constraint="${constraint#"${constraint%%[![:space:]]*}"}"
    constraint="${constraint%"${constraint##*[![:space:]]}"}"
    [ -n "$constraint" ] || constraint="any"
    [ "$constraint" = "any" ] && return 0
    # Pub ignores whitespace after an operator: ">= 0.2.0 < 0.3.0" and "^ 0.2.0"
    # are the same constraints as ">=0.2.0 <0.3.0" and "^0.2.0". Normalize
    # first so the term loop below never sees a bare operator.
    constraint="$(printf '%s' "$constraint" \
        | sed -E -e 's/([<>]=?)[[:space:]]+/\1/g' -e 's/\^[[:space:]]+/\^/')"
    # ^X.Y.Z is Pub's compatible-with range: >=X.Y.Z and <next-breaking-0.
    if [ "${constraint#^}" != "$constraint" ]; then
        local lower="${constraint#^}"
        case "$lower" in
            *[[:space:]]*) return 1 ;;   # Pub rejects a caret mixed with other terms
        esac
        _semver_ge "$version" "$lower" || return 1
        local major minor patch
        read -r major minor patch <<< "$(_semver_core "$lower")"
        if [ "$((10#$major))" -eq 0 ]; then
            _semver_lt "$version" "0.$((10#$minor + 1)).0-0"
        else
            _semver_lt "$version" "$((10#$major + 1)).0.0-0"
        fi
        return
    fi
    local min="" include_min=0 max="" include_max=0 term op ver cmp
    for term in $constraint; do
        op="="; ver="$term"
        case "$term" in
            ">="*) op=">="; ver="${term#>=}" ;;
            "<="*) op="<="; ver="${term#<=}" ;;
            ">"*)  op=">";  ver="${term#>}" ;;
            "<"*)  op="<";  ver="${term#<}" ;;
            "="*)  op="=";  ver="${term#=}" ;;
        esac
        case "$op" in
            ">=")
                cmp=1
                [ -n "$min" ] && cmp="$(_semver_cmp "$ver" "$min")"
                if [ "$cmp" -gt 0 ]; then min="$ver"; include_min=1; fi ;;
            ">")
                cmp=1
                [ -n "$min" ] && cmp="$(_semver_cmp "$ver" "$min")"
                if [ "$cmp" -ge 0 ]; then min="$ver"; include_min=0; fi ;;
            "<=")
                cmp=-1
                [ -n "$max" ] && cmp="$(_semver_cmp "$ver" "$max")"
                if [ "$cmp" -lt 0 ]; then max="$ver"; include_max=1; fi ;;
            "<")
                cmp=-1
                [ -n "$max" ] && cmp="$(_semver_cmp "$ver" "$max")"
                if [ "$cmp" -le 0 ]; then max="$ver"; include_max=0; fi ;;
            "=")
                [ "$(_semver_cmp "$version" "$ver")" -eq 0 ] || return 1 ;;
        esac
    done
    # Pub's exclusive upper bound also excludes prereleases of the max itself
    # (0.3.0-dev.1 is not "<0.3.0"), unless the range is explicitly about that
    # prerelease line (the min shares the max's core).
    if [ -n "$max" ] && [ "$include_max" -eq 0 ]; then
        local stable=1
        case "$max" in *-*|*+*) stable=0 ;; esac
        if [ "$stable" -eq 1 ]; then
            local bump=1
            if [ -n "$min" ]; then
                case "$min" in
                    *-*)
                        local min_core="${min%%+*}"; min_core="${min_core%%-*}"
                        local max_core="${max%%+*}"; max_core="${max_core%%-*}"
                        [ "$min_core" = "$max_core" ] && bump=0 ;;
                esac
            fi
            [ "$bump" -eq 1 ] && max="$max-0"
        fi
    fi
    if [ -n "$min" ]; then
        cmp="$(_semver_cmp "$version" "$min")"
        if [ "$cmp" -lt 0 ]; then return 1; fi
        if [ "$cmp" -eq 0 ] && [ "$include_min" -eq 0 ]; then return 1; fi
    fi
    if [ -n "$max" ]; then
        cmp="$(_semver_cmp "$version" "$max")"
        if [ "$cmp" -gt 0 ]; then return 1; fi
        if [ "$cmp" -eq 0 ] && [ "$include_max" -eq 0 ]; then return 1; fi
    fi
    return 0
}

activated="$(dart pub global list 2>/dev/null | awk '$1=="zuraffa_ci"{print $2; exit}')"
if [ -z "$activated" ] || ! satisfies "$activated" "$CI_VERSION"; then
    echo "local_ci: activating zuraffa_ci $CI_VERSION (had ${activated:-none})" >&2
    dart pub global activate zuraffa_ci "$CI_VERSION"
fi

cd "$ROOT_DIR"
exec dart pub global run zuraffa_ci:local_ci --repo "$ROOT_DIR" "$@"
