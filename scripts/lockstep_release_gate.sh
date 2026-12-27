#!/usr/bin/env bash
#
# lockstep_release_gate.sh — ZFA-008 (arrrrny/zuraffa#2332): the lockstep
# release of the `8.0.0-dev.N` line, as one runnable command.
#
# `zuraffa` is the emitted Layer 3 facade: `zuraffa_codegen` writes
# `lib/`, `test/smoke_test.dart` and `pubspec.yaml` from `zuraffa_core`, and
# `zfa self-host verify --strict` byte-locks the result. So a release is not a
# version bump — it is the whole line moving together, driven by the codegen
# release, and the four gates below are what has to hold when it does. They
# existed only as prose and as inline CI YAML; this script is their single
# entry point (the "release gate is not shipped" gap recorded in AGENTS.md,
# issue #2169).
#
# The gates, in the order a release pays them:
#
#   parity    every package of the line — zuraffa, zuraffa_core,
#             zuraffa_codegen, zuraffa_flutter, zuraffa_ui, zuraffa_agent,
#             zuraffa_browser_core (served by pub.zuzu.dev) and the federated
#             zuraffa_ui_testing (published from the zuraffa_ui repository) —
#             serves the SAME version on its registry AND carries tag
#             v<version>. A partial
#             line is the exact failure mode this gate exists for: a consumer
#             that resolves `zuraffa: ^8.0.0-dev.N` against a core still on
#             dev.N-1. The draft zuraffa_browser_agent stop is declared in the
#             manifest but not graded until it publishes.
#   verify    `zfa self-host emit` + `verify --strict` are byte-identical: the
#             committed facade IS what the released codegen emits from the
#             resolved core. Mirrors the CI job step for step.
#   mutation  `scripts/mutation_gate.sh` — 100 % kill on the emitted lib/
#             (a release carries no survivor), exempt when no lib/ file moved.
#   consumer  a clean consumer resolving `zuraffa: ^<version>` drags NONE of
#             analyzer / code_builder / dart_style / vm_service / args. Those
#             five are the generated-code toolchain; a runtime facade that
#             pulls them turns every consumer's resolve into a compiler
#             install. This is the gate no other script owned.
#   publish   `dart pub publish --dry-run` exits 0 (warnings are surfaced, not
#             hidden).
#
# Usage:
#   scripts/lockstep_release_gate.sh [--version <v>] [--gate <name>]...
#                                    [--tag] [--parity-from <file>]
#                                    [--deps-from <file>]
#
#   --version <v>      the line being released (default: this pubspec's
#                      `version:`, which the emitter writes)
#   --gate <name>      run one gate: parity | verify | mutation | consumer |
#                      publish. Repeatable. Default: all of them.
#   --tag              after the whole line passes, create and push this
#                      repo's v<version> tag when it is missing. Requires
#                      every gate (no --gate subset). Never tags the other
#                      three repos: each owns its own release flow.
#   --parity-from <f>  read parity rows (`<package> <version> <tag>`) from <f>
#                      instead of pub.dev + git ls-remote. The hermetic seam
#                      `test/release/lockstep_release_gate_test.dart` drives.
#   --deps-from <f>    read `dart pub deps --style=list` output from <f>
#                      instead of resolving a scratch consumer. Same seam.
#
# Exit codes: 0 every gate passed; 1 a gate failed; 2 a usage error.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# The five packages that leave the generated-code toolchain behind if the
# facade leaks them into a consumer's resolve (issue #2332).
FORBIDDEN_DEPS=(analyzer code_builder dart_style vm_service args)

