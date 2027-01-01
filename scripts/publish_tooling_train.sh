#!/usr/bin/env bash
# publish_tooling_train.sh — publish the fleet tooling chain in dependency
# order with resolvability gates, then refresh the consumers onto the
# just-published versions and prove they resolve.
#
# Why this script exists: the tooling packages dev-depend on each other, so a
# constraint bump in a consumer only resolves after the upstream publish is
# LIVE on the registry. Published independently, the chain strands stale pins
# (zorphy held zuraffa_ci at an exact 1.5.8 while 1.5.15 sat prepared and
# unpublished; zuraffa_ci itself pinned zuraffa_mutation_test ^2.0.11 and
# zuraffa_mutation_gate ^0.20.2). The order below is forced by resolution,
# not preference:
#
#   1. ci             zuraffa_ci               nothing upstream; its own dev
#                                              pins stay on already-live versions
#   2. mutation-test  zuraffa_mutation_test    dev-dep zuraffa_ci ^<ci> must resolve
#   3. gate           zuraffa_mutation_gate    dev-deps zuraffa_ci ^<ci> and
#                                              zuraffa_mutation_test ^<mt> must resolve
#   4. consumers      zuraffa_ci's own dev pins + the zorphy monorepo
#                     manifests (root, zorphy, zorphy_annotation,
#                     zorphy_migrator) + the zuraffa_core and zuraffa_codegen
#                     manifests, re-pinned to the just-published versions,
#                     then dart pub get in each affected package (the
#                     resolution proof; analyze is advisory — see
#                     refresh_package) — "launch the consumers on the new
#                     deps".
#
# Each stop's release must be PREPARED before the run (version: in
# pubspec.yaml + the matching CHANGELOG section committed and pushed); the
# script never edits a version — it runs the repo's own
# scripts/release.sh production, the same entrypoint the fleet PUBLISH task
# invokes, so every stop keeps its own gate, tag and GitHub release.
#
# Usage:
#   scripts/publish_tooling_train.sh [--dry-run] [--only <stop>…]
#                                    [--only-repo <name>] [--skip-consumers]
#                                    [--no-commit] [--test]
#
#   --dry-run         print the whole plan; change nothing (no publish, no
#                     edit, no commit, no tag).
#   --only <stop>…    run only the named stops, in chain order:
#                     ci, mutation-test, gate, consumers (default: all).
#   --only-repo <name>  limit the consumer phase to one repo (repeatable via
#                     comma: --only-repo=a,b). Default: every consumer repo
#                     found by the fleet-wide scan.
#   --skip-consumers  publish the chain but leave every consumer manifest
#                     untouched.
#   --no-commit       the consumer refresh edits and verifies but leaves the
#                     changes uncommitted in each repo.
#   --test            the consumer refresh also runs each affected package's
#                     test suite (default: pub get + analyze only).
#
# Exit codes: 0 every selected stop completed; 1 a gate, publish or verify
# step failed; 2 usage error.
set -euo pipefail

if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  echo "publish_tooling_train.sh needs bash >= 4." >&2; exit 1
fi

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
DEV_ROOT="${ZURAFFA_DEV_ROOT:-$HOME/Developer}"
REGISTRY="${PUB_HOSTED_URL:-https://pub.dev}"
WAIT_SECONDS="${TRAIN_WAIT_SECONDS:-240}"

DRY_RUN=0
NO_COMMIT=0
RUN_TESTS=0
SKIP_CONSUMERS=0
ONLY=""
ONLY_NEXT=0
ONLY_REPO=""
ONLY_REPO_NEXT=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1; ONLY_NEXT=0; ONLY_REPO_NEXT=0 ;;
    --no-commit) NO_COMMIT=1; ONLY_NEXT=0; ONLY_REPO_NEXT=0 ;;
    --test) RUN_TESTS=1; ONLY_NEXT=0; ONLY_REPO_NEXT=0 ;;
    --skip-consumers) SKIP_CONSUMERS=1; ONLY_NEXT=0; ONLY_REPO_NEXT=0 ;;
    --only) ONLY_NEXT=1; ONLY_REPO_NEXT=0 ;;
    --only-repo) ONLY_REPO_NEXT=1; ONLY_NEXT=0 ;;
    --only-repo=*)
      ONLY_REPO_NEXT=0
      ONLY_REPO="${arg#--only-repo=}"
      ;;
    --only=)
      ONLY_NEXT=1
      list="$(printf '%s' "${arg#--only=}" | tr ',' ' ')"
      [ -n "$list" ] && ONLY="${ONLY:+$ONLY }$list"
      ;;
    -*) ONLY_NEXT=0; ONLY_REPO_NEXT=0 ;;
    *)
      if [ "$ONLY_NEXT" == "1" ]; then
        ONLY="${ONLY:+$ONLY }$arg"
      elif [ "$ONLY_REPO_NEXT" == "1" ]; then
        ONLY_REPO="$arg"
      else
        echo -e "${RED}unexpected operand: $arg${NC}" >&2; exit 2
      fi
      ;;
  esac
