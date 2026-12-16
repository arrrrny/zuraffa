# zuraffa app CI template

The standard CI for a Zuraffa app: analyze, test, and the sharded 100%
mutation gate, all replayable locally through `zuraffa_ci`. It is the app-sized
sibling of `templates/plugin-example/`.

## What it installs

| File | Role |
| --- | --- |
| `.github/workflows/ci.yml` | the workflow: `analyze` → `test` → `dogfood` → sharded `mutation` sweep → aggregate `mutation-gate` |
| `scripts/local_ci.sh` | the thin `zuraffa_ci` adapter: `dart pub global activate zuraffa_ci ^1.0.0`, then `exec local_ci "$@"` |
| `mutation-scope.xml` | the `mutation_test` scope skeleton (which sources are mutated) |
| `mutation-weights.txt` | the per-file mutant-mass table the shard partition reads |

## Install

From a checkout of `arrrrny/zuraffa`:

```sh
templates/ci-app/scaffold.sh <app-dir>
```

The copy step is all-or-nothing: it refuses when the app already carries any of
the four files (a dangling symlink counts as carried), and writes nothing in
that case. It stages every copy before touching the app, never replaces a file
that appears mid-copy, and refuses a destination directory that resolves
outside the app.

Then, in the app:

1. Add the dev dependencies the mutation chain runs:

   ```yaml
   dev_dependencies:
     zuraffa_mutation_gate: ^0.12.0
     mutation_test: ^1.8.1
   ```

2. Fill `mutation-scope.xml`. **A source not listed is not mutated** — the
   sweep never sees it, so its mutants are neither killed nor reported. Add one
   `<file>` entry per source the gate must defend, and point the `<command>` at
   the suite that covers them. Until at least one `<file>` exists, the two
   mutation jobs are skipped on purpose: a 100% gate over an empty scope reds
   every PR for no reason.

3. Measure the weights once the scope is real (a census sweep: no test runs,
   no source is written):

   ```sh
   dart run zuraffa_mutation_gate:zmutation_gate \
     --run mutation-scope.xml --measure-weights mutation-weights.txt
   ```

4. Run it:

   ```sh
   ./scripts/local_ci.sh --plan   # what CI would run, step by step
   ./scripts/local_ci.sh          # every pull_request job
   ```

## The workflow

- **`analyze`** — `dart pub get`, `dart format --set-exit-if-changed .`,
  `dart analyze --fatal-infos`.
- **`test`** — `dart test -j 2`. The concurrency cap is mandatory on the
  shared host: an uncapped suite has starved it before (forklift#176).
- **`dogfood`** — replays `analyze` and `test` through `scripts/local_ci.sh`,
  so the adapter itself is proven in CI. It names its jobs explicitly and
  cannot recurse.
- **`scope`** — reads `mutation-scope.xml` and reports whether it lists a
  source.
- **`mutation`** (matrix, skipped while the scope is empty) — one shard per
  matrix entry:
  `dart run zuraffa_mutation_gate:zmutation_gate --run mutation-scope.xml
  --shard <i>/4 --weights mutation-weights.txt --out mutation-out/shard-<i>`.
- **`mutation-gate`** (skipped while the scope is empty) — aggregates every
  shard artifact and grades the union against the whole scope, so a shard that
  silently swept nothing cannot pass:

  ```sh
  dart run zuraffa_mutation_gate:zmutation_gate \
    --aggregate-shards mutation-out --shards 4
  ```

The shard count lives in three places that must move together: the
`matrix.shard` list in the workflow, the `/4` denominator of the `--shard`
argument in the `mutation` job, and the `--shards` value of `mutation-gate`.
Four is a starting point; raise it as the scope grows.

## Verification checklist (all green before shipping)

- `./scripts/local_ci.sh --plan` exits 0 and lists the workflow's jobs.
- `dart run zuraffa_mutation_gate:zmutation_gate --run mutation-scope.xml
  --shard 0/4 --weights mutation-weights.txt` passes once the scope is real.
- The app's `dart analyze` is clean and its suite is green.

## Notes

- `dart format --set-exit-if-changed .` covers the whole tree. If a generated
  directory is not formatted, narrow the step to the paths you own
  (`dart format --set-exit-if-changed lib test`).
- `zuraffa_mutation_gate` is a 100% kill gate. Do not rely on it until the
  scope manifest is real; wire a source in only when its suite is.
- Generated outputs (`.zorphy.dart`, `.g.dart`, `.zfa.dart`) are excluded from
  the sweep by default: a survivor there is a generator defect, and the
  contract suites cover them.
- If the engine needs something it does not have, change `zuraffa_ci` /
  `zuraffa_mutation_gate` upstream instead of forking their logic here.
