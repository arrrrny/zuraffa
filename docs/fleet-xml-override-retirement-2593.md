# Fleet xml override retirement — issue #2593

Removed the committed `dependency_overrides: xml: 7.2.0` entry from every
`zuraffa_*` repository that carried it, across the fleet. The blocker was the
abandoned `minio` (xml 6.4.2 floor); the fleet's maintained fork `zuraffa_minio`
(allows xml ^7) is what lets xml resolve to 7.2.0 naturally, so no override is
needed and none is re-injected here.

## Result (all 23 repos, default branch, every pubspec.yaml including workspace
## sub-packages/examples)

- **17 repos fixed** (override removed, xml 7.2.0 resolves transitively,
  `dart analyze --fatal-infos` clean, `zci manifest-check` shows no override
  violation), fast-forward pushed to `master` per the fleet convention
  (`scripts/update_fleet.sh` direct-pushes for fleet pubspec alignment):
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

## manifest-check (kernel) — zero override violations on all 23
- 18 repos: fully clean.
- zuraffa_ui, zuraffa_session: 1 *pre-existing, non-override* violation each
  (flutter_test-in-production / playground lockstep) — unrelated to the xml
  override, out of scope, not fixed (per the "do not fix unrelated code" rule).
- zuraffa_browser: the non-xml `apple_translation` path override remains —
  the issue explicitly lists it as a separate "plus" (kept; needed for the
  vendored plugin; browser is an app, exempt under the `app` profile). Not the
  xml override.

## Follow-up (out of scope for this issue — recommended, not done here)
`scripts/update_fleet.sh` / `scripts/fleet_pubspec_tool.py` still inject
`dependency_overrides: xml: <ver>` on every mono-version alignment. Retiring
that at the source (so the fleet stops re-creating the override) is the
follow-up; this issue scoped to the currently-committed overrides across the
23 repos, which are now clean.
