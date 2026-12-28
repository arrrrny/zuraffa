#!/usr/bin/env sh
# zci_engine.sh - resolve a zuraffa_ci engine that satisfies the pin.
#
# Source it from an adapter instead of hand-rolling the check:
#
#   . "$(dirname "$0")/zci_engine.sh"
#   zci_engine_guard || exit 1
#   exec dart pub global run zuraffa_ci:zci "$@"
#
# The pin is ZURAFFA_CI_VERSION, a pub version constraint (default ^1.5.7).
# `zci_engine_guard` activates the pin whenever the activated engine does not
# satisfy it -- not only when nothing is installed -- and fails with the remedy
# instead of running a stranger.
#
# Satisfaction is decided by the engine itself (`zci version --satisfies`), so
# the contract and the engine can never disagree about semver. An engine older
# than that command cannot answer (the probe exits with a status other than 0
# or 1); the guard then falls back to a full local constraint match,
# `zci_engine_constraint_satisfies`, which enforces the whole pin -- exact
# versions, upper bounds, strict operators, exclusions -- not just a floor. A
# floor alone cannot enforce an upper bound or an exclusion (it would keep
# 1.0.0 for ^0.2.0), so it is not used.
#
# Every helper is prefixed `zci_engine_` and every temporary `_zci_`, so a
# source cannot collide with the adapter's own names. POSIX sh only.

zci_engine_pin() {
  printf '%s' "${ZURAFFA_CI_VERSION:-^1.5.7}"
}

zci_engine_activated() {
  dart pub global list 2>/dev/null | awk '$1 == "zuraffa_ci" { print $2; exit }'
}

