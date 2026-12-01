#!/usr/bin/env bash
# Build each public package's Astro + Starlight docs site into a path subpath of
# the shared zuraffa.com host, so one custom domain serves every package's docs
# at zuraffa.com/<package>/.
#
# For each entry in PACKAGES below: clone the repo (public, no token needed),
# `npm ci && npm run build` its website/ with SITE_BASE_URL=/<package>/, then
# copy website/dist/ into website/static/<package>/.
#
# The package's own .github/workflows/docs-build.yml is a build GATE; this is the
# publish. Generated output under website/static/<package>/ is gitignored — it is
# rebuilt on every Pages deploy, never committed.
#
# Used by .github/workflows/static.yml and for local preview:
#   bash tools/build-package-docs.sh
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
static="$root/website/static"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# owner/repo  — add one line per public package that ships a Starlight site.
PACKAGES=(
  "arrrrny/zikzak_inappwebview"
  "arrrrny/zorphy"
)

for entry in "${PACKAGES[@]}"; do
  # Normalize a trailing slash away first: "owner/pkg/" would otherwise leave
  # `name` empty (it becomes "${repo##*/}" -> ""), collapsing `dest` to
  # "$static/" so the `rm -rf` below deletes the whole committed site.
  repo="${entry%/}"
  name="${repo##*/}"
  [[ -n "$name" ]] || { echo "error: malformed PACKAGES entry: [$entry]" >&2; exit 1; }
  dest="$static/$name"
  echo "=== building docs for $repo -> /$name/ ==="

  src="$work/$name"
  git clone --depth 1 "https://github.com/$repo.git" "$src" >/dev/null 2>&1

  if [ ! -d "$src/website" ]; then
    echo "  skip $name: no website/ directory (no Starlight site yet)" >&2
    continue
  fi

  # Build to the package's subpath. SITE_REF pins repo-source citations to the
  # cloned commit so GitHub blob links resolve to the exact tree.
  ref="$(cd "$src" && git rev-parse HEAD)"
  ( cd "$src/website" \
      && npm ci --silent \
      && SITE_BASE_URL="/$name/" SITE_REF="$ref" npm run build --silent )

  # Mirror the package's own docs gate: a build that produced no entry page is
  # a failure, not something to publish as an empty subpath.
  [[ -f "$src/website/dist/index.html" ]] || { echo "error: $name produced no dist/index.html" >&2; exit 1; }

  rm -rf "$dest"
  mkdir -p "$dest"
  cp -R "$src/website/dist/." "$dest/"
  echo "  built $name ($(find "$dest" -name index.html | wc -l | tr -d ' ') pages)"
done

echo "package docs build complete"
