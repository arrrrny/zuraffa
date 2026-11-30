# Chore #2264 — lock the zuraffa v8 DAG on the zorphy 100% mutation gate (#415)

Issue: https://github.com/arrrrny/zuraffa/issues/2264

## What was asked

Add the 100% mutation gate (`arrrrny/zorphy#415`) as an explicit `Depends on:`
edge on the zuraffa v8 DAG root, so no v8 work starts before `zorphy
3.0.0-dev.10` ships with a 100% mutation sweep.

This is a **metadata-only** chore: the deliverable is the set of GitHub issue
bodies whose machine-readable `Depends on:` line gains the
`arrrrny/zorphy#415` edge. No runtime/source code changes are involved. This
record is committed so the change has a reviewable artifact (the repo's
`.specify/chores/` directory is gitignored, so the record lives here).

## Preconditions (verified)

All three zorphy blockers are already CLOSED (landed):

- `arrrrny/zorphy#392` — 100% TDD gate — CLOSED
- `arrrrny/zorphy#397` — publish `3.0.0-dev.10` — CLOSED
- `arrrrny/zorphy#415` — 100% mutation gate — CLOSED

## Audit method

```
gh issue list --repo arrrrny/zuraffa --state open --limit 200 --json number,body
```

Select every issue whose body has a machine `Depends on:` line containing
`zorphy#392` (the TDD-gate lock) and ensure the same line also carries
`arrrrny/zorphy#415`.

## Edges added (this run)

| Issue | Title (short) | State | Change |
|-------|---------------|-------|--------|
| #2169 | feat(verify)!: delete plugins/tdd | open | `Depends on:` += `arrrrny/zorphy#415` |
| #2170 | [FLEET-V8-000] fleet DAG epic | open | `Depends on:` += `arrrrny/zorphy#415` |
| #2216 | refactor(transaction): hardened merge | open | `Depends on:` += `arrrrny/zorphy#415` |
| #2225 | chore(release): certify v8.0.0 | open | `Depends on:` += `arrrrny/zorphy#415` |
| #2250 | refactor(tdd): decompose god-objects | open | `Depends on:` += `arrrrny/zorphy#415` |
| #2259 | [EPIC] zuraffa_core re-found v8 | open | `Depends on:` += `arrrrny/zorphy#415` |
| #2260 | feat(core)!: extract zuraffa_core | closed | `Depends on:` += `arrrrny/zorphy#415` |

Already carried the edge before this run: #2264 (this issue).

## Acceptance criteria — result

- [x] Every open v8 issue whose `Depends on:` lists `arrrrny/zorphy#392` also
      lists `arrrrny/zorphy#415` (re-audited via `gh issue list --json body`).
- [x] zuraffa_core (#2260), the v8 epic (#2259), v8.0.0 certification (#2225),
      and the fleet DAG epic (#2170) all carry the #415 edge.

## Notes / out of scope

- #2216 and #2225 carry a pre-existing typo `arrrrrny` (five r's) on their
  `#392` token. That is unrelated to this chore and was left untouched; the
  `#415` edge added here uses the correct `arrrrny` spelling.
- The optional `arrrrny/zorphy#397` (dev.10 publish) edge mentioned in the
  issue body is not required by the acceptance criteria and was not added.