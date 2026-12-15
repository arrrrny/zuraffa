#!/usr/bin/env bash
# install_hooks.sh — register this repo's git hooks.
#
# The hooks are hooksman sources in hooks/ (pre-commit, commit-msg, pre-push;
# the convention arrrrny/zuraffa#2460 adopts from arrrrny/zorphy#1120):
#
#   hooks/pre_commit.sh   format + analyze the staged Dart files
#   hooks/commit_msg.sh   reject a Co-Authored-By: trailer (AGENTS.md)
#   hooks/pre_push.sh     the quick guard: format + analyze the package
#
# Preferred: let hooksman manage hooks/_ and core.hooksPath. It needs the
# `hooksman` package, which is not a dependency of this generated pubspec
# (arrrrny/zuraffa#2460 tracks the emitted dev-dependencies), so activate it
# once per machine:
#
#   dart pub global activate hooksman
#
# Without hooksman, the same sources are copied into .git/hooks so the hooks
# still run; re-run this script after editing hooks/.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$REPO_ROOT"

chmod +x hooks/*.sh

if command -v hooksman >/dev/null 2>&1; then
  hooksman register
  echo "✅ hooksman registered hooks/ (pre-commit, commit-msg, pre-push)"
  exit 0
fi

git_dir="$(git rev-parse --git-dir)"
hooks_dir="$git_dir/hooks"
mkdir -p "$hooks_dir"
cp hooks/pre_commit.sh "$hooks_dir/pre-commit"
cp hooks/commit_msg.sh "$hooks_dir/commit-msg"
cp hooks/pre_push.sh "$hooks_dir/pre-push"
chmod +x "$hooks_dir/pre-commit" "$hooks_dir/commit-msg" "$hooks_dir/pre-push"
echo "✅ copied hooks/ into $hooks_dir (hooksman not found)"
echo "   activate it once with: dart pub global activate hooksman"
