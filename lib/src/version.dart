/// Version constants for the `zuraffa` facade.
///
/// Kept in lockstep with the `version:` in `pubspec.yaml` and the
/// `zuraffa_core` kernel line (arrrrny/zuraffa#2257). `scripts/publish.sh`
/// refuses to publish when the two disagree — the 6.2.x releases shipped that
/// drift — so this file is the publishable version's second source of truth.
library;

/// The package version of `zuraffa` (prerelease line `8.0.0-dev.N`).
///
/// Spelled `version` because `scripts/publish.sh` extracts this constant by
/// matching the assignment text; a differently NAMED constant reads as drift
/// and stops the release, and a doc comment that repeats the pattern verbatim
/// is itself matched (measured: the gate read the comment as the version).
const String version = '8.0.0-dev.19';

/// The same value under the name the rest of the fleet uses.
const String packageVersion = version;
