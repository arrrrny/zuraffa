#!/usr/bin/env bash
# commit-msg hook, registered by hooksman (`bash scripts/install_hooks.sh`).
#
# A commit carries no co-author trailer (AGENTS.md hard rules): a
# `Co-Authored-By:` trailer credits a second GitHub account on the commit,
# which is an attribution claim this repo does not make automatically.
#
# Git passes the message file as $1. Bypass one commit with
# `git commit --no-verify` (or HOOKSMAN=0 / SKIP=1).
set -euo pipefail

message_file="${1:?commit-msg hook: missing commit message file}"

if grep -qiE '^[[:space:]]*co-authored-by:' "$message_file"; then
  echo "commit-msg: Co-Authored-By: trailers are disabled in this repo." >&2
  echo "            Remove the trailer from the commit message (AGENTS.md hard rules)." >&2
  exit 1
fi