# The eight packages that move together on the 8.0.0-dev.N line: every
# PUBLISHED stop of release-train.json, plus zuraffa_ui_testing (issue #2555) —
# a federated package published from the zuraffa_ui repository
# (`packages/zuraffa_ui_testing`) that the line's acceptance names. Grading
# only the seven stops let the gate report the line aligned while a package the
# line names lagged. zuraffa_browser_agent is declared in the manifest as a
# draft and joins this list when it publishes.
LINE_PACKAGES=(zuraffa zuraffa_core zuraffa_codegen zuraffa_flutter
  zuraffa_ui zuraffa_agent zuraffa_browser_core zuraffa_ui_testing)

# The repository that carries a package's tag namespace, when it is not the
# package's own repository. zuraffa_ui_testing is federated: it has no
# repository of its own, so its tags are cut in zuraffa_ui's namespace
# alongside zuraffa_ui's.
owning_repo_for() {
  case "$1" in
    zuraffa_ui_testing) printf 'zuraffa_ui\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# The registry each package of the line publishes to. zuraffa_browser_core is
# served by the fleet registry (pub.zuzu.dev); the rest by pub.dev. Mirrors the
# per-stop `pub_api` in release-train.json. The draft zuraffa_browser_agent
# stop maps here too, so it grades on the right registry once it publishes.
registry_for() {
  case "$1" in
    zuraffa_browser_core|zuraffa_browser_agent)
      printf 'https://pub.zuzu.dev/api/packages\n' ;;
    *) printf 'https://pub.dev/api/packages\n' ;;
  esac
}

ALL_GATES=(parity verify mutation consumer publish)
SELF_HOST_GATE_PACKAGE="zuraffa_codegen"

TARGET_VERSION=""
GATES=()
WANT_TAG=0
PARITY_FROM=""
DEPS_FROM=""

usage() {
  sed -n '/^# Usage:/,/^#   --deps-from/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
}

die_usage() {
  echo "lockstep_release_gate: $1" >&2
  usage
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      [ $# -ge 2 ] || die_usage "--version needs a value"
      TARGET_VERSION="$2"; shift 2 ;;
    --gate)
      [ $# -ge 2 ] || die_usage "--gate needs a value"
      case "$2" in
        parity|verify|mutation|consumer|publish) GATES+=("$2") ;;
        *) die_usage "unknown gate: $2 (expected one of: ${ALL_GATES[*]})" ;;
      esac
      shift 2 ;;
    --tag) WANT_TAG=1; shift ;;
    --parity-from)
      [ $# -ge 2 ] || die_usage "--parity-from needs a value"
      PARITY_FROM="$2"; shift 2 ;;
    --deps-from)
      [ $# -ge 2 ] || die_usage "--deps-from needs a value"
      DEPS_FROM="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die_usage "unknown argument: $1" ;;
  esac
done

[ -n "$PARITY_FROM" ] && [ ! -f "$PARITY_FROM" ] && die_usage "no such file: $PARITY_FROM"
[ -n "$DEPS_FROM" ] && [ ! -f "$DEPS_FROM" ] && die_usage "no such file: $DEPS_FROM"

if [ -z "$TARGET_VERSION" ]; then
  TARGET_VERSION="$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | head -n1 | sed 's/[[:space:]]*$//')"
fi
[ -n "$TARGET_VERSION" ] || die_usage "no --version given and none in $ROOT/pubspec.yaml"

[ ${#GATES[@]} -eq 0 ] && GATES=("${ALL_GATES[@]}")

# A tag is the release action and it is not cheap to undo, so it only runs
# once the WHOLE line has been gated. `--gate` narrows the set, so refuse
# --tag with a subset instead of pushing v<version> on the strength of one gate.
if [ "$WANT_TAG" -eq 1 ]; then
  for gate in "${ALL_GATES[@]}"; do
    case " ${GATES[*]} " in
      *" $gate "*) ;;
      *) die_usage "--tag needs the whole line gated: $gate did not run (drop --gate to run all of: ${ALL_GATES[*]})" ;;
    esac
  done
fi

# --- helpers ---------------------------------------------------------------

# The newest `<prefix>`-line version a package serves on its registry. Empty
# when the registry has no such version (or the network is unreachable —
# reported, never silently read as "aligned").
published_line_version() {
  local package="$1" prefix="$2" api
  api="$(registry_for "$package")"
  curl -fsS "$api/$package" 2>/dev/null \
    | python3 -c '
import json, sys
prefix = sys.argv[1]
data = json.load(sys.stdin)
versions = [v["version"] for v in data.get("versions", []) if v["version"].startswith(prefix)]
print(versions[-1] if versions else "")
' "$prefix" 2>/dev/null || true
}

# This repo's tag for <package> at <version>: the tag itself when it exists,
# else the newest tag on the same line (so a violation names what IS there).
# The tag is read from the package's owning repository: a federated package
# (zuraffa_ui_testing) has none of its own.
repo_tag_for_version() {
  local package="$1" version="$2" line="$3" repo tags
  repo="$(owning_repo_for "$package")"
  tags="$(git ls-remote --tags --refs "https://github.com/arrrrny/$repo.git" 2>/dev/null \
    | sed 's:.*refs/tags/::' || true)"
  if printf '%s\n' "$tags" | grep -qx "v$version"; then
    printf 'v%s\n' "$version"
    return
  fi
  printf '%s\n' "$tags" | grep -E "^v${line//./\\.}\\." | sort -V | tail -n1 || true
}