# zci_engine_constraint_satisfies <version> <constraint>
#
# Full pub-constraint match, in awk, with no dependency on the engine: caret
# and tilde ranges, exact versions, comparison operators, whitespace-separated
# terms, || unions, and pub's prerelease rule (a prerelease satisfies only an
# alternative that explicitly carries a prerelease of the same core). Exit 0
# when the version satisfies the constraint, 1 otherwise.
zci_engine_constraint_satisfies() {
  awk -v ver="$1" -v con="$2" '
    function trim(s) { gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", s); return s }

    # parse v into PCORE (dotted numeric core) and PPRE (prerelease or "")
    function parse_v(v,   s) {
      s = v
      sub(/\+.*/, "", s)              # strip build metadata
      PPRE = ""
      if (match(s, /-.*/)) { PPRE = substr(s, RSTART + 1); sub(/-.*/, "", s) }
      PCORE = s
    }

    function cmp_core(a, b,   A, B, n, i, x, y) {
      split(a, A, "."); split(b, B, ".")
      n = (length(A) > length(B)) ? length(A) : length(B)
      for (i = 1; i <= n; i++) {
        x = (i in A) ? A[i] + 0 : 0
        y = (i in B) ? B[i] + 0 : 0
        if (x > y) return 1
        if (x < y) return -1
      }
      return 0
    }

    # full semver compare of two version strings: 1 if a>b, -1 if a<b, 0 equal
    function cmp_ver(a, b,   ac, ap, bc, bp, na, nb, i, x, y) {
      parse_v(a); ac = PCORE; ap = PPRE
      parse_v(b); bc = PCORE; bp = PPRE
      c = cmp_core(ac, bc)
      if (c != 0) return c
      if (ap == "" && bp == "") return 0
      if (ap == "") return 1            # stable > prerelease
      if (bp == "") return -1
      na = split(ap, A, "."); nb = split(bp, B, ".")
      n = (na > nb) ? na : nb
      for (i = 1; i <= n; i++) {
        if (!(i in A)) return -1
        if (!(i in B)) return 1
        x = A[i]; y = B[i]
        if (x ~ /^[0-9]+$/ && y ~ /^[0-9]+$/) {
          xi = x + 0; yi = y + 0
          if (xi > yi) return 1
          if (xi < yi) return -1
        } else if (x ~ /^[0-9]+$/) {
          return -1                     # numeric < alphanumeric
        } else if (y ~ /^[0-9]+$/) {
          return 1
        } else {
          if (x > y) return 1
          if (x < y) return -1
        }
      }
      return 0
    }

    # caret bounds for base -> sets CARE_LO / CARE_HI
    function caret_bounds(base,   parts, n, maj, min, pat) {
      n = split(base, parts, ".")
      maj = parts[1] + 0
      min = (n >= 2 && parts[2] != "") ? parts[2] + 0 : 0
      pat = (n >= 3 && parts[3] != "") ? parts[3] + 0 : -1
      if (maj > 0) { CARE_LO = base; CARE_HI = (maj + 1) ".0.0" }
      else if (min > 0) { CARE_LO = base; CARE_HI = "0." (min + 1) ".0" }
      else if (pat >= 0) { CARE_LO = base; CARE_HI = "0.0." (pat + 1) }
      else { CARE_LO = base; CARE_HI = "0.1.0" }
    }

    function tilde_bounds(base,   parts, n, maj, min) {
      n = split(base, parts, ".")
      maj = parts[1] + 0
      min = (n >= 2 && parts[2] != "") ? parts[2] + 0 : -1
      if (n >= 2 && min >= 0) { CARE_LO = base; CARE_HI = maj "." (min + 1) ".0" }
      else { CARE_LO = base; CARE_HI = (maj + 1) ".0.0" }
    }

    function term_version(t,   op) {
      if (t ~ /^\^/) return substr(t, 2)
      if (t ~ /^~/) return substr(t, 2)
      if (t ~ /^>=/) return substr(t, 3)
      if (t ~ /^<=/) return substr(t, 3)
      if (t ~ /^>/) return substr(t, 2)
      if (t ~ /^</) return substr(t, 2)
      if (t ~ /^=/) return substr(t, 2)
      return t
    }

    function term_sat(t, ver,   op, base, c) {
      if (t == "any") return 1
      if (t ~ /^\^/) { op = "^"; base = substr(t, 2) }
      else if (t ~ /^~/) { op = "~"; base = substr(t, 2) }
      else if (t ~ /^>=/) { op = ">="; base = substr(t, 3) }
      else if (t ~ /^<=/) { op = "<="; base = substr(t, 3) }
      else if (t ~ /^>/) { op = ">"; base = substr(t, 2) }
      else if (t ~ /^</) { op = "<"; base = substr(t, 2) }
      else if (t ~ /^=/) { op = "="; base = substr(t, 2) }
      else { op = "="; base = t }
      base = trim(base)
      c = cmp_ver(ver, base)
      if (op == "=") return c == 0
      if (op == ">=") return c >= 0
      if (op == ">") return c > 0
      if (op == "<=") return c <= 0
      if (op == "<") return c < 0
      if (op == "^") {
        caret_bounds(base)
        return cmp_ver(ver, base) >= 0 && cmp_ver(ver, CARE_HI) < 0
      }
      if (op == "~") {
        tilde_bounds(base)
        return cmp_ver(ver, base) >= 0 && cmp_ver(ver, CARE_HI) < 0
      }
      return 0
    }

    function alt_ok(alt, ver,   toks, m, i, t, nt, terms, bv, pre_ok, cv_core, cv_pre) {
      m = split(alt, toks, /[ \t]+/)
      nt = 0
      for (i = 1; i <= m; i++) {
        t = toks[i]
        if (t ~ /^(>=|<=|>|<|=|\^|~)$/ && i < m) { terms[++nt] = t toks[i + 1]; i++; continue }
        terms[++nt] = t
      }
      # pub prerelease rule: a prerelease candidate only satisfies an alternative
      # that explicitly carries a prerelease term of the same core.
      parse_v(ver); cv_core = PCORE; cv_pre = PPRE
      if (cv_pre != "") {
        pre_ok = 0
        for (i = 1; i <= nt; i++) {
          bv = term_version(terms[i])
          parse_v(bv)
          if (PPRE != "" && PCORE == cv_core) { pre_ok = 1; break }
        }
        if (!pre_ok) return 0
      }
      for (i = 1; i <= nt; i++) if (!term_sat(terms[i], ver)) return 0
      return 1
    }

    BEGIN {
      n = split(con, alts, /\|\|/)
      found = 0
      for (a = 1; a <= n; a++) {
        alt = trim(alts[a])
        if (alt != "" && alt_ok(alt, ver)) { found = 1; break }
      }
      exit(found ? 0 : 1)
    }
  '
}

zci_engine_satisfies() {
  _zci_pin="$1"
  _zci_code=0
  dart pub global run zuraffa_ci:zci version --satisfies "$_zci_pin" \
    >/dev/null 2>&1 || _zci_code=$?
  case "$_zci_code" in
    0) return 0 ;;
    1) return 1 ;;
  esac
  # The probe is unavailable (an engine without the version command): fall
  # back to a FULL local constraint match. A floor would wrongly accept an
  # engine outside the pin (e.g. 1.0.0 for ^0.2.0), so it is not used.
  _zci_activated="$(zci_engine_activated)"
  [ -n "$_zci_activated" ] || return 1
  zci_engine_constraint_satisfies "$_zci_activated" "$_zci_pin"
}

zci_engine_guard() {
  _zci_pin="$(zci_engine_pin)"
  if zci_engine_satisfies "$_zci_pin"; then
    return 0
  fi
  _zci_activated="$(zci_engine_activated)"
  printf 'zci: activated engine %s does not satisfy %s; activating\n' \
    "${_zci_activated:-none}" "$_zci_pin" >&2
  if ! dart pub global activate zuraffa_ci "$_zci_pin" >&2; then
    printf 'zci: activation failed; run: dart pub global activate zuraffa_ci %s\n' \
      "$_zci_pin" >&2
    return 1
  fi
  if zci_engine_satisfies "$_zci_pin"; then
    return 0
  fi
  printf 'zci: the activated engine still does not satisfy %s\n' "$_zci_pin" >&2
  printf 'zci: run: dart pub global activate zuraffa_ci %s\n' "$_zci_pin" >&2
  return 1
}
