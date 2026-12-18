# Local CI with `zuraffa_ci`

A Zuraffa app's CI is one pinned caller of a reusable workflow, and
`zuraffa_ci` replays that same workflow on your machine. The local gate and the
GitHub gate are the same file by construction: the adapter parses the
repository's GitHub workflows at run time, expands the job graph, and runs the
same commands in the same working directories - so a green local run means
the runnable commands CI will run on this OS already passed, with no GitHub
Actions budget spent.

`zuraffa_ci` installs two entrypoints that share one dispatcher:
`local_ci` and `zci`.

## One-time setup

```sh
dart pub global activate zuraffa_ci   # installs local_ci and zci into $HOME/.pub-cache/bin
```

Keep `$HOME/.pub-cache/bin` on `PATH`. `zci init` and `zci hooks` need an
engine of `1.1.0` or newer:

```sh
zci version --satisfies '^1.1.0'   # exit 0 satisfied, 1 not, 2 usage
```

## Adopt it in one command

```sh
cd my_app
zci init --profile app --ref <sha-or-tag>              # the smallest gated set
zci init --profile app --ref <sha-or-tag> --mutation   # plus a seeded mutation-scope.xml
```

`init` never guesses the workflow ref: pass `--ref`, or export
`ZCI_WORKFLOW_REF`. Pin a tag or a sha - a caller with no pin is refused rather
than defaulted to a moving branch.

It writes the smallest set that makes a repository gated:

| File | Role |
| --- | --- |
| `.github/workflows/ci.yml` | a 10-15 line caller of the fleet's reusable workflow for the profile, pinned to the ref |
| `scripts/local_ci.sh` | the local gate adapter |
| `scripts/zci_engine.sh` | the activation contract: activates the pin when the global engine does not satisfy it, and fails with the remedy instead of running a stranger |
| `hooks/pre_commit.sh` | hooksman source: staged format/analyze plus the manifest contract |
| `hooks/pre_push.sh` | hooksman source: the stacked-PR integrity guard |
| `scripts/install_hooks.sh` | installs the hooks |
| `mutation-scope.xml` (with `--mutation`) | seeded by `zmutation_gate init` |

### Profiles

| Profile | Reusable workflow |
| --- | --- |
| `kernel`, `ecosystem-dart` | `reusable-dart.yml` |
| `ecosystem-flutter` | `reusable-flutter.yml` |
| `federated-plugin` | `reusable-federated-plugin.yml` |
| `app` | `reusable-zuraffa-app.yml` (v8 app gate: a headless pure-Dart lane plus a macOS Flutter lane) |

The reusable workflows live in `arrrrny/zuraffa_ci/.github/workflows/`.

## Run it

```sh
./scripts/local_ci.sh --plan    # the job graph and its cost hints, nothing runs
./scripts/local_ci.sh          # every pull_request job
./scripts/local_ci.sh --json   # the machine-readable report
```

Useful flags (on `zci`/`local_ci`):

- `--diff-only [--before <commit>]` - grade only the files the diff touches.
- `--merge-with origin/master` - run against the merged result in a throwaway worktree.
- `--parallel <n>` - jobs at once, each in its own worktree (`--optimal` sizes it to the host).
- `--test-concurrency 2` - cap a bare `dart test` / `flutter test`; the shared-host fleet cap is 2.
- `--run-off-platform` - also run jobs whose `runs-on:` names another OS.
- `--include-mutation` - also run the mutation sweeps (hours).
- `--timeout`, `--idle-timeout`, `--min-free-mb` - step ceiling, silence watchdog, disk guard.

### Exit codes

| Code | Meaning |
| --- | --- |
| `0` | every runnable step passed (a job may still be `PARTIAL` when a step could not be reproduced locally) |
| `1` | a step failed - a step killed by `--timeout` is a failure, never a pass |
| `2` | configuration or usage error: bad arguments, not a git repository, no matching workflow, an empty plan |
| `3` | inconclusive: every matching job targeted another OS, so nothing ran |
| `4` | inconclusive: the run stopped without a verdict (idle watchdog or disk guard) |