# `<package> <version> <tag>` for every package of the line — from the fixture
# when one is given, otherwise from each package's registry and the line
# repos' tag namespaces.
parity_rows() {
  if [ -n "$PARITY_FROM" ]; then
    cat "$PARITY_FROM"
    return
  fi
  local line="${TARGET_VERSION%.*}" package version tag
  for package in "${LINE_PACKAGES[@]}"; do
    version="$(published_line_version "$package" "$line.")"
    tag="$(repo_tag_for_version "$package" "$TARGET_VERSION" "$line")"
    printf '%s %s %s\n' "$package" "$version" "${tag:-none}"
  done
}

# The exact-dependency-name match: `analyzer` must hit `- analyzer 14.7.0` and
# never `analyzer_plugin_shim`, so the name is compared as awk's second field.
deps_contains() {
  awk -v want="$1" '$1 == "-" && $2 == want { found = 1 } END { exit found ? 0 : 1 }' "$2"
}

# --- gates -----------------------------------------------------------------

gate_parity() {
  local package version tag failures=0 graded=0
  echo "== parity: every package of the $TARGET_VERSION line =="
  # A --parity-from fixture replaces the live rows, so it must carry one row
  # for every package of the line: a partial fixture would otherwise report the
  # line aligned while grading only the packages it happens to list.
  if [ -n "$PARITY_FROM" ]; then
    local rows="" missing="" want
    rows="$(parity_rows)"
    for want in "${LINE_PACKAGES[@]}"; do
      awk -v want="$want" '$1 == want { found = 1 } END { exit found ? 0 : 1 }' <<<"$rows" \
        || missing="$missing $want"
    done
    if [ -n "$missing" ]; then
      echo "lockstep parity: FAIL (fixture omits:$missing)" >&2
      return 1
    fi
  fi
  # `|| [ -n "$package" ]`: a row list whose last line carries no trailing
  # newline is still a row — dropping it would grade three of four packages and
  # report the line aligned (found by this gate's own suite).
  while read -r package version tag || [ -n "$package" ]; do
    [ -n "$package" ] || continue
    graded=$((graded + 1))
    if [ "$version" != "$TARGET_VERSION" ]; then
      echo "  ✗ $package ${version:-<not published>} — expected $TARGET_VERSION" >&2
      failures=$((failures + 1))
    elif [ "$tag" != "v$TARGET_VERSION" ]; then
      echo "  ✗ $package tag $tag — expected v$TARGET_VERSION" >&2
      failures=$((failures + 1))
    else
      echo "  ✓ $package $version $tag"
    fi
  done < <(parity_rows)

  # Zero graded rows is not an aligned line: `failures` only counts rows, so an
  # empty row list would otherwise fall straight through to OK.
  if [ "$failures" -gt 0 ] || [ "$graded" -eq 0 ]; then
    echo "lockstep parity: FAIL ($failures of $graded package(s) off the $TARGET_VERSION line)" >&2
    return 1
  fi
  # The count is the rows actually graded, never the constant (issue #2332's
  # own suite asserts an empty list fails).
  echo "lockstep parity: OK ($graded packages at $TARGET_VERSION, tagged v$TARGET_VERSION)"
}

