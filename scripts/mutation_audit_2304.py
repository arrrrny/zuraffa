#!/usr/bin/env python3
"""Real mutation audit for issue #2304 (standard behavioral Service -> Provider
adapters under lib/src/data/providers/).

Same contract as scripts/mutation_audit_1417.py and `zfa tdd verify`
(FR-014..FR-023):
  1. baseline: the contract suite must be GREEN before any mutation;
  2. one mutant at a time, applied in place via a verified single-count literal
     substitution;
  3. KILLED = the suite fails (non-zero exit) under the mutant;
  4. SURVIVED = the suite stays green (a weak test -- the audit fails);
  5. the original file is restored after EVERY mutant and verified by sha256 at
     the end (FR-021: restore before returning).

Every provider file under lib/src/data/providers/ carries at least one mutant,
so a 100% kill score demonstrates the contract suite pins every driver's
normal operation, cooperative cancellation/deadline checks, and typed
AppFailure error mapping.
"""
import hashlib
import os
import pathlib
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parents[1]
PROVIDERS = REPO / "lib/src/data/providers"
TEST_CMD = [
    "dart", "test",
    "test/data/providers/standard_services_contract_test.dart",
    "-j", "1",
]

# (mutant id, file name, literal old, literal new, expected occurrence count)
MUTANTS = [
    # --- provider_context_guard.dart -------------------------------------
    ("G01 cancellation check never fires",
     "provider_context_guard.dart",
     "if (cancellation.isCancelled) {", "if (false) {", 1),
    ("G02 deadline check never fires",
     "provider_context_guard.dart",
     "if (deadline != null && deadline.isExpired) {", "if (false) {", 1),
    ("G03 arbitrary error not mapped via AppFailure.from",
     "provider_context_guard.dart",
     "throw AppFailure.from(error, stackTrace);",
     "throw AppFailure.cancelled(message: 'mutant');", 2),
    # --- system_clock_provider.dart --------------------------------------
    ("S01 elapsed ignores the monotonic source (always zero)",
     "system_clock_provider.dart",
     "return Result.success(runGuarded(ctx, _elapsed));",
     "return Result.success(Duration.zero);", 1),
    ("S02 nowMs returns constant zero",
     "system_clock_provider.dart",
     "runGuarded(ctx, () => _clock().millisecondsSinceEpoch)",
     "runGuarded(ctx, () => 0)", 1),
    # --- virtual_clock_provider.dart -------------------------------------
    ("V01 now() not UTC",
     "virtual_clock_provider.dart",
     "isUtc: true", "isUtc: false", 1),
    ("V02 nowMs returns constant zero",
     "virtual_clock_provider.dart",
     "() => _clock.nowMs", "() => 0", 1),
    # --- uuid_v7_provider.dart -------------------------------------------
    ("U01 empty prefix still prepends dash",
     "uuid_v7_provider.dart",
     "if (prefix.isEmpty) {", "if (false) {", 1),
    ("U02 prefix dropped from id",
     "uuid_v7_provider.dart",
     "return '$prefix-$id';", "return id;", 1),
    # --- deterministic_id_provider.dart ----------------------------------
    ("D01 generate does not advance counter",
     "deterministic_id_provider.dart",
     "() => 'id-$_seed-${_counter++}'",
     "() => 'id-$_seed-${_counter}'", 1),
    ("D02 generateWithPrefix does not advance counter",
     "deterministic_id_provider.dart",
     "final current = _counter++;", "final current = _counter;", 1),
    # --- sha256_crypto_provider.dart -------------------------------------
    ("C01 sha256Hex returns raw input",
     "sha256_crypto_provider.dart",
     "sha256.convert(utf8.encode(input)).toString()", "input", 1),
    ("C02 sha256Base64 hashes nothing",
     "sha256_crypto_provider.dart",
     "base64Encode(sha256.convert(utf8.encode(input)).bytes)",
     "base64Encode(utf8.encode(input))", 1),
    # --- map_i18n_provider.dart ------------------------------------------
    ("I01 setLocale is a no-op",
     "map_i18n_provider.dart",
     "_locale = locale;", "_locale = _locale;", 1),
    ("I02 regional (tag) table never consulted",
     "map_i18n_provider.dart",
     "if (tagMessages != null && tagMessages != languageMessages) {",
     "if (false) {", 1),
    ("I03 resolved value ignores lookup (always key)",
     "map_i18n_provider.dart",
     "var resolved = primary ?? key;", "var resolved = key;", 1),
    # --- memory_clipboard_provider.dart ----------------------------------
    ("M01 copy stores nothing",
     "memory_clipboard_provider.dart",
     "_value = text;", "_value = null;", 1),
    ("M02 clear leaves stale value",
     "memory_clipboard_provider.dart",
     "_value = null;", "_value = 'mutant';", 1),
    # --- platform_env_device_provider.dart -------------------------------
    ("P01 info returns a mutated device",
     "platform_env_device_provider.dart",
     "() async => _info",
     "() async => const DeviceInfo(platform: 'mutant', osVersion: '', "
     "model: '', appVersion: '', locale: '')", 1),
    # --- store_session_provider.dart -------------------------------------
    ("SS01 create/get surface failure instead of success",
     "store_session_provider.dart",
     "return Result.success(session);",
     "return Result.failure(AppFailure.cancelled(message: 'mutant'));", 2),
    ("SS02 clear inverts its removed verdict",
     "store_session_provider.dart",
     "return Result.success(removed);",
     "return Result.success(!removed);", 1),
]


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def run_tests() -> bool:
    proc = subprocess.run(
        TEST_CMD, cwd=REPO, capture_output=True, text=True, timeout=300
    )
    return proc.returncode == 0


