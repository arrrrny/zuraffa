#!/bin/sh
# local_ci.sh — this repo's CI gate adapter. The engine is zuraffa_ci; this
# script only makes sure it is installed, then hands every argument and the
# exit code straight to it (0 pass, 1 failed, 2 config, 3 inconclusive, 4 hung).
set -eu
MIN=1.0.0
PATH="${PUB_CACHE:-$HOME/.pub-cache}/bin:$PATH"
export PATH
have=$(dart pub global list 2>/dev/null | awk '$1 == "zuraffa_ci" { print $2 }')
# A prerelease sorts BELOW its stable version in Pub (1.0.0-dev.1 does not
# satisfy ^1.0.0), so it never counts as an installed-enough engine.
satisfied() {
  # Build metadata is not a prerelease: `1.0.0+build-1` is stable (and its
  # identifiers may contain hyphens), so test the version core only.
  case "${have%%+*}" in '' | *-*) return 1 ;; esac
  awk -v h="$have" -v m="$MIN" 'BEGIN { split(h, a, "."); split(m, b, ".")
    for (i = 1; i <= 3; i++) { if (a[i]+0 > b[i]+0) exit 0; if (a[i]+0 < b[i]+0) exit 1 }
    exit 0 }'
}
if ! command -v local_ci >/dev/null 2>&1 || ! satisfied; then
  dart pub global activate zuraffa_ci "^$MIN" >&2 || exit 2
fi
if command -v local_ci >/dev/null 2>&1; then exec local_ci "$@"; fi
exec zci "$@"