# The scratch consumer's resolve graph: `dart pub get` against the released
# facade, then the dependency listing the forbidden-name check reads.
consumer_deps_listing() {
  if [ -n "$DEPS_FROM" ]; then
    cat "$DEPS_FROM"
    return
  fi
  local scratch code
  scratch="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '$scratch'" RETURN
  cat > "$scratch/pubspec.yaml" <<EOF
name: zuraffa_clean_consumer
description: The clean-consumer resolve gate of the lockstep release.
publish_to: none
environment:
  sdk: ^3.11.0
dependencies:
  zuraffa: ^$TARGET_VERSION
EOF
  ( cd "$scratch" && dart pub get --no-precompile >/dev/null 2>&1 ) || {
    echo "clean-consumer: FAIL — a consumer cannot resolve zuraffa ^$TARGET_VERSION" >&2
    return 1
  }
  ( cd "$scratch" && dart pub deps --style=list 2>/dev/null )
}

gate_consumer() {
  local listing leaked=0 name
  echo "== consumer: a clean app resolving zuraffa ^$TARGET_VERSION =="
  listing="$(consumer_deps_listing)" || return 1
  for name in "${FORBIDDEN_DEPS[@]}"; do
    if deps_contains "$name" <(printf '%s\n' "$listing"); then
      echo "  ✗ $name — present" >&2
      leaked=$((leaked + 1))
    else
      echo "  ✓ $name — absent"
    fi
  done
  if [ "$leaked" -gt 0 ]; then
    echo "clean-consumer: FAIL ($leaked forbidden package(s): ${FORBIDDEN_DEPS[*]})" >&2
    return 1
  fi
  echo "clean-consumer: OK (0 forbidden of ${FORBIDDEN_DEPS[*]})"
}

gate_verify() {
  echo "== verify: the committed facade is byte-identical to the emit =="
  local core_version core_barrel scratch codegen_version
  core_version="$(awk '/^  zuraffa_core:/{found=1} found&&/version:/{gsub(/"/,"",$2); print $2; exit}' "$ROOT/pubspec.lock")"
  [ -n "$core_version" ] || { echo "self-host verify: FAIL — no zuraffa_core in pubspec.lock" >&2; return 1; }
  core_barrel="${PUB_CACHE:-$HOME/.pub-cache}/hosted/pub.dev/zuraffa_core-$core_version/lib/zuraffa_core.dart"
  [ -f "$core_barrel" ] || { echo "self-host verify: FAIL — no core barrel at $core_barrel (run dart pub get)" >&2; return 1; }

  # Activate the resolver's PIN, not whatever happens to be globally active:
  # the emitter that verifies the facade must be the one the facade was built
  # with (tool/zfa_self_host_gate/pubspec.yaml).
  # Resolve the emitter the way the gate and CI do: from the self-host gate
  # package's own package_config, which honors the pin in
  # tool/zfa_self_host_gate/pubspec.yaml whether it is a version OR a git ref
  # (the facade is git-pinned to the facade-emitter fix branch until dev.68
  # publishes). A scalar-version-only read cannot consume the git pin and
  # reported "no zuraffa_codegen pin" (#2613 finding).
  scratch="$(mktemp -d)"
  if ! ( cd "$ROOT/tool/zfa_self_host_gate" && dart pub get ); then
    echo "self-host verify: FAIL — cannot resolve the self-host gate" >&2
    rm -rf "$scratch"; return 1
  fi
  local gate_pc="$ROOT/tool/zfa_self_host_gate/.dart_tool/package_config.json"
  local zfa_script
  zfa_script="$(python3 -c 'import json,urllib.parse;pc=json.load(open("'"$gate_pc"'"));r=[p for p in pc["packages"] if p["name"]=="zuraffa_codegen"][0]["rootUri"];print(urllib.parse.urlparse(r).path+"/bin/zfa.dart")')" || {
    echo "self-host verify: FAIL — zuraffa_codegen not in the gate package_config" >&2
    rm -rf "$scratch"; return 1
  }
  ( cd "$ROOT" && dart run --packages="$gate_pc" "$zfa_script" self-host emit \
      --zuraffa . --zuraffa-flutter "$scratch/zuraffa_flutter" \
      --core-barrel "$core_barrel" ) || {
    echo "self-host emit: FAIL (the emitter could not run against core $core_version)" >&2
    rm -rf "$scratch"; return 1
  }
  if ! ( cd "$ROOT" && dart run --packages="$gate_pc" "$zfa_script" self-host verify --strict \
      --zuraffa . --zuraffa-flutter "$scratch/zuraffa_flutter" \
      --core-barrel "$core_barrel" ); then
    rm -rf "$scratch"; return 1
  fi
  rm -rf "$scratch"
}

