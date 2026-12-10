/// Version constants for the `zuraffa` facade.
///
/// Kept in lockstep with the `version:` in `pubspec.yaml` and the
/// `zuraffa_core` kernel line (arrrrny/zuraffa#2257). `scripts/publish.sh`
/// refuses to publish when the two disagree — the 6.2.x releases shipped that
/// drift — so this file is the publishable version's second source of truth.
library;

/// The package version of `zuraffa` (prerelease line `8.0.0-dev.N`).
///
/// Spelled `version` because the publish gate extracts it with
/// `sed -n "s/.*version = '\([^']*\)'.*/\1/p"`; a differently named constant
/// reads as drift and stops the release.
const String version = '8.0.0-dev.17';

/// The same value under the name the rest of the fleet uses.
const String packageVersion = version;