done

if [ -n "$ONLY" ]; then
  for stop in $ONLY; do
    case "$stop" in
      ci|mutation-test|gate|consumers) ;;
      *) echo -e "${RED}unknown stop: $stop (want ci|mutation-test|gate|consumers)${NC}" >&2; exit 2 ;;
    esac
  done
fi

want_stop() {
  # want_stop <name> — true when the stop is selected (default: all).
  [ -z "$ONLY" ] && return 0
  case " $ONLY " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

say()  { printf '%b\n' "$*"; }
step() { say "${BLUE}==>${NC} $*"; }
ok()   { say "${GREEN}  ✓ $*${NC}"; }
warn() { say "${YELLOW}  ! $*${NC}"; }
die()  { say "${RED}  ✗ $*${NC}" >&2; exit 1; }

# pkg_version <repo-dir> — the version: declared in that repo's pubspec.yaml.
pkg_version() {
  grep -m1 '^version:' "$1/pubspec.yaml" | sed -e 's/^version:[[:space:]]*//' -e 's/[[:space:]]*#.*$//' -e 's/["'"'"']//g'
}

# published_latest <package> — the latest version the registry lists.
published_latest() {
  curl -s --max-time 15 "$REGISTRY/api/packages/$1" \
    | python3 -c 'import sys,json; print(json.load(sys.stdin)["latest"]["version"])'
}

# version_listed <package> <version> — true when the registry lists it.
version_listed() {
  curl -s --max-time 15 "$REGISTRY/api/packages/$1" \
    | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if "'"$2"'" in [v["version"] for v in d["versions"]] else 1)'
}

# wait_listed <package> <version> — poll until the registry lists the version
# (the archive resolves shortly after listing; the next stop's own release
# gate re-proves resolution with a real dart pub get).
wait_listed() {
  local pkg="$1" ver="$2" waited=0
  while ! version_listed "$pkg" "$ver"; do
    if [ "$waited" -ge "$WAIT_SECONDS" ]; then
      die "$pkg $ver not listed on $REGISTRY after ${WAIT_SECONDS}s"
    fi
    sleep 5; waited=$((waited + 5))
  done
  ok "$pkg $ver listed on $REGISTRY (${waited}s wait)"
}

# run_stop <name> <repo-dir> <package> — publish one prepared stop through
# the repo's own release script, skipping versions the registry already has.
run_stop() {
  local name="$1" dir="$2" pkg="$3" local_ver pub_ver
  local_ver="$(pkg_version "$dir")"
  pub_ver="$(published_latest "$pkg")" || die "registry query failed for $pkg"
  step "$name: $pkg local $local_ver / registry $pub_ver"
  if [ "$local_ver" == "$pub_ver" ]; then
    ok "$pkg $local_ver already live — skipping"
    return 0
  fi
  # sort -V ascending: the lowest of the two is printed first. The equal case
  # returned above, so "lowest == local" here strictly means local < registry.
  if [ "$(printf '%s\n' "$local_ver" "$pub_ver" | sort -V | head -1)" == "$local_ver" ]; then
    die "$pkg local $local_ver is BEHIND registry $pub_ver — pull master first"
  fi
  if [ "$DRY_RUN" == "1" ]; then
    say "  [dry-run] ( cd $dir && ./scripts/release.sh production )"
    say "  [dry-run] wait_listed $pkg $local_ver"
    return 0
  fi
  ( cd "$dir" && ./scripts/release.sh production ) || die "$name release failed (see $dir output above)"
  wait_listed "$pkg" "$local_ver"
}

# repin <pubspec-file> <package> <version> — rewrite the dependency line's
# constraint to ^<version> (an exact pin becomes a caret: the structural fix
# for the stale-pin class). Fails closed when the package line is absent.
repin() {
  local file="$1" pkg="$2" ver="$3"
  if ! grep -qE "^  $pkg: " "$file"; then
    die "$file has no '  $pkg: ' line — refusing to guess"
  fi
  if [ "$DRY_RUN" == "1" ]; then
    say "  [dry-run] re-pin $file: $pkg -> ^$ver"
    return 0
  fi
  python3 - "$file" "$pkg" "$ver" <<'PY'
import re, sys
path, pkg, ver = sys.argv[1], sys.argv[2], sys.argv[3]
src = open(path).read()
new, n = re.subn(rf'(?m)^(  {re.escape(pkg)}: ).*$', rf'\g<1>^{ver}', src)
if n != 1:
    sys.exit(f'{path}: expected exactly one "  {pkg}: " line, found {n}')
open(path, 'w').write(new)
PY
  ok "re-pinned $pkg -> ^$ver in $file"
}

