---
name: speckit-tdd-run
description: Drive the red-green-refactor loop one behavior at a time (LLM-guided);
  write one failing test, prove it red for the right reason, make it green with the
  smallest change, refactor while green, record evidence, tick the task, repeat
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: d0whc3r
  source: extension:tdd
---

# Tdd Run Skill

# TDD Run (LLM-guided red-green-refactor)

Drive every behavior in the feature's test list through
red → green → refactor. The loop is LLM-guided: the agent writes the failing
test, proves it red, makes it green with the smallest change, and refactors
while green. (Issue #2169 removed the `zfa tdd` engine; the deterministic
`zfa verify` is an evidence/audit pass, not the loop driver — see
`/speckit.tdd.verify`.)

## User Input

```text
$ARGUMENTS
```

Accept: `all` (default), a behavior id, or `resume`.

## Step 0 — Resolve the feature

Standard resolution: input → `.specify/feature.json` → prerequisites script.
Set `FEATURE_SLUG` and the feature dir. Read `tdd/test-list.md`.

## Step 1 — Pick the next behavior

The next PENDING behavior from `tdd/test-list.md` (or the named id, or the
first not-done behavior on `resume`).

## Step 2 — Red

Write ONE failing test for the behavior in the repo's existing test layout.
Run it and confirm it fails FOR THE RIGHT REASON (the behavior is missing, not
a typo or a broken fixture). Keep the red command + failure line.

## Step 3 — Green

Make the smallest change that turns that test green. Re-run the same test.
Keep the green output.

## Step 4 — Refactor

While green, remove duplication / clarify names. Re-run the test after each
refactor step. Never change behavior while refactoring.

## Step 5 — Record evidence and tick

Record the red→green evidence in `tdd/cycle-log.md`, tick the matching
`[behavior: <id>]` task in `tasks.md`, then return to Step 1 for the next
behavior.

## Stop rules

- If a behavior's test cannot be made to assert the behavior, STOP and report
  it — do not weaken the test to manufacture a green.
- If the suite is red for a reason you did not cause, say so and do not "fix"
  unrelated code to get green.
- Never batch: one behavior red→green→refactor at a time, evidence each.