#!/usr/bin/env bash
#
# release_train.sh — the single lockstep release train of the framework
# repositories (arrrrny/zuraffa#2460):
#
#   zuraffa_core -> zuraffa_codegen -> zuraffa -> zuraffa_flutter
#     -> zuraffa_ui -> zuraffa_agent -> zuraffa_browser_core
#     -> zuraffa_browser_agent
#
# The train is DATA, not code: release-train.json declares the stops, their
# topological order, the checkout each one lives in, and the release command
# each repository owns today. This script is the one sequencer over that
# manifest, so a repository migrating to a new mechanism (a sip task, a
# hooksman hook, a workflow) changes ONE manifest line instead of a bespoke
# script per repository. A stop may also carry `pub_api` when its package is
# served by another registry (zuraffa_browser_core and zuraffa_browser_agent
# are on pub.zuzu.dev); the handoff wait then polls that registry instead of
# --pub-api.
#
# Per stop it enforces the two properties the line is defined by:
#   1. LOCKSTEP  every checkout's `pubspec.yaml` version equals the train's
#                version before that stop releases (a partial line is the
#                failure mode the train exists to prevent), and
#   2. HANDOFF   after a stop releases, the package at that version is live on
#                pub.dev before the next stop resolves it (skip with
#                --no-wait; the poll is the hermetic seam --pub-api reads).
#
# Usage:
#   scripts/release_train.sh [--version <v>] [--manifest <file>]
#                            [--dev-root <dir>] [--environment <env>]
#                            [--from <repo>] [--stop-after <repo>]
#                            [--only <repo>]... [--dry-run] [--skip-manual]
#                            [--no-wait] [--wait-seconds <n>]
#                            [--poll-seconds <n>] [--pub-api <url>]
#                            [--no-version-check]
#
#   --version <v>       the line being released (default: this checkout's
#                       pubspec version)
#   --manifest <file>   the train manifest (default: release-train.json at
#                       this checkout's root)
#   --dev-root <dir>    where the sibling checkouts live; ${DEV_ROOT} in the
#                       manifest expands to it (default $DEV_ROOT,
#                       $ZURAFFA_DEV_ROOT, then ~/Developer)
#   --environment <e>   ${ENVIRONMENT} for stops that publish per environment
#                       (default staging: zuraffa_codegen's release.sh treats
#                       staging as the production dry-run)
#   --from <repo>       start at this stop
#   --stop-after <repo> end at this stop
#   --only <repo>       run just this stop; repeatable (also accepts a
#                       comma-separated list)
#   --dry-run           print every command; execute none
#   --skip-manual       record a stop with no release command and continue;
#                       without it a manual stop halts the train. A recorded
#                       manual stop also skips the final gate, so the run
#                       reports INCOMPLETE instead of PASS
#   --no-wait           do not wait for pub.dev after a released stop
#   --wait-seconds <n>  handoff timeout per stop (default 600)
#   --poll-seconds <n>  handoff poll interval (default 10)
#   --pub-api <url>     package metadata base for stops without their own
#                       `pub_api` (default https://pub.dev/api/packages;
#                       tests point it at a file:// fixture)
#   --no-version-check  do not require every checkout at --version
#
# Exit codes: 0 the train passed; 1 a stop failed; 2 usage or manifest error.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

DEV_ROOT="${DEV_ROOT:-${ZURAFFA_DEV_ROOT:-$HOME/Developer}}"
MANIFEST="$ROOT/release-train.json"
VERSION=""
ENVIRONMENT="${ENVIRONMENT:-staging}"
FROM=""
STOP_AFTER=""
ONLY=()
# A scalar, not `${ONLY[@]+set}`: an empty array expands to ZERO words, so
# `[ "${ONLY[@]+set}" = set ]` became `[ = set ]` and bash printed
# `[: =: unary operator expected` once per stop on every run without
# `--only`. The flag is also bash-3.2-safe, where ONLY=() stays unset
# (issue #2500).
ONLY_SEEN=0
DRY_RUN=0
SKIP_MANUAL=0
NO_WAIT=0
WAIT_SECONDS=600
POLL_SECONDS="${POLL_SECONDS:-10}"
PUB_API="https://pub.dev/api/packages"
CHECK_VERSION=1

