#!/usr/bin/env bash
# pre-commit hook, registered by hooksman (`bash scripts/install_hooks.sh`).
#
# Format and analyze only the staged Dart files, at the language version the
# emitter formats its output at (AGENTS.md hard rules). Generated parts are
# excluded: they are regenerated, never edited.
#
# Bypass for bot/CI commits: hooksman's shim honours HOOKSMAN=0, SKIP=1 and
# SKIP=true, and `git commit --no-verify` skips git hooks entirely.
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
cd "$root"

files=()
while IFS= read -r file; do
  files+=("$file")
done < <(
  git diff --cached --name-only --diff-filter=ACMR -- '*.dart' \
    | grep -vE '\.(g|zorphy)\.dart$' || true
)
[ "${#files[@]}" -gt 0 ] || exit 0

dart format --language-version "$(cat tool/format_language_version)" \
  --output=none --set-exit-if-changed "${files[@]}"
dart analyze --fatal-infos "${files[@]}"
