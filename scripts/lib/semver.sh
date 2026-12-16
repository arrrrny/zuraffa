# Shared semver grammar for the release tooling.
#
# ONE definition: scripts/release.sh and scripts/update_fleet.sh source this
# file, and scripts/fleet_pubspec_tool.py reads the pattern out of it, so the
# version guards, the constraint rewrites and the drift checks cannot disagree
# (review of #2472).
#
# The shape is what `pub` accepts: MAJOR.MINOR.PATCH with optional prerelease
# and build metadata, each a dot-separated list of NON-EMPTY identifiers
# (`[0-9A-Za-z-]+`, so a hyphen-leading identifier like `8.0.0--dev` is valid).
# The v8 line is `8.0.0-dev.N` (issue #2471). Empty identifiers
# (`8.0.0-dev..44`, `8.0.0-dev.`) are rejected here instead of by pub later
# with a less obvious error.
SEMVER='[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?'
