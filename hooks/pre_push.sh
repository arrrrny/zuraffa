#!/usr/bin/env bash
# pre-push hook, registered by hooksman (`bash scripts/install_hooks.sh`).
#
# The quick guard: the tree still formats and analyzes at the language
# version the emitter uses. The full gate is `sip run ci local`
# (scripts/local_ci.sh) and belongs to the PR, not to every push.
#
# Bypass: HOOKSMAN=0, SKIP=1 or SKIP=true (honoured by this hook itself as
# well as by hooksman's shim), or `git push --no-verify`.
set -euo pipefail

if [ "${HOOKSMAN:-}" = "0" ] || [ "${SKIP:-}" = "1" ] || [ "${SKIP:-}" = "true" ]; then
  exit 0
fi

root="$(git rev-parse --show-toplevel)"
cd "$root"

dart format --language-version "$(cat tool/format_language_version)" \
  --output=none --set-exit-if-changed lib test
dart analyze --fatal-infos lib test
