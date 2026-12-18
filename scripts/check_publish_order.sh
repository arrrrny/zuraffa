#!/usr/bin/env bash
#
# check_publish_order.sh <version> [--publish-chain <pkg,...>] [--registry <url>]
#
# Refuses an out-of-order publish of the zuraffa facade (issue #2500): every
# upstream stop of the release train must be RESOLVABLE on the registry at the
# same version before zuraffa itself goes out.
#
# Why resolvable, not merely listed: the registry lists a version before its
# archive resolves, and resolution is the real handoff gate (the same
# conclusion scripts/publish.sh's pubdev_resolvable reached). 8.0.0-dev.49 was
# published out of train order -- zuraffa_core, the line's first stop, went out
# LAST (codegen 05:43Z -> ui 06:13Z -> zuraffa 06:26Z -> flutter 06:26Z ->
# core 06:36Z) -- so the facade was live against a kernel that was not. That
# order cannot be changed retroactively; this guard is what stops the next
# publish from repeating it.
#
# The default chain is the train stops BEFORE zuraffa, in order:
#   zuraffa_core -> zuraffa_codegen -> [zuraffa]
# release_train.json is the authority for the order; this script is the
# per-stop precondition, run by scripts/publish.sh before it mutates anything.
#
# Usage:
#   scripts/check_publish_order.sh 8.0.0-dev.50
#   scripts/check_publish_order.sh 8.0.0-dev.50 --publish-chain zuraffa_core
#   scripts/check_publish_order.sh 8.0.0-dev.50 --registry http://localhost:8080
#
# Exit codes: 0 every upstream stop is live; 1 one is missing; 2 usage error.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib/semver.sh
. "$SCRIPT_DIR/lib/semver.sh"

DEFAULT_CHAIN="zuraffa_core,zuraffa_codegen"
CHAIN="$DEFAULT_CHAIN"
REGISTRY="${PUB_HOSTED_URL:-https://pub.dev}"
VERSION=""

usage() {
  cat >&2 <<'EOF'
usage: check_publish_order.sh <version> [--publish-chain <pkg,...>] [--registry <url>]

  <version>          the version every upstream stop must be live at
  --publish-chain    comma-separated stops to require, in train order
                     (default: zuraffa_core,zuraffa_codegen)
  --registry         registry base URL (default: $PUB_HOSTED_URL or pub.dev)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --publish-chain)
      [ $# -ge 2 ] || { echo "error: --publish-chain needs a value" >&2; usage; exit 2; }
      CHAIN="$2"; shift 2 ;;
    --registry)
      [ $# -ge 2 ] || { echo "error: --registry needs a value" >&2; usage; exit 2; }
      REGISTRY="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "error: unknown option $1" >&2; usage; exit 2 ;;
    *)
      if [ -z "$VERSION" ]; then VERSION="$1"; shift
      else echo "error: unexpected argument $1" >&2; usage; exit 2; fi ;;
  esac
done

if [ -z "$VERSION" ]; then
  echo "error: missing <version> argument" >&2
  usage
  exit 2
fi
if ! [[ "$VERSION" =~ ^$SEMVER$ ]]; then
  echo "error: <version> must be semver, got: $VERSION" >&2
  exit 2
fi

# resolvable PKG VERSION -- a throwaway probe resolves exactly VERSION from
# the registry. A caret would accept any LATER version, so a missing release
# could pass on its successor; the handoff this guards is same-version. The
# probe is private: no archive is downloaded into the caller's tree, and the
# temp dir is removed either way.
resolvable() {
  local pkg="$1" ver="$2" tmp code
  # This runs as an `if` condition, where `set -e` is suspended: a failed
  # setup must return failure HERE, or an empty $tmp turns `cd ""` into a
  # no-op and a successful `dart pub get` in the caller's checkout would
  # report the package resolvable without probing it.
  tmp="$(mktemp -d)" || return 1
  if ! cat > "$tmp/pubspec.yaml" <<EOF
name: zuraffa_publish_order_probe
publish_to: none
environment:
  sdk: ^3.11.0
dependencies:
  $pkg: $ver
EOF
  then
    rm -rf "$tmp"
    return 1
  fi
  ( cd "$tmp" && PUB_HOSTED_URL="$REGISTRY" dart pub get --no-precompile >/dev/null 2>&1 )
  code=$?
  rm -rf "$tmp"
  return $code
}

for pkg in ${CHAIN//,/ }; do
  pkg="$(printf '%s' "$pkg" | tr -d '[:space:]')"
  [ -n "$pkg" ] || continue
  if resolvable "$pkg" "$VERSION"; then
    echo "ok $pkg $VERSION is resolvable on $REGISTRY"
  else
    echo "❌ $pkg $VERSION is not resolvable on $REGISTRY yet." >&2
    echo "   Train order: ${CHAIN} -> zuraffa. Publish $pkg $VERSION first." >&2
    exit 1
  fi
done

echo "✅ publish order OK: ${CHAIN} -> zuraffa at $VERSION"