usage() {
  sed -n '/^# Usage:/,/^# Exit codes:/p' "${BASH_SOURCE[0]}" \
    | sed 's/^# \{0,1\}//' | sed '$d' >&2
}

die_usage() {
  echo "release_train: $1" >&2
  usage
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version)         [ $# -ge 2 ] || die_usage "--version needs a value"; VERSION="$2"; shift 2 ;;
    --manifest)        [ $# -ge 2 ] || die_usage "--manifest needs a value"; MANIFEST="$2"; shift 2 ;;
    --dev-root)        [ $# -ge 2 ] || die_usage "--dev-root needs a value"; DEV_ROOT="$2"; shift 2 ;;
    --environment)     [ $# -ge 2 ] || die_usage "--environment needs a value"; ENVIRONMENT="$2"; shift 2 ;;
    --from)            [ $# -ge 2 ] || die_usage "--from needs a value"; FROM="$2"; shift 2 ;;
    --stop-after)      [ $# -ge 2 ] || die_usage "--stop-after needs a value"; STOP_AFTER="$2"; shift 2 ;;
    --only)
      [ $# -ge 2 ] || die_usage "--only needs a value"
      IFS=',' read -r -a only_parts <<< "$2"
      for part in "${only_parts[@]}"; do
        [ -n "$part" ] && ONLY+=("$part")
      done
      ONLY_SEEN=1
      shift 2 ;;
    --dry-run)         DRY_RUN=1; shift ;;
    --skip-manual)     SKIP_MANUAL=1; shift ;;
    --no-wait)         NO_WAIT=1; shift ;;
    --wait-seconds)    [ $# -ge 2 ] || die_usage "--wait-seconds needs a value"; WAIT_SECONDS="$2"; shift 2 ;;
    --poll-seconds)    [ $# -ge 2 ] || die_usage "--poll-seconds needs a value"; POLL_SECONDS="$2"; shift 2 ;;
    --pub-api)         [ $# -ge 2 ] || die_usage "--pub-api needs a value"; PUB_API="${2%/}"; shift 2 ;;
    --no-version-check) CHECK_VERSION=0; shift ;;
    -h|--help)         usage; exit 0 ;;
    *) die_usage "unknown argument: $1" ;;
  esac
done

