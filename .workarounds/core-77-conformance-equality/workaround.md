# Workaround: zuraffa_core 8.0.0-dev.77 conformance suite `==`-on-Map false negative

- **Slug**: `core-77-conformance-equality`
- **Opened**: 2027-01-02
- **Issue**: https://github.com/arrrrny/zuraffa_core/issues/918

## Why (misfire + root cause)
zuraffa_core 8.0.0-dev.77's shared conformance suite (`lib/src/testing/conformance/store_adapter_suite.dart`)
looks the batch read-back entity up with `==` on the principal key:
`adapter.descriptor.zfaPrincipalKeyOf(e) == adapter.descriptor.zfaPrincipalKeyOf(entity)`.
`zfaPrincipalKeyOf` returns a `Map`; `Map` does not override `==`, so this is reference
identity and is false for equal-content keys. The correct facade adapter stores/patches the
entity correctly (probe-proven; the facade's own batch flush-failure path and the FileWal
batch case pass), but the suite's lookup throws `StateError: No element` — a false negative
in the CORE harness, not the facade. The `.72` suite compared via `.toString()` (still present
as `_sortedByKey` in the `.77` file); this one lookup regressed to `==`.

## What (exact files / symbols changed)
- Added facade-owned corrected conformance vendor:
  `test/repository/conformance_vendor_2728/store_adapter_suite.dart` (core suite verbatim +
  the one `==`→`.toString()` value-comparison fix + facade-owned runner
  `runStoreAdapterConformanceSuite2728`) and the 6 verbatim part files.
- `test/repository/store_bound_repository_proof_test.dart`: conformance group now calls the
  vendor runner `vendor_suite.runStoreAdapterConformanceSuite2728<Listing>` with the core
  harness (instead of core's `runStoreAdapterConformanceSuite`). The facade library is
  unchanged by this workaround (test-only).

## Proper implementation plan
Fix the `==`→value comparison in zuraffa_core's `store_adapter_suite.dart` (issue #918),
publish a `.77` patch or `.78`, then remove this vendor and point the proof test back at
core's `runStoreAdapterConformanceSuite`.

## Exit criteria
1. zuraffa_core publishes a build with the fixed lookup (`.toString()`/deep key equality).
2. Delete `test/repository/conformance_vendor_2728/` and the `WORKAROUND` markers.
3. Point the proof test conformance group back to core's `runStoreAdapterConformanceSuite`.
4. Re-run the proof test green with the core suite directly (no vendor).