def main() -> int:
    print("=== Baseline (no mutation) ===")
    if not run_tests():
        print("BASELINE RED -- the audit refuses to run a red suite.")
        return 2
    print("baseline: GREEN")

    originals = {}
    digests = {}
    for _, fname, _, _, _ in MUTANTS:
        if fname not in originals:
            data = (PROVIDERS / fname).read_bytes()
            originals[fname] = data
            digests[fname] = sha256(data)

    results = []
    failed = []
    for mutant_id, fname, old, new, expected in MUTANTS:
        target = PROVIDERS / fname
        text = originals[fname].decode("utf-8")
        found = text.count(old)
        if found != expected:
            print(
                f"{mutant_id}: SKIP -- literal matched {found}x "
                f"(expected {expected}); file drifted?"
            )
            failed.append(mutant_id)
            continue

        mutated = text.replace(old, new, expected)
        # Stage the mutant in a temporary sibling first, then install it
        # atomically inside the cleanup-protected block: a staging-write
        # failure leaves the original target byte-identical, and the finally
        # below restores the original after the test run regardless.
        staged = target.with_name(target.name + '.mutant-tmp')
        staged.write_bytes(mutated.encode("utf-8"))
        try:
            os.replace(staged, target)
            killed = not run_tests()
        finally:
            target.write_bytes(originals[fname])  # restore BEFORE judging
            if staged.exists():
                staged.unlink()

        status = "KILLED" if killed else "SURVIVED"
        results.append((mutant_id, status))
        print(f"{mutant_id}: {status}")
        if not killed:
            failed.append(mutant_id)

    restored = all(
        sha256((PROVIDERS / fname).read_bytes()) == digests[fname]
        for fname in originals
    )
    print(f"\nRestoration verified: {restored}")

    killed_n = sum(1 for _, s in results if s == "KILLED")
    print(
        f"\nMutants: {len(results)}  Killed: {killed_n}  "
        f"Survived: {len(results) - killed_n}  Timeouts: 0"
    )
    if not restored:
        print("FATAL: a target file was not restored byte-identically!")
        return 3
    if failed:
        print("AUDIT: FAIL -- survivors or unmatched patterns:")
        for f in failed:
            print(f"  - {f}")
        return 1
    print("AUDIT: PASS -- 100% of mutants killed across every provider file")
    return 0


if __name__ == "__main__":
    sys.exit(main())