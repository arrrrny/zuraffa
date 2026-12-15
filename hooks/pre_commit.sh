#!/usr/bin/env bash
# pre-commit hook, registered by hooksman (`bash scripts/install_hooks.sh`).
#
# Format and analyze only the staged Dart files, at the language version the
# emitter formats its output at (AGENTS.md hard rules). Generated parts are
# excluded: they are regenerated, never edited.
#
# Bypass for bot/CI commits: HOOKSMAN=0, SKIP=1 or SKIP=true (honoured by this
# hook itself as well as by hooksman's shim), and `git commit --no-verify`
# skips git hooks entirely.
set -euo pipefail

if [ "${HOOKSMAN:-}" = "0" ] || [ "${SKIP:-}" = "1" ] || [ "${SKIP:-}" = "true" ]; then
  exit 0
fi

root="$(git rev-parse --show-toplevel)"
cd "$root"

# -z: a non-ASCII filename would otherwise arrive quoted and escaped
# (`"lib/caf\303\251.dart"`) and the Dart commands would get a path that does
# not exist.
files=()
while IFS= read -r -d '' file; do
  case "$file" in
    *.g.dart|*.zorphy.dart) continue ;;
  esac
  files+=("$file")
done < <(git diff --cached --name-only -z --diff-filter=ACMR -- '*.dart')
[ "${#files[@]}" -gt 0 ] || exit 0

# The checks below read the working tree, so a file with unstaged edits would
# be checked at a content other than the one being committed. Reject the
# partial stage instead of reporting a green that does not cover the commit;
# the unstaged edits are left untouched.
for file in "${files[@]}"; do
  if [ -n "$(git diff --name-only -- "$file")" ]; then
    echo "pre-commit: $file is partially staged (it has unstaged edits)." >&2
    echo "            Stage the whole file (git add $file) or stash the rest first." >&2
    exit 1
  fi
done

dart format --language-version "$(cat tool/format_language_version)" \
  --output=none --set-exit-if-changed "${files[@]}"
dart analyze --fatal-infos "${files[@]}"
