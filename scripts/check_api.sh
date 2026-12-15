#!/usr/bin/env bash
# check_api.sh — the public-API golden gate (`api.txt`, package:api_summary).
#
# `api.txt` pins this package's public API footprint plus the pubspec fields
# that are part of its external contract (SDK and runtime dependency
# constraints). It is generated, never hand-written:
#
#   bash scripts/check_api.sh --write   # regenerate api.txt after an intended change
#   bash scripts/check_api.sh           # CI: fail when the tree drifts from it
#
# The resolver is `tool/api_summary_gate` on purpose: the root `pubspec.yaml`
# is emitter output (`zfa self-host emit`), so a dev dependency cannot be added
# there by hand. `--check` also refuses non-public or unexported primary-barrel
# types, so a new public type must reach `lib/zuraffa.dart` (or
# `lib/zuraffa_testing.dart`) to pass.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE_DIR="$ROOT_DIR/tool/api_summary_gate"

MODE=--check
case "${1:-}" in
    --write) MODE=--write ;;
    "") ;;
    *) echo "check_api: unknown argument: $1" >&2; exit 2 ;;
esac

cd "$GATE_DIR"
dart pub get >/dev/null
exec dart run api_summary --package-path "$ROOT_DIR" "$MODE"