# Resolve a relative DEV_ROOT against the caller's working directory now, so
# the manifest expansion (the stops and the final gate) and the gate's own
# `cd "$ROOT"` agree: a relative --dev-root would otherwise make the fleet
# check look in a different directory than the one just released (finding on
# #2702). Already-absolute paths are preserved.
case "$DEV_ROOT" in
  /*) ;;
  *) DEV_ROOT="$(pwd -P)/${DEV_ROOT#./}" ;;
esac

[ -f "$MANIFEST" ] || die_usage "no such manifest: $MANIFEST"

if [ -z "$VERSION" ]; then
  VERSION="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | head -n1 | tr -d '[:space:]')"
fi
[ -n "$VERSION" ] || die_usage "no --version given and none in $ROOT/pubspec.yaml"

# --- manifest --------------------------------------------------------------
# One NUL-terminated field per line keeps an empty release/manual field from
# collapsing (a tab-separated read drops trailing empties): repo, package,
# dir, release, manual, pub_api.

STOPS_FILE="$(mktemp)"
GATE_FILE="$(mktemp)"
trap 'rm -f "$STOPS_FILE" "$GATE_FILE"' EXIT

python3 - "$MANIFEST" "$DEV_ROOT" "$VERSION" "$ENVIRONMENT" "$GATE_FILE" > "$STOPS_FILE" <<'PY' || exit 2
import json
import sys

manifest, dev_root, version, environment, gate_path = sys.argv[1:6]
try:
    with open(manifest, encoding="utf-8") as handle:
        data = json.load(handle)
except (OSError, ValueError) as error:
    raise SystemExit(f"release_train: cannot read manifest {manifest}: {error}")

stops = data.get("stops")
if not isinstance(stops, list) or not stops:
    raise SystemExit("release_train: manifest has no stops")

subs = {
    "${DEV_ROOT}": dev_root,
    "${VERSION}": version,
    "${ENVIRONMENT}": environment,
}


def expand(value):
    if value is None:
        return ""
    for key, replacement in subs.items():
        value = value.replace(key, replacement)
    return value


seen = set()
out = sys.stdout.buffer
for stop in stops:
    if not isinstance(stop, dict):
        raise SystemExit("release_train: every stop must be an object")
    repo = stop.get("repo")
    package = stop.get("package")
    directory = expand(stop.get("dir"))
    release = expand(stop.get("release"))
    manual = expand(stop.get("manual"))
    pub_api = expand(stop.get("pub_api"))
    # Optional secondary registry (arrrrny/zuraffa#2607): a stop that also
    # ships to a mirror publishes to it after the primary registry is live and
    # waits there. Absent for the pub.dev-only stops, so their behavior is
    # unchanged.
    mirror_publish = expand(stop.get("mirror_publish"))
    mirror_api = expand(stop.get("mirror_api"))
    if not repo or not package or not directory:
        raise SystemExit(f"release_train: stop {stop!r} needs repo, package and dir")
    if repo in seen:
        raise SystemExit(f"release_train: duplicate stop: {repo}")
    seen.add(repo)
    for field in (
        repo, package, directory, release, manual, pub_api,
        mirror_publish, mirror_api,
    ):
        if "\0" in field or "\n" in field:
            raise SystemExit("release_train: stop fields cannot contain NUL or newline")
        out.write(field.encode() + b"\0")

# The whole-line gate runs after the last stop (never mid-line, where the
# later packages are not published yet).
with open(gate_path, "w", encoding="utf-8") as handle:
    handle.write(expand(data.get("final")))
PY

FINAL_GATE="$(cat "$GATE_FILE")"

REPOS=(); PACKAGES=(); DIRS=(); RELEASES=(); MANUALS=(); PUB_APIS=()
MIRROR_PUBLISHES=(); MIRROR_APIS=()
while IFS= read -r -d '' repo \
  && IFS= read -r -d '' package \
  && IFS= read -r -d '' dir \
  && IFS= read -r -d '' release \
  && IFS= read -r -d '' manual_field \
  && IFS= read -r -d '' pub_api_field \
  && IFS= read -r -d '' mirror_publish_field \
  && IFS= read -r -d '' mirror_api_field; do
  REPOS+=("$repo"); PACKAGES+=("$package"); DIRS+=("$dir")
  RELEASES+=("$release"); MANUALS+=("$manual_field")
  PUB_APIS+=("$pub_api_field")
  MIRROR_PUBLISHES+=("$mirror_publish_field"); MIRROR_APIS+=("$mirror_api_field")
done < "$STOPS_FILE"

index_of() {
  local want="$1" i
  for i in "${!REPOS[@]}"; do
    [ "${REPOS[$i]}" = "$want" ] && { echo "$i"; return 0; }
  done
  return 1
}

# Every empty-array expansion below is arm-guarded (`${ONLY[@]+"${ONLY[@]}"}`).
# macOS ships bash 3.2, where `ONLY=()` leaves the name UNSET, so `set -u`
# rejects `"${ONLY[@]}"` outright — the script died on its first `--only` loop
# with `ONLY[@]: unbound variable` and the whole train exited 0 having done
# nothing. bash 4.4+ made an empty assignment count as set, which is why this
# only ever failed on a macOS host.
for name in ${ONLY[@]+"${ONLY[@]}"}; do
  index_of "$name" >/dev/null || die_usage "--only: unknown stop: $name (manifest: ${REPOS[*]})"
done
[ -n "$FROM" ] && { index_of "$FROM" >/dev/null || die_usage "--from: unknown stop: $FROM"; }
[ -n "$STOP_AFTER" ] && { index_of "$STOP_AFTER" >/dev/null || die_usage "--stop-after: unknown stop: $STOP_AFTER"; }

START=0
END=$((${#REPOS[@]} - 1))
[ -n "$FROM" ] && START="$(index_of "$FROM")"
[ -n "$STOP_AFTER" ] && END="$(index_of "$STOP_AFTER")"
[ "$START" -le "$END" ] || die_usage "--from $FROM is after --stop-after $STOP_AFTER"

SELECTED=()
for ((i = START; i <= END; i++)); do
  if [ "$ONLY_SEEN" = 1 ]; then
    match=0
    for name in ${ONLY[@]+"${ONLY[@]}"}; do [ "${REPOS[$i]}" = "$name" ] && match=1; done
    [ "$match" -eq 1 ] || continue
  fi
  SELECTED+=("$i")
done
[ "${SELECTED[@]+set}" = set ] || die_usage "no stop selected"

# --- handoff ---------------------------------------------------------------

wait_for_publish() {
  local package="$1" version="$2" api="$3" deadline=$((SECONDS + WAIT_SECONDS))
  local remaining sleep_for
  while :; do
    remaining=$((deadline - SECONDS))
    if [ "$remaining" -le 0 ]; then
      echo "release_train: FAIL — $package $version did not appear on $api within ${WAIT_SECONDS}s" >&2
      return 1
    fi
    # Bound each request and each sleep by what is left, so a server that
    # accepts the connection and stalls cannot outlast the handoff timeout.
    if curl -fsS --max-time "$remaining" "$api/$package" 2>/dev/null \
      | python3 -c '
import json, sys
version = sys.argv[1]
# A 404 (the normal state while a publish propagates) writes nothing to
# stdout; that is a quiet retry, not a traceback.
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
sys.exit(0 if any(v.get("version") == version for v in data.get("versions", [])) else 1)
' "$version"; then
      return 0
    fi
    remaining=$((deadline - SECONDS))
    [ "$remaining" -gt 0 ] || continue
    sleep_for=$(( remaining < POLL_SECONDS ? remaining : POLL_SECONDS ))
    sleep "$sleep_for"
  done
}

# --- run -------------------------------------------------------------------

echo "release train: $VERSION (${#SELECTED[@]} of ${#REPOS[@]} stops, environment $ENVIRONMENT)"
released=0
manual=0
position=0
for i in "${SELECTED[@]}"; do
  position=$((position + 1))
  repo="${REPOS[$i]}"; package="${PACKAGES[$i]}"; dir="${DIRS[$i]}"
  release="${RELEASES[$i]}"; manual_note="${MANUALS[$i]}"
  echo "--- $position/${#SELECTED[@]} $repo ($package) at $VERSION"

  # A dry run is the one mode that needs neither the sibling checkouts nor a
  # halt: it prints every stop's command (or its manual note) and executes
  # none. It still COUNTS the manual stops, so the final-gate decision it
  # prints is the one a real run would take.
  if [ "$DRY_RUN" -eq 1 ]; then
    [ -n "$release" ] || manual=$((manual + 1))
    echo "    would run: ${release:-manual: ${manual_note:-no release command declared}}"
    if [ -n "${MIRROR_PUBLISHES[$i]:-}" ]; then
      echo "    would run (mirror): ${MIRROR_PUBLISHES[$i]}"
    fi
    continue
  fi

  if [ ! -d "$dir" ]; then
    echo "release_train: FAIL — missing checkout: $dir (clone $repo or set --dev-root)" >&2
    exit 1
  fi

  # A planning-only stop (manual, no pubspec.yaml yet) is not a release: there
  # is no version to compare, and the manual handling below is its whole
  # contract. A stop WITH a release command still requires the pubspec.
  if [ "$CHECK_VERSION" -eq 1 ] && { [ -n "$release" ] || [ -f "$dir/pubspec.yaml" ]; }; then
    have="$(sed -n 's/^version:[[:space:]]*//p' "$dir/pubspec.yaml" 2>/dev/null | head -n1 | tr -d '[:space:]' || true)"
    if [ -z "$have" ]; then
      echo "release_train: FAIL — no version in $dir/pubspec.yaml (pass --no-version-check)" >&2
      exit 1
    fi
    if [ "$have" != "$VERSION" ]; then
      echo "release_train: FAIL — $repo is at $have, the train is at $VERSION (align the line first)" >&2
      exit 1
    fi
  fi

  if [ -z "$release" ]; then
    echo "    manual: ${manual_note:-no release command declared}"
    if [ "$SKIP_MANUAL" -eq 1 ]; then
      manual=$((manual + 1))
      continue
    fi
    echo "release_train: STOPPED at $repo (manual stop; pass --skip-manual to record it and continue)" >&2
    exit 1
  fi

  echo "    run: $release"
  ( cd "$dir" && bash -c "$release" ) \
    || { echo "release_train: FAIL — $repo release command exited non-zero" >&2; exit 1; }
  released=$((released + 1))

  if [ "$NO_WAIT" -eq 0 ]; then
    stop_api="${PUB_APIS[$i]:-$PUB_API}"
    # A manifest pub_api is operator-written; normalize it like --pub-api
    # (${2%/}) so a trailing slash cannot produce `.../api/packages//<pkg>`.
    stop_api="${stop_api%/}"
    echo "    waiting for $package $VERSION on $stop_api"
    wait_for_publish "$package" "$VERSION" "$stop_api" || exit 1
    echo "    published: $package $VERSION is live"
  fi

  # Secondary registry mirror (arrrrny/zuraffa#2607): after the primary
  # registry is live, publish the stop to its mirror and wait there. The
  # pub.dev-only stops leave both fields empty, so their behavior is
  # unchanged. The mirror publish runs even under --no-wait (it is a publish,
  # not a wait); only the mirror poll is skipped under --no-wait.
  if [ -n "${MIRROR_PUBLISHES[$i]:-}" ]; then
    echo "    mirror: $package $VERSION via ${MIRROR_APIS[$i]:-the configured mirror}"
    ( cd "$dir" && bash -c "${MIRROR_PUBLISHES[$i]}" ) \
      || { echo "release_train: FAIL — $repo mirror publish exited non-zero" >&2; exit 1; }
    if [ "$NO_WAIT" -eq 0 ] && [ -n "${MIRROR_APIS[$i]:-}" ]; then
      wait_for_publish "$package" "$VERSION" "${MIRROR_APIS[$i]%/}" || exit 1
      echo "    published (mirror): $package $VERSION is live"
    fi
  fi
