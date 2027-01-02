# Workaround: zuraffa_codegen dev.75 generated smoke_test.dart kill test is red (typed-Result template bug)

- **Why:** The checked-in tree is on zuraffa_core 8.0.0-dev.72 (the
  `source:zuraffa_core@8.0.0-dev.72` header of `test/smoke_test.dart`), and this
  PR does not re-emit the facade to dev.75 (the facade stays on dev.72 per
  #2715). On dev.72 the generated kill test asserts `throwsA(isA<StateError>())`
  (smoke_test.dart:39/62) against a dev.72 core that throws, so it is not the
  red case. The reported mismatch — a dev.75 emit whose kill test asserts
  `throwsA(StateError)` while dev.75 core's `ZfaTaskRunner.runOrResume` returns a
  typed `Result<O, AppFailure>` instead of throwing — is zuerg #2700 and is NOT
  present in this tree. Generator issue for the dev.75 template bug:
  arrrrny/zuraffa_codegen#2700.
- **What:** No hand-edit of the generated `test/smoke_test.dart` (generated-file
  rule / STOP-ON-ROADBLOCK: do not patch around the zfa/codegen misfire). On the
  current dev.72 tree the generated file is committed as emitted and there are NO
  inline `WORKAROUND(...)` markers and no skips — the kill test is not red on
  dev.72. The facade `lib/` is byte-locked clean via `zfa self-host verify
  --strict`; the two hand-written tests (`durable_lease_and_refresh_test.dart`,
  `world_differential_gate_test.dart`) are at their dev.72 state as of this PR
  (this PR does not update them) — the earlier claim they were "updated to the
  dev.75 typed-Result / 3-world API" describes reported/future dev.75 behavior,
  not the checked-in tree. This workaround applies only if and when a dev.75
  re-emit lands with the zuerg #2700 template bug.
- **Opened issue:** https://github.com/arrrrny/zuraffa_codegen/issues/2700
- **Proper implementation plan:** Update the zuraffa_codegen smoke kill template to assert the typed-Result failure (`isErr` / `Err`) consistent with the rest of the generated file, re-release, and re-emit; then the generated `smoke_test.dart` kill test goes green and this workaround is removed.
- **Exit criteria:** zuraffa_codegen emits the typed-Result kill assertion; a dev.75 re-emit regenerates a green `test/smoke_test.dart`; remove this `.workarounds` entry and any inline marker.
