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
# than that command cannot answer; the guard then falls back to comparing the
# activated version against the pin's lower bound, which is exactly the
# stale-engine failure this contract exists to catch. The fallback is a floor,
# not a full constraint: a probe-less engine above the floor is kept.
#
# Every helper is prefixed `zci_engine_` and every temporary `_zci_`, so a
# source cannot collide with the adapter's own names. POSIX sh only.

zci_engine_pin() {
  printf '%s' "${ZURAFFA_CI_VERSION:-^1.5.7}"
}

zci_engine_activated() {
  dart pub global list 2>/dev/null | awk '$1 == "zuraffa_ci" { print $2; exit }'
}

zci_engine_floor() {
  _zci_floor="$(printf '%s' "$1" |
    sed -e 's/^[[:space:]]*//' -e 's/^[~^]//' -e 's/^>=//' -e 's/^>//' \
      -e 's/^=[[:space:]]*//' -e 's/[[:space:]].*$//')"
  case "$_zci_floor" in
    [0-9]*) printf '%s' "$_zci_floor" ;;
    *) return 1 ;;
  esac
}

zci_engine_version_ge() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    pre_a = (index(a, "-") > 0); pre_b = (index(b, "-") > 0)
    sub(/[-+].*$/, "", a); sub(/[-+].*$/, "", b)
    split(a, A, "."); split(b, B, ".")
    for (i = 1; i <= 3; i++) {
      x = (i in A) ? A[i] + 0 : 0
      y = (i in B) ? B[i] + 0 : 0
      if (x > y) exit 0
      if (x < y) exit 1
    }
    if (pre_a && !pre_b) exit 1
    exit 0
  }'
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
  _zci_activated="$(zci_engine_activated)"
  [ -n "$_zci_activated" ] || return 1
  _zci_floor="$(zci_engine_floor "$_zci_pin")" || return 1
  zci_engine_version_ge "$_zci_activated" "$_zci_floor"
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
