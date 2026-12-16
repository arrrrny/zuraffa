#!/usr/bin/env bash
# Scaffold the standard Zuraffa app CI into an existing app.
#
# Usage: scaffold.sh <app-dir>
#   app-dir   the app root that receives the template (it must already exist)
#
# Copies, refusing to overwrite anything:
#   .github/workflows/ci.yml
#   scripts/local_ci.sh
#   mutation-scope.xml
#   mutation-weights.txt
#
# The copy is all-or-nothing: if the app already carries ANY of those files,
# nothing is written. Fill mutation-scope.xml afterwards (a source not listed is
# never mutated), then follow TEMPLATE.md.
set -euo pipefail

DIR="${1:?usage: scaffold.sh <app-dir>}"
if [ ! -d "$DIR" ]; then
  echo "refusing: $DIR is not a directory (create the app first)" >&2
  exit 1
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TARGETS=(
  ".github/workflows/ci.yml"
  "scripts/local_ci.sh"
  "mutation-scope.xml"
  "mutation-weights.txt"
)

# Refuse BEFORE copying anything: a half-scaffolded app is worse than none.
clashes=()
for rel in "${TARGETS[@]}"; do
  if [ -e "$DIR/$rel" ]; then
    clashes+=("$DIR/$rel")
  fi
done
if [ "${#clashes[@]}" -gt 0 ]; then
  echo "refusing: the app already has:" >&2
  printf '  %s\n' "${clashes[@]}" >&2
  echo "remove them first - this template never overwrites" >&2
  exit 1
fi

for rel in "${TARGETS[@]}"; do
  mkdir -p "$DIR/$(dirname "$rel")"
  cp "$HERE/files/$rel" "$DIR/$rel"
done
chmod +x "$DIR/scripts/local_ci.sh"

echo "scaffolded CI into $DIR"
echo "next:"
echo "  1. add the dev dependencies the mutation chain runs:"
echo "       zuraffa_mutation_gate: ^0.12.0"
echo "       mutation_test: ^1.8.1"
echo "  2. fill mutation-scope.xml (a source not listed is never mutated)"
echo "  3. ./scripts/local_ci.sh --plan   # then ./scripts/local_ci.sh"
echo "  see TEMPLATE.md for the full contract"
