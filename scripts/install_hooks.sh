#!/usr/bin/env bash
# install_hooks.sh — point core.hooksPath at the tracked scripts/git-hooks.
#
# Git does not track hooks, so every clone needs this once:
#   ./scripts/install_hooks.sh
#
# It wires the commit-msg hook, which rejects a `Co-Authored-By:` trailer
# (AGENTS.md hard rules). Bypass a single commit with `git commit --no-verify`.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$REPO_ROOT"

chmod +x scripts/git-hooks/commit-msg
git config core.hooksPath scripts/git-hooks
echo "✅ core.hooksPath -> scripts/git-hooks (commit-msg: no Co-Authored-By trailers)"
echo "   Bypass once with: git commit --no-verify"
