---
name: speckit-tdd-verify
description: Audit the change by delegating to the deterministic zfa verify pass
  (contract-seam discovery + verify.v1 receipt); the LLM interprets the receipt and
  drives remediation
compatibility: Requires spec-kit project structure with .specify/ directory
metadata:
  author: d0whc3r
  source: extension:tdd
---

# Tdd Verify Skill

# Verify (zfa-verify-delegating)

Audit the change's contract surface and test discipline. When this project is
zuraffa-wired, the pass is **deterministic** — dispatch to `zfa verify`
(issue #2169). It discovers the v8 contract seams (`@ZorphyIntent`
archetypes, `.fromWire` decode constructors, `zuraffa_ui`/`skin`
`contractId`s, and `ZfaSignal` leak seams) and writes one `verify.v1`
receipt to `.zfa/receipts/verify.v1.json`. The run is a pure function of the
tree — no wall-clock, no host load — so the receipt is reproducible.

## User Input

```text
$ARGUMENTS
```

Accept: `--no-tasks` (don't append remediation tasks on FAIL).

## Step 0 — Engine detection

```bash
zfa --version 2>/dev/null && test -f .zfa.json && echo "ZFA_OK" || echo "ZFA_MISSING"
```

- `ZFA_OK` → Step 1
- `ZFA_MISSING` → fall back to the original LLM-guided audit

## Step 1 — Dispatch to zfa

```bash
zfa verify --json 2>&1
```

## Step 2 — Interpret the receipt

`zfa verify` writes `.zfa/receipts/verify.v1.json` and prints a summary.

### Receipt written (exit 0)

Report the seam counts (intents / fromWire / contractIds / signals) and the
receipt path. The contract surface is accounted for; the receipt is the
evidence.

### Non-zero exit

The pass could not write a receipt. Report the error verbatim; this is an
infrastructure problem, not a finding.

## Step 3 — Remediation loop (when a seam is unexpected)

1. Inspect the receipt for seams that should not exist (e.g. a `.fromWire`
   declared under `domain/`, a `bool` behavior flag without
   `@ZorphyDomainBool()` — see `lib/src/proof/boundary_hygiene_auditor.dart`).
2. Append remediation tasks to `tasks.md` (one per finding).
3. Drive them through `/speckit.tdd.run`.
4. Re-run `zfa verify`.
5. Cap: 3 remediation passes; report the receipt each pass.

## Fallback Path (non-zuraffa projects)

Run the original LLM-guided audit: check test-first evidence in git history,
red-phase evidence in the cycle log, the test-smell rubric, mutation testing
on changed files, and acceptance-criteria coverage; write a verification
report with the verdict and remediation tasks.