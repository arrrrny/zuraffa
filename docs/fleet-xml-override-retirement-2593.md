# Fleet xml override retirement — issue #2593

Removed the committed `dependency_overrides: xml: 7.2.0` entry from every
`zuraffa_*` repository that carried it, across the fleet. The blocker was the
abandoned `minio` (xml 6.4.2 floor); the fleet's maintained fork `zuraffa_minio`
(allows xml ^7) is what lets xml resolve to 7.2.0 naturally, so no override is
needed and none is re-injected here.

## Result (all 23 repos, default branch, every pubspec.yaml incl. workspace sub-packages/examples)

- **17 repos fixed** (xml 7.2.0 override removed, xml 7.2.0 resolves
  transitively, `dart analyze --fatal-infos` clean), fast-forward pushed to
  `master` per the fleet convention. The removals were made by hand (surgical
  manual edits, as the PR description says): neither
  `scripts/update_fleet.sh` nor `scripts/fleet_pubspec_tool.py` removes an
  override — they only write xml at their default version on mono-version
  alignment — and `zuraffa_browser` is outside `FLEET_REPOS`, so no script
  produced these commits; each was pushed directly rather than by that script.
  On `zci manifest-check`: all 17 are free of the xml override, but
  zuraffa_browser still reports its pre-existing non-xml kernel violations
  (see below; app-exempt under `--profile app`, out of scope):
  ui 0bb35c7b, storage fb145c5, graphql ee421c2, agent 1e76ae3,
  code_editor f16a988, purchase 9bad6b3, subscriptions 33e5f52,
  notifications 0c37d05, file_picker b3e47e2, intents f9172b5,
  observability 4ae01dd, dashboard bc8a3ec, ffi 5dd260a, ocr 99089d9,
  markdown 57a76c9, tui f3f2162, browser 875fc432.
- **6 already clean** (no xml override ever): vendure, minio, session,
  auth, permissions, wasm. (The issue's "23" was slightly imprecise — these
  6 did not carry the xml: 7.2.0 override.)

Definitive check: `grep` across every `pubspec.yaml` (root + sub) on `master`
for all 23 repos returns **0** `xml: 7.2.0` override entries.

## manifest-check (kernel) — the retired xml override is gone on all 23
Ran `zci manifest-check --profile kernel` on every one of the 23 repos on
2026-12-25. The committed `xml: 7.2.0` override is gone from all 23; this
section records the real per-repo kernel result, covering all 23. 20 repos are
fully clean: zuraffa_graphql, zuraffa_vendure, zuraffa_agent, zuraffa_auth,
zuraffa_permissions, zuraffa_purchase, zuraffa_subscriptions,
zuraffa_notifications, zuraffa_file_picker, zuraffa_intents, zuraffa_minio,
zuraffa_storage, zuraffa_observability, zuraffa_dashboard, zuraffa_ffi,
zuraffa_wasm, zuraffa_ocr, zuraffa_markdown, zuraffa_code_editor, zuraffa_tui.
The other 3 carry pre-existing, non-xml kernel violations — unrelated to the
xml override, out of scope, not fixed (per the "do not fix unrelated code"
rule):
- zuraffa_ui: 1 violation — `playground/pubspec.yaml`: workspace member
  'playground' at '1.0.0+1' out of lockstep with '8.0.0-dev.63'.
- zuraffa_session: 1 violation — `lib/src/v8/session_failure.dart`: banned
  symbol 'UnauthorizedFailure'.
- zuraffa_browser: 5 violations — the committed `dependency_overrides` block
  (its non-xml `apple_translation` path pin, kept per the issue's separate
  "plus"; app-exempt under `--profile app`, and not the xml override) and the
  `zuzu-override-of-pubdev-package` registry rule, plus banned
  `package:get_it` symbols in `lib/src/subscription/purchase_store_wiring.dart`,
  `lib/src/app/bootstrap.dart` and `test/subscription/purchase_store_wiring_test.dart`.

## Follow-up (out of scope for this issue — recommended, not done here)
`scripts/update_fleet.sh` / `scripts/fleet_pubspec_tool.py` still inject
`dependency_overrides: xml: <ver>` on every mono-version alignment. Retiring
that at the source (so the fleet stops re-creating the override) is the
follow-up; this issue scoped to the currently-committed overrides across the
23 repos, which are now clean.
