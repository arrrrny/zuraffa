# v7 → v8 Migration Codemod

Issue [#2168](https://github.com/arrrrny/zuraffa/issues/2168) (ZFA-021) ships a
compilable v7→v8 migration codemod and a representative upgrade corpus. The
deliverable is **not** token renaming: a representative v7 application is
migrated by a span-based codemod that preserves comments and unrelated
serializers, and any construct it cannot prove type-safe is emitted as an
explicit manual-migration item rather than rewritten into uncompilable code.

## Usage

```bash
# Report what would change (writes nothing)
dart run bin/migrate_v8.dart <projectDir> --dry-run

# Apply the migration in place
dart run bin/migrate_v8.dart <projectDir>

# Machine-readable report
dart run bin/migrate_v8.dart <projectDir> --json
```

Exit codes:

| Code | Meaning |
|------|---------|
| `0`  | Migration applied; no manual items remain. |
| `2`  | Migration applied; manual items remain (see report). |
| `64` | Bad arguments. |
| `66` | `<projectDir>` is not a directory. |

The codemod scans `lib/**/*.dart` by default.

## Transformations

| v7 construct | v8 target | Automatic? |
|--------------|-----------|------------|
| `BackgroundUseCase<T, P>` | `UseCase<T, P>` with context-last `execute(P, ZfaContext)` | yes |
| `StreamUseCase<T, I>` | `WatchUseCase<I, T>` (`read` + `execute` on `(I, ZfaContext)`) | yes |
| standalone `mockMap` | `ZfaStore.backend<T>()` + `MockScenarioPolicy` | flagged |
| `Presenter` / controller shape | `ZfaController` + typed `dispatch(ZorphyIntent, ZfaContext)` | flagged |
| `UseCaseHook` / `EngagementHook` | typed onion `ZfaMiddleware` / `MiddlewarePipeline` | flagged |
| DI reaction wiring | `ZfaReaction` / `ZfaReactionBus` | flagged |
| Zorphy annotation / preset | Zorphy v3 migration path | delegated |

Legacy Zorphy annotation/preset conversion is **delegated** to the completed
Zorphy v3 migration path — this codemod never rewrites Zorphy archetypes.

### Guarantees

- **Idempotent** — a second run over an already-migrated tree changes nothing.
- **Dry-run safe** — `--dry-run` reports changes without writing any file.
- **Conservative** — constructs that cannot be proven type-safe become manual
  items naming file, span, reason, and exact target API; never uncompilable
  code.
- **Comment/serializer preserving** — comments and unrelated `fromJson`
  serializers are left intact.

## Representative corpus

`test/migration/fixtures/v7_representative_app/` is a pre-migration v7
application exercising:

- entity / value / sealed hierarchies (`entities/product.dart`);
- cross-file inherited `id` (`entities/user.dart`);
- remote and mock data sources (`data/`);
- sync and watch use cases (`usecases/`);
- hooks (`hooks/`);
- retry-unsafe intents (`usecases/charge_order_usecase.dart`);
- DI reaction wiring (`di/`);
- custom serializers (`fromJson`);
- a presenter shape needing manual `ZfaController` migration (`presenters/`).

The corpus is exercised by `test/migration/v8_corpus_test.dart`, which copies
it to a temp dir (so the fixture stays a pristine rollback source), runs the
codemod, and asserts dry-run safety, apply, idempotence, and rollback.

## Rollback

Because the codemod never mutates the fixture under `test/`, the original v7
bytes are always available to restore a migrated tree. For a real project,
commit the pre-migration tree (or branch) before running `--apply`.

## Manual-migration report

Every manual item names:

- **file** — project-relative path;
- **span** — 1-based start line;
- **reason** — why the codemod refused;
- **target API** — the exact v8 surface to migrate to.

Example:

```
! lib/presenters/product_presenter.dart:9 — Presenter/controller shape
  ProductPresenter cannot be proven type-safe by the codemod
  (target: ZfaController + typed dispatch(ZorphyIntent, ZfaContext))
```