## On macOS hosts

A job declared `runs-on: ubuntu-latest` reports
`INCONCLUSIVE-OFF-PLATFORM` by default on a Mac. Pass `--run-off-platform` to
run it natively: every verdict then carries the OS it was written for, and a
step that needs the other OS's tooling fails honestly instead of being skipped.

## Mutation adoption

Two prerequisites: `zuraffa_mutation_gate` in `dev_dependencies` (every
command below runs through it), and a `mutation-scope.xml` -
`zci init --ref <sha-or-tag> --mutation` seeds one with `zmutation_gate init`
(the ref is required here too unless `ZCI_WORKFLOW_REF` is set).

A source not listed in `mutation-scope.xml` is not mutated - the sweep never
sees it. Widen the scope one file at a time, only when its sweep is clean:

```sh
dart run zuraffa_mutation_gate:zmutation_gate \
  --run mutation-scope.xml --measure-weights mutation-weights.txt
```

The weights file is the measured mutant mass the shard partition reads; the
per-shard command is:

```sh
dart run zuraffa_mutation_gate:zmutation_gate \
  --run mutation-scope.xml --shard 1/4 --weights mutation-weights.txt \
  --out mutation-out/shard-1
```

`--mutation` on `local_ci` runs only that chain - census, shards and the
grader that consumes their reports, so a shard that silently swept nothing
cannot pass.

## Hooks

```sh
zci hooks install     # status / uninstall / run also exist; --force to replace
```

`zci hooks install` writes the integrity-only stubs: the pre-push stub runs
the stacked-PR integrity guard (`zci hooks run pre-push`).

The full gate lives in the `hooks/` sources `zci init` writes: the pre-commit
hook runs the staged format/analyze plus the manifest contract, and the
pre-push hook runs the stacked-PR integrity guard, then the full local gate
(`exec sh scripts/local_ci.sh`). Register them with `scripts/install_hooks.sh`
(hooksman when installed, `.git/hooks` otherwise).

## Beyond the gate

- `zci workspace format|analyze|test|all|pub-get|pub-upgrade [--packages <glob>]` - monorepo-wide passes.
- `zci coverage --min <percent> --lcov coverage/lcov.info` - the coverage floor.
- `zci manifest-check --profile <profile>` - the manifest contract alone.
- `zci publish-check --package <name[@version]> --enforce-lockfile` - the release gate.
- `zci janitor` - old workflow-artifact cleanup.

## Why the workflow stays the source of truth

The app workflow's `dogfood` job replays `analyze` and `test` through
`scripts/local_ci.sh` itself, naming its jobs explicitly so it cannot recurse.
A broken adapter fails CI, not just your laptop.

## zuraffa's own template

`templates/ci-app/scaffold.sh <app-dir>` (from a checkout of `arrrrny/zuraffa`)
installs a hand-maintained four-file variant - workflow, adapter,
`mutation-scope.xml`, `mutation-weights.txt` - for teams that want the files in
the repository rather than the one-command `zci init` path. Its full contract
is [`templates/ci-app/TEMPLATE.md`](../templates/ci-app/TEMPLATE.md).

## Troubleshooting

- **Every job `INCONCLUSIVE-OFF-PLATFORM`** - the host is the wrong OS for them; use `--run-off-platform`.
- **Exit 2 with an empty plan** - the workflow has no `pull_request` jobs, or `--workflow`/`--job` filtered everything out. `--list` shows what was found.
- **Exit 4** - a step went silent past `--idle-timeout` (it may be hung or waiting on something a local runner cannot supply), or free disk fell under `--min-free-mb`.
- **The engine floor refuses** - the message is the remedy: activate the pinned engine (that is what `scripts/zci_engine.sh` automates).
