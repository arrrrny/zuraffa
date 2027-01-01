#!/usr/bin/env bash
# check_api.sh — the public-API golden gate (`api.txt`, package:api_summary).
#
# `api.txt` pins this package's public API footprint plus the pubspec fields
# that are part of its external contract (the SDK constraint and the runtime
# dependency constraints of every dependency the public API references or
# re-exports). `api_deps.txt` pins the complete runtime dependency map of the
# root `pubspec.yaml`, so a constraint change on a dependency the API does not
# reference (crypto, sqlite3, uuid) fails the gate too. Both are generated,
# never hand-written:
#
#   bash scripts/check_api.sh --write   # regenerate api.txt and api_deps.txt
#   bash scripts/check_api.sh           # CI: fail when the tree drifts from them
#
# The resolver is `tool/api_summary_gate` on purpose: the root `pubspec.yaml`
# is emitter output (`zfa self-host emit`), so a dev dependency cannot be added
# there by hand. `--check` also refuses non-public or unexported primary-barrel
# types, so a new public type must reach `lib/zuraffa.dart` (or
# `lib/zuraffa_testing.dart`) to pass.
#
# After adopting a new dev train (any caret resolution that moves a symbol
# between files), regenerate with --write in the same commit: api.txt records
# dependency file paths and versions, so a stale golden reds the check. See
# #2715 (zuraffa_core dev.75 moved ZfaWatch to zfa_watch.dart).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE_DIR="$ROOT_DIR/tool/api_summary_gate"
DEPS_GOLDEN="$ROOT_DIR/api_deps.txt"

MODE=--check
case "${1:-}" in
    --write) MODE=--write ;;
    "") ;;
    *) echo "check_api: unknown argument: $1" >&2; exit 2 ;;
esac

# The complete runtime dependency map of the root pubspec, normalized to one
# sorted `name: constraint` line per entry.
runtime_deps() {
    awk '
        /^dependencies:[[:space:]]*$/ { in_deps = 1; next }
        in_deps && /^[^[:space:]]/ { in_deps = 0 }
        in_deps {
            line = $0
            sub(/[[:space:]]+#.*$/, "", line)
            if (line ~ /^[[:space:]]+[A-Za-z0-9_]+:[[:space:]]*[^[:space:]]/) {
                sub(/^[[:space:]]+/, "", line)
                print line
            }
        }
    ' "$ROOT_DIR/pubspec.yaml" | LC_ALL=C sort
}

DEPS="$(runtime_deps)"
if [ -z "$DEPS" ]; then
    echo "check_api: could not read the runtime dependency map from $ROOT_DIR/pubspec.yaml" >&2
    exit 1
fi

deps_golden_contents() {
    printf '# Runtime dependency map of the root pubspec.yaml, pinned by scripts/check_api.sh.\n'
    printf '# Regenerate with: bash scripts/check_api.sh --write\n'
    printf '%s\n' "$DEPS"
}

cd "$GATE_DIR"
dart pub get --enforce-lockfile >/dev/null

if [ "$MODE" = --write ]; then
    deps_golden_contents > "$DEPS_GOLDEN"
    # The facade is part-split (zuraffa_codegen dev.68): public classes extend
    # private base/part types, and the api.txt golden records that private
    # inheritance (scripts/check_api.sh header, finding #2613). api_summary
    # 1.3.1 accepts --allow-non-public-types only together with --check
    # (finding #2623), so the write branch must not pass it; the check below
    # is where the hygiene rule is relaxed for the intentional split, and the
    # api.txt golden still pins the full public API.
    exec dart run api_summary --package-path "$ROOT_DIR" --write
fi

if ! diff -u --label "api_deps.txt (committed)" --label "api_deps.txt (from pubspec.yaml)" \
    "$DEPS_GOLDEN" <(deps_golden_contents); then
    echo "check_api: the runtime dependency map drifted from api_deps.txt; run bash scripts/check_api.sh --write" >&2
    exit 1
fi

# The check branch keeps --allow-non-public-types: api_summary 1.3.1
# accepts it only together with --check, and the allow relaxes the
# hygiene rule for the split facade's private bases (finding #2613),
# which are recorded in api.txt and are not API drift.
exec dart run api_summary --package-path "$ROOT_DIR" --check --allow-non-public-types