gate_mutation() {
  echo "== mutation: 100 % kill on the emitted lib/ =="
  ( cd "$ROOT" && bash scripts/mutation_gate.sh )
}

gate_publish() {
  echo "== publish: dart pub publish --dry-run =="
  local out code warnings
  # pub answers a validation warning with a NON-zero exit (65), so the exit
  # status is the gate — a "dry-run clean" that only eyeballs the text reads a
  # rejected archive as clean.
  if out="$(cd "$ROOT" && dart pub publish --dry-run 2>&1)"; then code=0; else code=$?; fi
  warnings="$(printf '%s\n' "$out" | sed -n 's/^Package has \([0-9]\{1,\}\) warning.*/\1/p' | head -n1)"
  printf '%s\n' "$out" \
    | grep -E '^(Package validation found|\* |  [^ ]|Package has|Total compressed)' \
    | sed 's/^/  /'
  if [ "$code" -ne 0 ]; then
    echo "publish --dry-run: FAIL (exit $code, ${warnings:-0} warning(s))" >&2
    return 1
  fi
  echo "publish --dry-run: OK (exit 0, ${warnings:-0} warning(s))"
}

cut_tag() {
  if git -C "$ROOT" rev-parse -q --verify "refs/tags/v$TARGET_VERSION" >/dev/null; then
    echo "tag: v$TARGET_VERSION already present"
    return 0
  fi
  git -C "$ROOT" tag -a "v$TARGET_VERSION" -m "Release $TARGET_VERSION"
  git -C "$ROOT" push origin "v$TARGET_VERSION"
  echo "tag: v$TARGET_VERSION created and pushed"
}

# --- run -------------------------------------------------------------------

failed=()
parity_passed=0
for gate in "${GATES[@]}"; do
  if "gate_$gate"; then
    [ "$gate" = parity ] && parity_passed=1
  else
    failed+=("$gate")
  fi
  echo
done

if [ "$WANT_TAG" -eq 1 ]; then
  if [ "$parity_passed" -eq 1 ] && [ ${#failed[@]} -eq 0 ]; then
    cut_tag
  else
    echo "tag: skipped — the line is not green (${failed[*]:-parity not run})" >&2
  fi
fi

if [ ${#failed[@]} -gt 0 ]; then
  echo "lockstep release gate: FAIL (${failed[*]})" >&2
  exit 1
fi
echo "lockstep release gate: PASS — $TARGET_VERSION is cuttable in lockstep"
