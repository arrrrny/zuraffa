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
# -e OR -L: a dangling symlink is a clash too - it exists as a directory entry,
# and a copy through it would write wherever it points.
clashes=()
for rel in "${TARGETS[@]}"; do
  if [ -e "$DIR/$rel" ] || [ -L "$DIR/$rel" ]; then
    clashes+=("$DIR/$rel")
  fi
done
if [ "${#clashes[@]}" -gt 0 ]; then
  echo "refusing: the app already has:" >&2
  printf '  %s\n' "${clashes[@]}" >&2
  echo "remove them first - this template never overwrites" >&2
  exit 1
fi

# Stage every copy first: a failure here (disk full, a missing source, a
# permission error) leaves the app untouched.
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
for rel in "${TARGETS[@]}"; do
  mkdir -p "$stage/$(dirname "$rel")"
  cp "$HERE/files/$rel" "$stage/$rel"
done

# Then write into place. The app root is resolved once, option-safe (`-app`
# must not read as cd options), and every later filesystem operation uses
# the absolute path: a symlinked destination directory cannot carry a write
# outside the app the user named, and each write is an exclusive create: a
# file that appeared after the preflight is never replaced.
root="$(cd -- "$DIR" && pwd -P)"
for rel in "${TARGETS[@]}"; do
  dest="$root/$rel"
  dir="$(dirname "$dest")"
  # Validate the nearest EXISTING ancestor before creating anything: mkdir -p
  # through a symlink that points outside the app would leave directories
  # there even though the final check would refuse the write.
  probe="$dir"
  while [ ! -e "$probe" ] && [ "$probe" != "$root" ]; do
    probe="$(dirname "$probe")"
  done
  case "$(cd -- "$probe" && pwd -P)/" in
    "$root"/*) ;;
    *)
      echo "refusing: $dir resolves outside $DIR" >&2
      exit 1
      ;;
  esac
  mkdir -p "$dir"
  case "$(cd -- "$dir" && pwd -P)/" in
    "$root"/*) ;;
    *)
      echo "refusing: $dir resolves outside $DIR" >&2
      exit 1
      ;;
  esac
  if ! ( set -C; cat "$stage/$rel" > "$dest" ) 2>/dev/null; then
    echo "refusing: $dest appeared during the copy - not overwriting" >&2
    exit 1
  fi
done
chmod +x "$root/scripts/local_ci.sh"

echo "scaffolded CI into $DIR"
echo "next:"
echo "  1. add the dev dependencies the mutation chain runs:"
echo "       zuraffa_mutation_gate: ^0.12.0"
echo "       mutation_test: ^1.8.1"
echo "  2. fill mutation-scope.xml (a source not listed is never mutated)"
echo "  3. ./scripts/local_ci.sh --plan   # then ./scripts/local_ci.sh"
echo "  see TEMPLATE.md for the full contract"