# refresh_package <dir> — pub get (+ advisory analyze, + test with --test) in
# one affected package directory. pub get is the hard gate: it proves the
# re-pinned constraints resolve from the registry. Analyze is advisory — some
# fleet roots carry pre-existing analyze red (zorphy's scripts/emitter_smoke
# needs generated files and non-root deps; that repo's CI scopes analyze per
# package after build_runner), so a red analyze prints a warning with the
# error count instead of aborting; each repo's own CI owns the analyze gate
# on the pushed commit.
refresh_package() {
  local dir="$1"
  if [ "$DRY_RUN" == "1" ]; then
    say "  [dry-run] ( cd $dir && dart pub get && dart analyze )"
    [ "$RUN_TESTS" == "1" ] && say "  [dry-run] ( cd $dir && dart test -j 2 )"
    return 0
  fi
  ( cd "$dir" && dart pub get >/dev/null ) || die "dart pub get failed in $dir"
  ok "pub get clean in $dir (re-pinned constraints resolve)"
  local errors
  errors="$( ( cd "$dir" && dart analyze 2>&1 ) | grep -c '^  error - ' || true )"
  if [ "$errors" != "0" ]; then
    warn "dart analyze reports $errors error(s) in $dir — advisory (pre-existing red is owned by the repo's own CI)"
  else
    ok "dart analyze clean in $dir"
  fi
  if [ "$RUN_TESTS" == "1" ]; then
    ( cd "$dir" && dart test -j 2 ) >/dev/null 2>&1 || die "dart test failed in $dir"
    ok "tests green in $dir"
  fi
}

# regen_zorphy <pkgdir> — regenerate the package's *.zorphy.dart classes so
# they match the resolved zorphy version (publish-prep regen). Requires a
# build.yaml (the zorphy builder is configured there). build_runner is
# idempotent — up-to-date outputs are skipped. Fail-closed: a failed regen
# means the publish prep is incomplete, so the train stops.
regen_zorphy() {
  local pkgdir="$1"
  if [ ! -f "$pkgdir/build.yaml" ]; then
    warn "no build.yaml in $pkgdir — skipping zorphy regen"
    return 0
  fi
  if [ "$DRY_RUN" == "1" ]; then
    say "  [dry-run] ( cd $pkgdir && dart run build_runner build --delete-conflicting-outputs )"
    return 0
  fi
  ( cd "$pkgdir" && dart run build_runner build --delete-conflicting-outputs >/dev/null 2>&1 ) \
    || die "build_runner failed in $pkgdir — publish-prep zorphy regen incomplete"
  ok "zorphy classes regenerated in $pkgdir"
}

# commit_repo <repo-dir> <message> — commit every change in the repo and push
# the current branch (consumer refresh lands as one chore commit per repo).
# Idempotent: a clean tree (a re-run after a partial failure) skips instead of
# failing on "nothing to commit".
commit_repo() {
  local dir="$1" msg="$2"
  if [ "$DRY_RUN" == "1" ]; then
    say "  [dry-run] ( cd $dir && git add -A && git commit -m '$msg' && git push )"
    return 0
  fi
  if [ "$NO_COMMIT" == "1" ]; then
    warn "left uncommitted in $dir (--no-commit)"
    return 0
  fi
  # Fail closed on the branch: chore commits belong on master, and committing
  # onto another agent's checked-out feature branch pollutes their work.
  local branch
  branch="$(cd "$dir" && git branch --show-current)"
  if [ "$branch" != "master" ]; then
    die "$dir is on branch '$branch', not master — checkout master first (refusing to commit chore deps onto another branch)"
  fi
  ( cd "$dir" && git add -A )
  if ( cd "$dir" && git diff --cached --quiet ); then
    ok "nothing to commit in $dir (already current) — skipping"
    return 0
  fi
  ( cd "$dir" && git commit -q -m "$msg" && git push ) \
    || die "commit/push failed in $dir"
  ok "committed and pushed in $dir"
}

say "${BLUE}publish_tooling_train${NC} — tooling chain publish + consumer refresh"
say "dev root: $DEV_ROOT   registry: $REGISTRY"
[ "$DRY_RUN" == "1" ] && say "${YELLOW}mode: dry-run (nothing will change)${NC}"

CI_DIR="$DEV_ROOT/zuraffa_ci"
MT_DIR="$DEV_ROOT/zuraffa_mutation_test"
GATE_DIR="$DEV_ROOT/zuraffa_mutation_gate"
ZORPHY_DIR="$DEV_ROOT/zorphy"

for d in "$CI_DIR" "$MT_DIR" "$GATE_DIR" "$ZORPHY_DIR"; do
  [ -d "$d" ] || die "missing repo: $d"
done

