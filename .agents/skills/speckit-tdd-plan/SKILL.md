---
name: speckit-tdd-plan
description: Derive the feature's test list from spec.md and plan.md (LLM-guided) —
  outer acceptance behaviors and inner unit behaviors, each traced to its criterion
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: d0whc3r
  source: extension:tdd
---

# Tdd Plan Skill

# TDD Plan (LLM-guided derivation)

Turn this feature's specification into a **test list**. Derivation is
LLM-guided: read the spec and plan, extract acceptance criteria as outer-loop
behaviors and functional requirements as inner-loop unit behaviors, trace each
to its criterion, and write the test list. (Issue #2169 removed the
`zfa tdd plan` engine; the deterministic `zfa verify` is an evidence/audit
pass, not the planner — see `/speckit.tdd.verify`.)

## User Input

```text
$ARGUMENTS
```

## Step 0 — Resolve the feature

- Feature directory from the input argument, or
- `.specify/feature.json` → `feature_directory`, or
- `check-prerequisites.sh --json --paths-only`

Set `FEATURE_DIR` to the resolved feature directory (e.g.
`specs/003-user-auth`, `.specify/bugs/<slug>`, or an absolute path) and
`FEATURE_SLUG` to its directory name for reporting. Write
`feature_directory` to `.specify/feature.json` if not already pinned.

## Step 1 — Derive the test list

Read `FEATURE_DIR/spec.md` and `FEATURE_DIR/plan.md`, then write
`FEATURE_DIR/tdd/test-list.md`:

1. **Outer behaviors** — one per acceptance criterion (user-visible,
   end-to-end). Trace each to its AC id.
2. **Inner behaviors** — one per functional requirement (unit-level).
   Trace each to its FR id.
3. Each behavior gets a stable id, a one-line statement, and its trace.
4. Seed `FEATURE_DIR/tdd/cycle-log.md` with a baseline entry if absent.

## Step 2 — Sync tasks.md

Update `tasks.md` so every behavior has its test task **before** its
implementation task, and mark test tasks mandatory:

1. For each PENDING behavior, ensure a task exists with a `[behavior: <id>]`
   marker; insert before the corresponding implementation task if missing.
2. Mark behavior tasks as mandatory (never skippable).
3. Preserve existing task ids, checkbox states, and format.

## Step 3 — Report

Report: test-list path, acceptance/unit behavior counts, how many trace to
FRs vs ACs, and tasks inserted/reordered in tasks.md.

## Notes

- Never invent requirements: every behavior traces to a real AC or FR.
- Artifacts (test-list.md, cycle-log.md) live beside the resolved spec —
  inside a bug directory for a bug, never under `specs/`.