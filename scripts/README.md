# Scripts Directory

This directory contains helpful scripts for common tasks related to the Zuraffa project.

## delete_tag.sh

A script to delete both local and remote Git tags by version number.

### Usage

```bash
./delete_tag.sh <version_number>
```

### Example

```bash
./delete_tag.sh 3.0.7
```

This will:
1. Delete the local tag `v3.0.7`
2. Delete the remote tag `v3.0.7` from the origin repository

### Notes

- The script automatically prepends "v" to the version number to form the tag name (e.g., `v3.0.7`)
- If the local tag doesn't exist, it will still attempt to delete the remote tag
- If the remote tag doesn't exist, it will show a message but won't fail
## publish_tooling_train.sh

Publishes the fleet tooling chain — `zuraffa_ci` → `zuraffa_mutation_test` →
`zuraffa_mutation_gate` — in dependency order with resolvability gates, then
refreshes the consumers (zuraffa_ci's own dev pins and the four zorphy
monorepo manifests) onto the just-published versions and proves they resolve
(`dart pub get` + `dart analyze` in each affected package).

The order is forced by resolution, not preference: a consumer's constraint
bump only resolves after the upstream publish is live on the registry.

### Usage

```bash
./publish_tooling_train.sh [--dry-run] [--only <stop>…] [--skip-consumers] [--no-commit] [--test]
```

- Each stop's release must be prepared first (version + CHANGELOG committed
  and pushed); the script runs the repo's own `scripts/release.sh production`.
- Stops: `ci`, `mutation-test`, `gate`, `consumers` (default: all, in order).
- `--dry-run` prints the whole plan and changes nothing.
- `--test` also runs each affected package's test suite during the consumer
  refresh (default: pub get + analyze only).

### Notes

- Versions already live on the registry are skipped; a local version BEHIND
  the registry aborts the run (pull master first).
- Consumer refreshes land as one `chore(deps): follow the tooling train`
  commit per repo, pushed to the current branch (`--no-commit` leaves the
  edits uncommitted).