# ── the chain ────────────────────────────────────────────────────────────────
want_stop ci && run_stop ci "$CI_DIR" zuraffa_ci
want_stop mutation-test && run_stop mutation-test "$MT_DIR" zuraffa_mutation_test
want_stop gate && run_stop gate "$GATE_DIR" zuraffa_mutation_gate

# ── the consumers ────────────────────────────────────────────────────────────
# Data-driven fleet-wide scan: every pubspec under ~/Developer that pins a
# tooling package OR zorphy is a consumer — no hardcoded repo list. Each
# consumer repo is re-pinned (tooling pins), pub-get + analyze-refreshed
# (packages with a tooling or zorphy dep), and — when a package uses zorphy
# with a build.yaml — its *.zorphy.dart classes are REGENERATED on the
# publish prep (build_runner is idempotent: up-to-date outputs are skipped),
# so a zorphy version bump automatically regenerates the classes in every
# consumer repo. One chore commit per repo (git add -A stages regenerated
# classes too).
if want_stop consumers && [ "$SKIP_CONSUMERS" != "1" ]; then
  CI_VER="$(pkg_version "$CI_DIR")"
  MT_VER="$(pkg_version "$MT_DIR")"
  GATE_VER="$(pkg_version "$GATE_DIR")"
  ZORPHY_VER="$(pkg_version "$ZORPHY_DIR/zorphy")"
  step "consumers: fleet-wide scan for tooling pins + zorphy consumers (ci ^$CI_VER / mutation_test ^$MT_VER / gate ^$GATE_VER / zorphy ^$ZORPHY_VER)"

  # Unique consumer repos: top-level dirs under DEV_ROOT whose pubspecs pin a
  # tooling package or zorphy. grep -l lists only manifests WITH such a pin.
  repos="$(
    find "$DEV_ROOT" -maxdepth 4 -name pubspec.yaml \
      -not -path '*/.dart_tool/*' -not -path '*/clones/*' -not -path '*/build/*' \
      -exec grep -lE '^  (zuraffa_(ci|mutation_test|mutation_gate)|zorphy|zorphy_annotation): ' {} + 2>/dev/null \
    | while IFS= read -r p; do echo "${p#"$DEV_ROOT"/}" | cut -d/ -f1; done | sort -u || true
  )"
  [ -n "$repos" ] || die "consumer scan found no tooling/zorphy pins under $DEV_ROOT"

  if [ -n "$ONLY_REPO" ]; then
    ONLY_REPO="${ONLY_REPO//,/ }"
    wanted=" $ONLY_REPO "
    repos="$(for r in $repos; do case "$wanted" in *" $r "*) echo "$r" ;; esac; done || true)"
  fi

  for repo in $repos; do
    rdir="$DEV_ROOT/$repo"
    branch="$(git -C "$rdir" branch --show-current 2>/dev/null || true)"
    if [ "$branch" != "master" ]; then
      warn "skipping $repo (on '${branch:-not a git repo}') — in-flight work is never repinned"
      continue
    fi
    step "$repo manifests"
    # Process substitution (not a pipe) so die/exit inside the loop is
    # fail-closed — a piped while loop runs in a subshell and would swallow it.
    while IFS= read -r pubspec; do
      pkgdir="$(dirname "$pubspec")"
      has_tooling=0
      has_zorphy=0
      for pkg in zuraffa_ci zuraffa_mutation_test zuraffa_mutation_gate; do
        case "$pkg" in
          zuraffa_ci) ver="$CI_VER" ;;
          zuraffa_mutation_test) ver="$MT_VER" ;;
          zuraffa_mutation_gate) ver="$GATE_VER" ;;
        esac
        if grep -qE "^  $pkg: " "$pubspec"; then
          repin "$pubspec" "$pkg" "$ver"
          has_tooling=1
        fi
      done
      for pkg in zorphy zorphy_annotation; do
        if grep -qE "^  $pkg: " "$pubspec"; then
          repin "$pubspec" "$pkg" "$ZORPHY_VER"
          has_zorphy=1
        fi
      done
      # Refresh only packages that actually consume something being trained;
      # unrelated packages keep their lockfiles untouched.
      if [ "$has_tooling" == "1" ] || [ "$has_zorphy" == "1" ]; then
        refresh_package "$pkgdir"
      fi
      # Publish-prep zorphy regen: a zorphy consumer with a build.yaml gets
      # its classes regenerated against the resolved zorphy version.
      if [ "$has_zorphy" == "1" ]; then
        regen_zorphy "$pkgdir"
      fi
    done < <(find "$rdir" -maxdepth 3 -name pubspec.yaml \
      -not -path '*/.dart_tool/*' -not -path '*/build/*' 2>/dev/null)
    commit_repo "$rdir" "chore(deps): tooling train consumer refresh + zorphy class regen"
  done
fi

say "${GREEN}done.${NC}"