done

# The whole-line gate, after every selected stop was handled: parity only
# holds once the line is fully published, so it never runs mid-line. A
# recorded manual stop is a package this train did NOT publish, so the line is
# not certified: the gate is skipped and the run reports INCOMPLETE instead of
# PASS (a PASS beside a skipped gate is a false green).
gate_declined=0
if [ -n "$FINAL_GATE" ] \
  && [ "${SELECTED[${#SELECTED[@]}-1]}" -eq "$(( ${#REPOS[@]} - 1 ))" ]; then
  if [ "$manual" -gt 0 ]; then
    gate_declined=1
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "--- final gate: would skip ($manual manual stop(s) recorded)"
    else
      echo "--- final gate: skipped ($manual manual stop(s) recorded; the line is not certified)"
    fi
  else
    # The final gate is the fleet certification: hand it the line's stops as
    # the required checkouts, so `update_fleet.sh --check` fails instead of
    # skipping one that is missing (finding on #2702).
    _required_repos=""
    for _i in "${SELECTED[@]}"; do
      if [ -n "$_required_repos" ]; then _required_repos+=","; fi
      _required_repos+="${REPOS[$_i]}"
    done
    export ZURAFFA_FLEET_REQUIRED="$_required_repos"
    echo "--- final gate"
    if [ "$DRY_RUN" -eq 1 ]; then
      echo "    would run: $FINAL_GATE"
    else
      echo "    run: $FINAL_GATE"
      ( cd "$ROOT" && bash -c "$FINAL_GATE" ) \
        || { echo "release_train: FAIL — final gate exited non-zero" >&2; exit 1; }
    fi
  fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo "release train: DRY RUN ($position stops at $VERSION, nothing executed)"
elif [ "$gate_declined" -eq 1 ]; then
  echo "release train: INCOMPLETE ($position stops at $VERSION: $released released, $manual recorded manual; final gate not run)"
else
  echo "release train: PASS ($position stops at $VERSION: $released released, $manual recorded manual)"
fi
