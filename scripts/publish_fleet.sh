#!/usr/bin/env bash
# publish_fleet.sh — publish the whole zuraffa fleet to pub.dev at the mono
# version, in dependency order, with resolvability gates.
#
#   ./scripts/publish_fleet.sh [version] [--dry-run-only] [--only <pkg…>]
#
# For every publishable fleet package (skip publish_to:none, skip
# zuraffa_browser — a standalone product, not a fleet package):
#   1. skip when pub.dev already has <pkg> <version>,
#   2. wait until every fleet dependency is resolvable at <version>
#      (pub.dev API + a throwaway `dart pub get` probe — the zikzak
#      publish.sh gate),
#   3. `dart pub publish --dry-run` — validation ERRORS abort the fleet
#      run, warnings are tolerated (#19 lesson),
#   4. `dart pub publish --force`,
#   5. wait until the freshly published version resolves (step 2's gate
#      for the dependents).
# New packages (first publish) can hit pub.dev's per-account rate limit —
# the publish step retries with backoff.
set -euo pipefail

if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  echo "publish_fleet.sh needs bash >= 4." >&2; exit 1
fi

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
DEV_ROOT="${ZURAFFA_DEV_ROOT:-$HOME/Developer}"
# The version defaults to the core package's own `version:` — the fleet is
# mono-versioned, so a per-package publish needs no separate number.
VERSION=""
DRY_ONLY=0
ONLY_PKGS=""
ONLY_SEEN=0
# Every operand after `--only` is a package name until the next flag, so both
# spellings carry a list: `--only a b` and `--only=a,b`.
ONLY_NEXT=0
for arg in "$@"; do
  case "$arg" in
    --dry-run-only) DRY_ONLY=1; ONLY_NEXT=0 ;;
    --only) ONLY_SEEN=1; ONLY_NEXT=1 ;;
    --only=*)
      ONLY_SEEN=1; ONLY_NEXT=1
      list="$(printf '%s' "${arg#--only=}" | tr ',' ' ')"
      [ -n "$list" ] && ONLY_PKGS="${ONLY_PKGS:+$ONLY_PKGS }$list"
      ;;
    -*) ONLY_NEXT=0 ;;  # other flags
    *)
      if [ "$ONLY_NEXT" == "1" ]; then
        ONLY_PKGS="${ONLY_PKGS:+$ONLY_PKGS }$arg"
      elif [ -z "$VERSION" ]; then
        VERSION="$arg"
      fi
      ;;
  esac
done
# A flag that was given but selected nothing must fail closed: an empty
# selection reads as "no filter" everywhere below and would publish the fleet.
if [ "$ONLY_SEEN" == "1" ] && [ -z "$ONLY_PKGS" ]; then
  echo -e "${RED}--only needs at least one package name${NC}" >&2
  exit 1
fi
if [ -z "$VERSION" ]; then
  VERSION=$(grep '^version:' "$DEV_ROOT/zuraffa/pubspec.yaml" 2>/dev/null | sed 's/version: //' | tr -d '[:space:]' || true)
  [ -n "$VERSION" ] || { echo -e "${RED}could not detect version from $DEV_ROOT/zuraffa/pubspec.yaml${NC}" >&2; exit 1; }
  echo -e "${BLUE}version: $VERSION (from zuraffa/pubspec.yaml)${NC}"
fi
case "$VERSION" in
  -*) echo -e "${RED}version parsed as '$VERSION' — pass the version before the flags${NC}" >&2; exit 1 ;;
esac

# Three-layer version-sync gate (ZCG-016). The fleet is mono-versioned, but a
# publish must never ship one layer ahead of its siblings: codegen reads
# zuraffa_core's descriptor types and emits zuraffa, so a codegen published at a
# version the kernel/monorepo have not reached is an irreversible partial fleet
# on pub.dev. The parity script lives in the codegen checkout; resolve it from
# the dev root and run it BEFORE any publish step. A missing script is a hold,
# never a pass — an unverifiable fleet must not open the publish gate.
SYNC_SCRIPT="$DEV_ROOT/zuraffa_codegen/scripts/check_three_layer_version_sync.sh"
if [ ! -f "$SYNC_SCRIPT" ]; then
  echo -e "${RED}three-layer version-sync script not found at $SYNC_SCRIPT — cannot prove fleet parity; refusing to publish${NC}" >&2
  exit 1
fi
if ! bash "$SYNC_SCRIPT" "$VERSION"; then
  echo -e "${RED}three-layer version-sync FAILED at $VERSION — align every layer (run scripts/update_fleet.sh $VERSION) before publishing${NC}" >&2
  exit 1
fi

# name|repo|pubspec-path — publishable fleet packages (publish_to:none and
# examples excluded). Order is recomputed topologically below.
INVENTORY=$(cat <<'EOF'
zuraffa|zuraffa|pubspec.yaml
zuraffa_core|zuraffa_core|pubspec.yaml
zuraffa_agent|zuraffa_agent|pubspec.yaml
zuraffa_agent_platform_interface|zuraffa_agent|packages/zuraffa_agent_platform_interface/pubspec.yaml
zuraffa_agent_android|zuraffa_agent|packages/zuraffa_agent_android/pubspec.yaml
zuraffa_agent_ios|zuraffa_agent|packages/zuraffa_agent_ios/pubspec.yaml
zuraffa_agent_macos|zuraffa_agent|packages/zuraffa_agent_macos/pubspec.yaml
zuraffa_auth|zuraffa_auth|packages/zuraffa_auth/pubspec.yaml
zuraffa_auth_platform_interface|zuraffa_auth|packages/zuraffa_auth_platform_interface/pubspec.yaml
zuraffa_auth_android|zuraffa_auth|packages/zuraffa_auth_android/pubspec.yaml
zuraffa_auth_ios|zuraffa_auth|packages/zuraffa_auth_ios/pubspec.yaml
zuraffa_auth_macos|zuraffa_auth|packages/zuraffa_auth_macos/pubspec.yaml
zuraffa_auth_firebase|zuraffa_auth|packages/zuraffa_auth_firebase/pubspec.yaml
zuraffa_code_editor|zuraffa_code_editor|pubspec.yaml
zuraffa_dashboard|zuraffa_dashboard|packages/zuraffa_dashboard/pubspec.yaml
zuraffa_dashboard_platform_interface|zuraffa_dashboard|packages/zuraffa_dashboard_platform_interface/pubspec.yaml
zuraffa_dashboard_android|zuraffa_dashboard|packages/zuraffa_dashboard_android/pubspec.yaml
zuraffa_dashboard_ios|zuraffa_dashboard|packages/zuraffa_dashboard_ios/pubspec.yaml
zuraffa_dashboard_macos|zuraffa_dashboard|packages/zuraffa_dashboard_macos/pubspec.yaml
zuraffa_ffi_platform_interface|zuraffa_ffi|packages/zuraffa_ffi_platform_interface/pubspec.yaml
zuraffa_ffi|zuraffa_ffi|packages/zuraffa_ffi/pubspec.yaml
zuraffa_ffi_android|zuraffa_ffi|packages/zuraffa_ffi_android/pubspec.yaml
zuraffa_ffi_ios|zuraffa_ffi|packages/zuraffa_ffi_ios/pubspec.yaml
zuraffa_ffi_macos|zuraffa_ffi|packages/zuraffa_ffi_macos/pubspec.yaml
zuraffa_file_picker|zuraffa_file_picker|packages/zuraffa_file_picker/pubspec.yaml
zuraffa_file_picker_platform_interface|zuraffa_file_picker|packages/zuraffa_file_picker_platform_interface/pubspec.yaml
zuraffa_file_picker_android|zuraffa_file_picker|packages/zuraffa_file_picker_android/pubspec.yaml
zuraffa_file_picker_ios|zuraffa_file_picker|packages/zuraffa_file_picker_ios/pubspec.yaml
zuraffa_file_picker_macos|zuraffa_file_picker|packages/zuraffa_file_picker_macos/pubspec.yaml
zuraffa_flutter|zuraffa_flutter|pubspec.yaml
zuraffa_graphql|zuraffa_graphql|pubspec.yaml
zuraffa_inappwebview|zuraffa_inappwebview|packages/zuraffa_inappwebview/pubspec.yaml
zuraffa_inappwebview_platform|zuraffa_inappwebview|packages/zuraffa_inappwebview_platform/pubspec.yaml
zuraffa_inappwebview_android|zuraffa_inappwebview|packages/zuraffa_inappwebview_android/pubspec.yaml
zuraffa_inappwebview_ios|zuraffa_inappwebview|packages/zuraffa_inappwebview_ios/pubspec.yaml
zuraffa_inappwebview_macos|zuraffa_inappwebview|packages/zuraffa_inappwebview_macos/pubspec.yaml
zuraffa_intents|zuraffa_intents|pubspec.yaml
zuraffa_minio|zuraffa_minio|pubspec.yaml
zuraffa_notifications|zuraffa_notifications|packages/zuraffa_notifications/pubspec.yaml
zuraffa_notifications_platform_interface|zuraffa_notifications|packages/zuraffa_notifications_platform_interface/pubspec.yaml
zuraffa_notifications_android|zuraffa_notifications|packages/zuraffa_notifications_android/pubspec.yaml
zuraffa_notifications_ios|zuraffa_notifications|packages/zuraffa_notifications_ios/pubspec.yaml
zuraffa_notifications_macos|zuraffa_notifications|packages/zuraffa_notifications_macos/pubspec.yaml
zuraffa_observability|zuraffa_observability|pubspec.yaml
zuraffa_ocr|zuraffa_ocr|packages/zuraffa_ocr/pubspec.yaml
zuraffa_ocr_platform_interface|zuraffa_ocr|packages/zuraffa_ocr_platform_interface/pubspec.yaml
zuraffa_ocr_android|zuraffa_ocr|packages/zuraffa_ocr_android/pubspec.yaml
zuraffa_ocr_ios|zuraffa_ocr|packages/zuraffa_ocr_ios/pubspec.yaml
zuraffa_ocr_macos|zuraffa_ocr|packages/zuraffa_ocr_macos/pubspec.yaml
zuraffa_permissions|zuraffa_permissions|packages/zuraffa_permissions/pubspec.yaml
zuraffa_permissions_platform_interface|zuraffa_permissions|packages/zuraffa_permissions_platform_interface/pubspec.yaml
zuraffa_permissions_android|zuraffa_permissions|packages/zuraffa_permissions_android/pubspec.yaml
zuraffa_permissions_ios|zuraffa_permissions|packages/zuraffa_permissions_ios/pubspec.yaml
zuraffa_permissions_macos|zuraffa_permissions|packages/zuraffa_permissions_macos/pubspec.yaml
zuraffa_purchase|zuraffa_purchase|packages/zuraffa_purchase/pubspec.yaml
zuraffa_purchase_platform_interface|zuraffa_purchase|packages/zuraffa_purchase_platform_interface/pubspec.yaml
zuraffa_purchase_android|zuraffa_purchase|packages/zuraffa_purchase_android/pubspec.yaml
zuraffa_purchase_ios|zuraffa_purchase|packages/zuraffa_purchase_ios/pubspec.yaml
zuraffa_purchase_macos|zuraffa_purchase|packages/zuraffa_purchase_macos/pubspec.yaml
zuraffa_session|zuraffa_session|pubspec.yaml
zuraffa_storage|zuraffa_storage|pubspec.yaml
zuraffa_subscriptions|zuraffa_subscriptions|packages/zuraffa_subscriptions/pubspec.yaml
zuraffa_tui|zuraffa_tui|pubspec.yaml
zuraffa_ui|zuraffa_ui|pubspec.yaml
zuraffa_ast|zuraffa_ui|packages/zuraffa_ast/pubspec.yaml
zuraffa_ui_testing|zuraffa_ui|packages/zuraffa_ui_testing/pubspec.yaml
vendure|zuraffa_vendure|pubspec.yaml
zuraffa_commerce|zuraffa_commerce|pubspec.yaml
zuraffa_html_to_markdown_ffi|zuraffa_html_to_markdown_ffi|pubspec.yaml
zuraffa_markdown|zuraffa_markdown|pubspec.yaml
zuraffa_webview|zuraffa_webview|pubspec.yaml
zuraffa_messaging|zuraffa_messaging|packages/zuraffa_messaging/pubspec.yaml
zuraffa_messaging_platform_interface|zuraffa_messaging|packages/zuraffa_messaging_platform_interface/pubspec.yaml
zuraffa_messaging_android|zuraffa_messaging|packages/zuraffa_messaging_android/pubspec.yaml
zuraffa_messaging_ios|zuraffa_messaging|packages/zuraffa_messaging_ios/pubspec.yaml
zuraffa_messaging_macos|zuraffa_messaging|packages/zuraffa_messaging_macos/pubspec.yaml
zuraffa_tesseract|zuraffa_tesseract|packages/zuraffa_tesseract/pubspec.yaml
zuraffa_tesseract_platform_interface|zuraffa_tesseract|packages/zuraffa_tesseract_platform_interface/pubspec.yaml
zuraffa_tesseract_android|zuraffa_tesseract|packages/zuraffa_tesseract_android/pubspec.yaml
zuraffa_tesseract_darwin|zuraffa_tesseract|packages/zuraffa_tesseract_darwin/pubspec.yaml
zuraffa_tesseract_linux|zuraffa_tesseract|packages/zuraffa_tesseract_linux/pubspec.yaml
zuraffa_tesseract_web|zuraffa_tesseract|packages/zuraffa_tesseract_web/pubspec.yaml
zuraffa_wasm|zuraffa_wasm|packages/zuraffa_wasm/pubspec.yaml
zuraffa_wasm_platform_interface|zuraffa_wasm|packages/zuraffa_wasm_platform_interface/pubspec.yaml
zuraffa_wasm_android|zuraffa_wasm|packages/zuraffa_wasm_android/pubspec.yaml
zuraffa_wasm_ios|zuraffa_wasm|packages/zuraffa_wasm_ios/pubspec.yaml
zuraffa_wasm_macos|zuraffa_wasm|packages/zuraffa_wasm_macos/pubspec.yaml
EOF
)

# dependency edges: pkg|dep (fleet deps only, from the inventory pubspecs)
EDGES=$(cat <<'EOF'
vendure|zuraffa_core
vendure|zuraffa_graphql
zuraffa|zuraffa_core
zuraffa_agent|zuraffa
zuraffa_agent_android|zuraffa_agent
zuraffa_agent_android|zuraffa_agent_platform_interface
zuraffa_agent_ios|zuraffa_agent
zuraffa_agent_ios|zuraffa_agent_platform_interface
zuraffa_agent_macos|zuraffa_agent
zuraffa_agent_macos|zuraffa_agent_platform_interface
zuraffa_agent_platform_interface|zuraffa_agent
zuraffa_ast|zuraffa_core
zuraffa_ast|zuraffa_flutter
zuraffa_auth|zuraffa_core
zuraffa_auth|zuraffa_session
zuraffa_auth_android|zuraffa_auth
zuraffa_auth_android|zuraffa_auth_platform_interface
zuraffa_auth_android|zuraffa_core
zuraffa_auth_android|zuraffa_session
zuraffa_auth_firebase|zuraffa_auth
zuraffa_auth_firebase|zuraffa_auth_platform_interface
zuraffa_auth_firebase|zuraffa_core
zuraffa_auth_firebase|zuraffa_session
zuraffa_auth_ios|zuraffa_auth
zuraffa_auth_ios|zuraffa_auth_platform_interface
zuraffa_auth_ios|zuraffa_core
zuraffa_auth_ios|zuraffa_session
zuraffa_auth_macos|zuraffa_auth
zuraffa_auth_macos|zuraffa_auth_platform_interface
zuraffa_auth_macos|zuraffa_core
zuraffa_auth_macos|zuraffa_session
zuraffa_auth_platform_interface|zuraffa_core
zuraffa_auth_platform_interface|zuraffa_session
zuraffa_code_editor|zuraffa_ui
zuraffa_dashboard|zuraffa_core
zuraffa_dashboard|zuraffa_dashboard_android
zuraffa_dashboard|zuraffa_dashboard_ios
zuraffa_dashboard|zuraffa_dashboard_macos
zuraffa_dashboard|zuraffa_dashboard_platform_interface
zuraffa_dashboard_android|zuraffa_core
zuraffa_dashboard_android|zuraffa_dashboard_platform_interface
zuraffa_dashboard_ios|zuraffa_core
zuraffa_dashboard_ios|zuraffa_dashboard_platform_interface
zuraffa_dashboard_macos|zuraffa_core
zuraffa_dashboard_macos|zuraffa_dashboard_platform_interface
zuraffa_dashboard_platform_interface|zuraffa_core
zuraffa_ffi|zuraffa_core
zuraffa_ffi|zuraffa_ffi_android
zuraffa_ffi|zuraffa_ffi_ios
zuraffa_ffi|zuraffa_ffi_macos
zuraffa_ffi|zuraffa_ffi_platform
zuraffa_ffi_android|zuraffa_core
zuraffa_ffi_android|zuraffa_ffi_platform
zuraffa_ffi_ios|zuraffa_core
zuraffa_ffi_ios|zuraffa_ffi_platform
zuraffa_ffi_macos|zuraffa_core
zuraffa_ffi_macos|zuraffa_ffi_platform
zuraffa_ffi_platform|zuraffa_core
zuraffa_file_picker|zuraffa_core
zuraffa_file_picker_android|zuraffa_core
zuraffa_file_picker_android|zuraffa_file_picker
zuraffa_file_picker_android|zuraffa_file_picker_platform_interface
zuraffa_file_picker_ios|zuraffa_core
zuraffa_file_picker_ios|zuraffa_file_picker
zuraffa_file_picker_ios|zuraffa_file_picker_platform_interface
zuraffa_file_picker_macos|zuraffa_core
zuraffa_file_picker_macos|zuraffa_file_picker
zuraffa_file_picker_macos|zuraffa_file_picker_platform_interface
zuraffa_file_picker_platform_interface|zuraffa_core
zuraffa_flutter|zuraffa
zuraffa_graphql|zuraffa_core
zuraffa_inappwebview|zuraffa
zuraffa_inappwebview_android|zuraffa
zuraffa_inappwebview_android|zuraffa_inappwebview
zuraffa_inappwebview_android|zuraffa_inappwebview_platform
zuraffa_inappwebview_ios|zuraffa
zuraffa_inappwebview_ios|zuraffa_inappwebview
zuraffa_inappwebview_ios|zuraffa_inappwebview_platform
zuraffa_inappwebview_macos|zuraffa
zuraffa_inappwebview_macos|zuraffa_inappwebview
zuraffa_inappwebview_macos|zuraffa_inappwebview_platform
zuraffa_inappwebview_platform|zuraffa
zuraffa_inappwebview_platform|zuraffa_inappwebview
zuraffa_intents|zuraffa_core
zuraffa_notifications|zuraffa_core
zuraffa_notifications|zuraffa_notifications_android
zuraffa_notifications|zuraffa_notifications_ios
zuraffa_notifications|zuraffa_notifications_macos
zuraffa_notifications|zuraffa_notifications_platform_interface
zuraffa_notifications|zuraffa_permissions
zuraffa_notifications_android|zuraffa_core
zuraffa_notifications_android|zuraffa_notifications_platform_interface
zuraffa_notifications_android|zuraffa_permissions
zuraffa_notifications_ios|zuraffa_core
zuraffa_notifications_ios|zuraffa_notifications_platform_interface
zuraffa_notifications_ios|zuraffa_permissions
zuraffa_notifications_macos|zuraffa_core
zuraffa_notifications_macos|zuraffa_notifications_platform_interface
zuraffa_notifications_macos|zuraffa_permissions
zuraffa_notifications_platform_interface|zuraffa_core
zuraffa_notifications_platform_interface|zuraffa_permissions
zuraffa_observability|zuraffa_core
zuraffa_ocr|zuraffa_core
zuraffa_ocr|zuraffa_ocr_platform_interface
zuraffa_ocr_android|zuraffa_core
zuraffa_ocr_android|zuraffa_ocr
zuraffa_ocr_android|zuraffa_ocr_platform_interface
zuraffa_ocr_ios|zuraffa_core
zuraffa_ocr_ios|zuraffa_ocr
zuraffa_ocr_ios|zuraffa_ocr_platform_interface
zuraffa_ocr_macos|zuraffa_core
zuraffa_ocr_macos|zuraffa_ocr
zuraffa_ocr_macos|zuraffa_ocr_platform_interface
zuraffa_ocr_platform_interface|zuraffa_core
zuraffa_permissions|zuraffa_core
zuraffa_permissions_android|zuraffa_core
zuraffa_permissions_android|zuraffa_permissions
zuraffa_permissions_android|zuraffa_permissions_platform_interface
zuraffa_permissions_ios|zuraffa_core
zuraffa_permissions_ios|zuraffa_permissions
zuraffa_permissions_ios|zuraffa_permissions_platform_interface
zuraffa_permissions_macos|zuraffa_core
zuraffa_permissions_macos|zuraffa_permissions
zuraffa_permissions_macos|zuraffa_permissions_platform_interface
zuraffa_permissions_platform_interface|zuraffa_core
zuraffa_permissions_platform_interface|zuraffa_permissions
zuraffa_purchase|zuraffa_core
zuraffa_purchase|zuraffa_subscriptions
zuraffa_purchase_android|zuraffa_core
zuraffa_purchase_android|zuraffa_purchase
zuraffa_purchase_android|zuraffa_purchase_platform_interface
zuraffa_purchase_android|zuraffa_subscriptions
zuraffa_purchase_ios|zuraffa_core
zuraffa_purchase_ios|zuraffa_purchase
zuraffa_purchase_ios|zuraffa_purchase_platform_interface
zuraffa_purchase_ios|zuraffa_subscriptions
zuraffa_purchase_macos|zuraffa_core
zuraffa_purchase_macos|zuraffa_purchase
zuraffa_purchase_macos|zuraffa_purchase_platform_interface
zuraffa_purchase_macos|zuraffa_subscriptions
zuraffa_purchase_platform_interface|zuraffa_core
zuraffa_purchase_platform_interface|zuraffa_purchase
zuraffa_purchase_platform_interface|zuraffa_subscriptions
zuraffa_session|zuraffa_core
zuraffa_storage|zuraffa_core
zuraffa_storage|zuraffa_minio
zuraffa_subscriptions|zuraffa_core
zuraffa_tui|zuraffa_core
zuraffa_ui|zuraffa_ast
zuraffa_ui|zuraffa_core
zuraffa_ui|zuraffa_flutter
zuraffa_ui_testing|zuraffa_core
zuraffa_ui_testing|zuraffa_flutter
zuraffa_ui_testing|zuraffa_ui
zuraffa_html_to_markdown_ffi|zuraffa_core
zuraffa_markdown|zuraffa_ui
zuraffa_messaging|zuraffa_core
zuraffa_messaging|zuraffa_messaging_platform_interface
zuraffa_messaging_android|zuraffa_core
zuraffa_messaging_android|zuraffa_messaging_platform_interface
zuraffa_messaging_ios|zuraffa_core
zuraffa_messaging_ios|zuraffa_messaging_platform_interface
zuraffa_messaging_macos|zuraffa_core
zuraffa_messaging_macos|zuraffa_messaging_platform_interface
zuraffa_messaging_platform_interface|zuraffa_core
zuraffa_tesseract|zuraffa_core
zuraffa_tesseract|zuraffa_tesseract_platform_interface
zuraffa_tesseract_android|zuraffa_core
zuraffa_tesseract_android|zuraffa_tesseract
zuraffa_tesseract_android|zuraffa_tesseract_platform_interface
zuraffa_tesseract_darwin|zuraffa_core
zuraffa_tesseract_darwin|zuraffa_tesseract
zuraffa_tesseract_darwin|zuraffa_tesseract_platform_interface
zuraffa_tesseract_linux|zuraffa_core
zuraffa_tesseract_linux|zuraffa_tesseract
zuraffa_tesseract_linux|zuraffa_tesseract_platform_interface
zuraffa_tesseract_platform_interface|zuraffa_core
zuraffa_tesseract_web|zuraffa_core
zuraffa_tesseract_web|zuraffa_tesseract
zuraffa_tesseract_web|zuraffa_tesseract_platform_interface
zuraffa_wasm|zuraffa_core
zuraffa_wasm|zuraffa_wasm_platform_interface
zuraffa_wasm|zuraffa_wasm_android
zuraffa_wasm|zuraffa_wasm_ios
zuraffa_wasm|zuraffa_wasm_macos
zuraffa_wasm_android|zuraffa_core
zuraffa_wasm_android|zuraffa_wasm_platform_interface
zuraffa_wasm_ios|zuraffa_core
zuraffa_wasm_ios|zuraffa_wasm_platform_interface
zuraffa_wasm_macos|zuraffa_core
zuraffa_wasm_macos|zuraffa_wasm_platform_interface
zuraffa_wasm_platform_interface|zuraffa_core
zuraffa_webview|zuraffa
zuraffa_webview|zuraffa_core
zuraffa_webview|zuraffa_flutter
zuraffa_commerce|zuraffa_agent
zuraffa_commerce|zuraffa_auth
zuraffa_commerce|zuraffa_code_editor
zuraffa_commerce|zuraffa_core
zuraffa_commerce|zuraffa_dashboard
zuraffa_commerce|zuraffa_file_picker
zuraffa_commerce|zuraffa_ffi
zuraffa_commerce|zuraffa_graphql
zuraffa_commerce|zuraffa_html_to_markdown_ffi
zuraffa_commerce|zuraffa_intents
zuraffa_commerce|zuraffa_markdown
zuraffa_commerce|zuraffa_messaging
zuraffa_commerce|zuraffa_minio
zuraffa_commerce|zuraffa_notifications
zuraffa_commerce|zuraffa_observability
zuraffa_commerce|zuraffa_ocr
zuraffa_commerce|zuraffa_permissions
zuraffa_commerce|zuraffa_purchase
zuraffa_commerce|zuraffa_session
zuraffa_commerce|zuraffa_storage
zuraffa_commerce|zuraffa_subscriptions
zuraffa_commerce|zuraffa_ui
zuraffa_commerce|zuraffa_wasm
zuraffa_commerce|zuraffa_webview
zuraffa_commerce|zuraffa_flutter
EOF
)

# topological order (Kahn) via python
ORDER=$(python3 - "$INVENTORY" "$EDGES" <<'PY'
import sys, os, tempfile
inv = [l.split('|') for l in sys.argv[1].strip().split('\n') if l.strip()]
edges = [tuple(l.split('|')) for l in sys.argv[2].strip().split('\n') if l.strip()]
names = [i[0] for i in inv]
deps = {n: set() for n in names}
# The zuraffa_ffi family is a dependency CYCLE (app <-> platform, app ->
# adapters): ordering drops every intra-family edge — the family publishes
# in inventory order (app, platform, android, ios, macos) and its
# resolvability gates run deferred, after every member is up.
FFI_FAMILY = {'zuraffa_ffi', 'zuraffa_ffi_platform', 'zuraffa_ffi_android',
              'zuraffa_ffi_ios', 'zuraffa_ffi_macos'}
for a, b in edges:
    if a in FFI_FAMILY and b in FFI_FAMILY:
        continue
    if a in deps:
        deps[a].add(b)
order, done = [], set()
while len(order) < len(names):
    progressed = False
    for n in names:
        if n in done:
            continue
        if deps[n] <= done:
            order.append(n); done.add(n); progressed = True
    if not progressed:
        raise SystemExit(f"cycle among: {set(names) - done}")
print('\n'.join(order))
PY
)

pub_has_version() {
  local pkg="$1" ver="${2:-$VERSION}"
  curl -s --max-time 15 "https://pub.dev/api/packages/$pkg" | grep -q "\"$ver\""
}

# The REAL gate: a throwaway consumer resolves pkg ^ver from pub.dev.
pub_resolvable() {
  local pkg="$1" ver="${2:-$VERSION}" tmp probe_name
  # A Dart package name admits only [a-z0-9_]: a prerelease version keeps its
  # hyphen otherwise (`8.0.0-dev.45`), and `dart pub get` then refuses the
  # probe pubspec on every attempt (a v8-line publish waited out the whole
  # 300-attempt loop before this was named).
  probe_name="probe_${pkg}_$(printf '%s' "$ver" | tr '.-' '__')"
  tmp=$(mktemp -d)
  cat > "$tmp/pubspec.yaml" <<EOF2
name: $probe_name
environment:
  sdk: ^3.11.0
dependencies:
  $pkg: ^$ver
EOF2
  ( cd "$tmp" && dart pub get >/dev/null 2>&1 )
  local rc=$?
  rm -rf "$tmp"
  return $rc
}

wait_resolvable() {
  local pkg="$1" ver="${2:-$VERSION}" i
  # Two seconds per attempt. A tolerant run shortens the loop explicitly
  # instead of paying ten minutes per dependency it is going to tolerate.
  for i in $(seq 1 "${PUBLISH_WAIT_ATTEMPTS:-300}"); do
    if pub_has_version "$pkg" "$ver" && pub_resolvable "$pkg" "$ver"; then
      return 0
    fi
    sleep 2
  done
  echo -e "${RED}TIMEOUT waiting for $pkg $ver to be resolvable on pub.dev${NC}"
  return 1
}

# wait_or_tolerate PKG VER -> 0 when the package resolves, and also 0 when it
# did not but PUBLISH_TOLERATE_UNRESOLVED=1 was explicit: a whole-family
# dev-line publish uploads every package in one pass, so a dependency the
# hardcoded graph missed is published later in the same run and resolves at
# the end. The default stays strict: an unresolved package fails the run.
wait_or_tolerate() {
  wait_resolvable "$1" "$2" && return 0
  if [ "${PUBLISH_TOLERATE_UNRESOLVED:-0}" = "1" ]; then
    echo -e "  ${YELLOW}unresolved $1 $2 tolerated (PUBLISH_TOLERATE_UNRESOLVED=1)${NC}"
    return 0
  fi
  return 1
}

echo -e "${BLUE}=== publishing the zuraffa fleet at $VERSION ===${NC}"
declare -A PUBSPEC_OF
declare -A REPO_OF
while IFS='|' read -r name repo path; do
  [ -n "$name" ] || continue
  PUBSPEC_OF["$name"]="$DEV_ROOT/$repo/$path"
  REPO_OF["$name"]="$repo"
done <<< "$INVENTORY"

FAILED=0
PUBLISHED=0
SKIPPED=0
# `--only` names must exist in the inventory — validate before any side effect.
if [ -n "$ONLY_PKGS" ]; then
  for want in $ONLY_PKGS; do
    if [ -z "${PUBSPEC_OF[$want]:-}" ]; then
      echo -e "${RED}--only: '$want' is not a fleet package${NC}" >&2
      echo -e "known: $(echo "${!PUBSPEC_OF[@]}" | tr ' ' '\n' | sort | tr '\n' ' ')" >&2
      exit 1
    fi
  done
  echo -e "${BLUE}--only: $ONLY_PKGS${NC}"
fi

# With `--only`, the version default must come from a package actually being
# published: `dart pub publish` ships each package's own `version:`, and a
# child may be ahead of the core. Defaulting from the core would test the core
# version against the child (skip as "already on pub.dev", or a post-publish
# timeout waiting for a version that never appears).
if [ -n "$ONLY_PKGS" ]; then
  for want in $ONLY_PKGS; do
    v=$(grep '^version:' "${PUBSPEC_OF[$want]}" 2>/dev/null | sed 's/version: //' | tr -d '[:space:]' || true)
    if [ -n "$v" ] && [ "$v" != "$VERSION" ]; then
      echo -e "${RED}--only: $want is at $v, core is at $VERSION — pass the version explicitly${NC}" >&2
      exit 1
    fi
  done
fi

# Fleet-wide run: every package must declare the requested version BEFORE any
# publish — `dart pub publish` ships each package's own `version:`, so a stale
# checkout would publish (or silently skip) a version nobody asked for
# (e.g. `publish_fleet.sh 7.4.3` shipping a leftover `zuraffa_session 7.4.2`).
# Independent child releases stay behind `--only`, which skips this gate.
if [ -z "$ONLY_PKGS" ]; then
  for pkg in $ORDER; do
    v=$(grep '^version:' "${PUBSPEC_OF[$pkg]}" 2>/dev/null | sed 's/version: //' | tr -d '[:space:]' || true)
    if [ -z "$v" ]; then
      echo -e "${RED}fleet-wide run: could not read a declared version from ${PUBSPEC_OF[$pkg]} — fetch that repo before publishing${NC}" >&2
      exit 1
    fi
    if [ "$v" != "$VERSION" ]; then
      echo -e "${RED}fleet-wide run: $pkg is at $v, requested $VERSION — bump it first, or ship it alone with --only $pkg${NC}" >&2
      exit 1
    fi
  done

  # The core package ships a SECOND version source: `lib/src/version.dart`
  # (`const version = '...'`), exported as `package:zuraffa` `version` and
  # used by `ZuraffaEngine.registerPackage` as the RUNNING version every
  # consumer's generated-against constraint is compared to (issue #2095).
  # This is the script that shipped 7.3.0/7.4.2/7.5.0 with the constant
  # frozen at 7.2.0, so the release path refuses a drifted core by itself
  # instead of relying on the suite having run. `update_fleet.sh` stamps the
  # constant in the same bump; this is the backstop for a hand-published
  # release.
  core_const="$(dirname "${PUBSPEC_OF[zuraffa]}")/lib/src/version.dart"
  if [ -f "$core_const" ]; then
    # Both emitted shapes are read (zuraffa#2481): the facade generator may
    # declare `const version` or `const String version`.
    cv=$(sed -n -e "s/^const version = [\"']\([^\"']*\)[\"'].*/\1/p" \
                -e "s/^const String version = [\"']\([^\"']*\)[\"'].*/\1/p" "$core_const" | head -1 || true)
    if [ "$cv" != "$VERSION" ]; then
      echo -e "${RED}fleet-wide run: $core_const declares ${cv:-<no readable const version>}, requested $VERSION — run scripts/update_fleet.sh $VERSION first${NC}" >&2
      exit 1
    fi
  fi
fi
# Packages whose published form participates in a dependency CYCLE (the
# zuraffa_ffi app <-> platform <-> adapters family): pub.dev can only
# resolve them once every member is up, so their resolvability gates run
# after the whole family is published.
DEFER_GATES="${ZURAFFA_DEFER_GATES:-zuraffa_ffi zuraffa_ffi_platform zuraffa_ffi_android zuraffa_ffi_ios zuraffa_ffi_macos}"
DEFERRED_PUBLISHED=()
GATED_REPOS=()
for pkg in $ORDER; do
  # `--only` narrows the run to a subset of packages (a single child can ship
  # without a fleet bump). An unknown name is a hard error: a typo silently
  # publishing nothing is worse than a refusal.
  if [ -n "$ONLY_PKGS" ]; then
    case " $ONLY_PKGS " in
      *" $pkg "*) ;;
      *) continue ;;
    esac
  fi
  spec="${PUBSPEC_OF[$pkg]}"
  dir=$(dirname "$spec")
  # The subshell below runs in a `||` list, where bash disables errexit: a
  # failed `cd` would leave it running `dart pub publish` in the CALLER's
  # directory and still report success. A stale INVENTORY row must fail loudly,
  # and so must a directory that exists but cannot be entered (permissions) —
  # `-d` alone does not prove the `cd` will succeed, so the subshell checks it.
  if [ ! -d "$dir" ]; then
    echo -e "${RED}$pkg: $dir does not exist — the INVENTORY row is stale${NC}" >&2
    FAILED=1; break
  fi
  echo -e "${BLUE}--- $pkg ($dir)${NC}"

  # `dart pub publish` ships the package's own `version:`, so the whole gate
  # must test THAT version — the fleet's mono-versioned core is only a default.
  PKG_VERSION="$VERSION"
  pkg_version_line=$(grep '^version:' "$spec" 2>/dev/null || true)
  if [ -n "$pkg_version_line" ]; then
    PKG_VERSION=$(printf '%s' "$pkg_version_line" | sed 's/version: //' | tr -d '[:space:]')
  fi
  if [ -z "$PKG_VERSION" ]; then
    echo -e "${RED}could not detect version from $spec${NC}" >&2
    exit 1
  fi

  if pub_has_version "$pkg" "$PKG_VERSION"; then
    echo -e "  ${GREEN}$pkg $PKG_VERSION already on pub.dev — skip${NC}"
    SKIPPED=$((SKIPPED+1))
    continue
  fi

  # Per-repo pre-publish compile gate (PR #15 follow-up #2): a resolvability
  # gate cannot catch a plugin whose native Swift never compiles (7.3.x #6,
  # then 7.4.0 #15 / zuraffa#2063). If the repo carries an executable
  # scripts/prepublish_compile_gate.sh, run it ONCE before the repo's first
  # package publishes; a gate failure aborts the whole fleet run.
  repo="${REPO_OF[$pkg]:-}"
  if [ "$DRY_ONLY" != "1" ] && [ -n "$repo" ] \
     && [ -x "$DEV_ROOT/$repo/scripts/prepublish_compile_gate.sh" ] \
     && [[ " ${GATED_REPOS[*]:-} " != *" $repo "* ]]; then
    echo -e "  ${YELLOW}pre-publish compile gate: $repo${NC}"
    ( cd "$DEV_ROOT/$repo" && ./scripts/prepublish_compile_gate.sh ) \
      || { echo -e "${RED}compile gate FAILED for $repo${NC}"; FAILED=1; break; }
    GATED_REPOS+=("$repo")
  fi

  # wait for this package's fleet deps to be resolvable at the target
  local_deps=$(python3 - "$EDGES" "$pkg" <<'PY'
import sys
edges, pkg = sys.argv[1], sys.argv[2]
print('\n'.join(sorted({b for a, b in (l.split('|') for l in edges.strip().split('\n') if l.strip()) if a == pkg})))
PY
)
  if [ -n "$local_deps" ]; then
    if [ "$DRY_ONLY" == "1" ]; then
      # Nothing publishes in dry-run-only mode, so the resolvability gate
      # cannot pass for unpublished deps — note it and move on.
      echo -e "  ${YELLOW}deps not yet live (dry-run mode): $(echo $local_deps | tr '\n' ' ')${NC}"
    else
      # Deps participating in a dependency CYCLE (the zuraffa_ffi family)
      # resolve only as a set — their gate runs deferred, after the whole
      # family is up.
      blocking_deps=""
      for d in $local_deps; do
        case " $DEFER_GATES " in *" $d "*) continue ;; esac
        blocking_deps="$blocking_deps $d"
      done
      if [ -n "$blocking_deps" ]; then
        echo -e "  ${YELLOW}waiting for deps:${NC}$blocking_deps"
        for d in $blocking_deps; do
          # Gate each fleet dep on the constraint THIS package declares, not on
          # the fleet's target version: a child ahead of the core depends on
          # `zuraffa: ^7.4.2` while the core is still at 7.4.2, and requiring
          # the dep at $VERSION would wait for a version that never appears.
          dep_constraint=$(python3 - "$spec" "$d" <<'PY'
import re, sys
spec, dep = sys.argv[1], sys.argv[2]
ver = ""
try:
    text = open(spec, encoding="utf-8").read()
except OSError:
    raise SystemExit(0)
for line in text.splitlines():
    m = re.match(r'^(\s*)' + re.escape(dep) + r'\s*:\s*(\S.*)$', line)
    if m and m.group(2).strip().startswith(("^", ">", "<", "=", "~")):
        ver = m.group(2).strip()
        break
print(ver)
PY
)
          dep_ver="$PKG_VERSION"
          if [ -n "$dep_constraint" ]; then
            dep_ver=$(printf '%s' "$dep_constraint" | sed -n 's/^\^[[:space:]]*//p')
            [ -n "$dep_ver" ] || dep_ver="$PKG_VERSION"
          fi
          wait_or_tolerate "$d" "$dep_ver" || { FAILED=1; break 2; }
        done
      fi
    fi
  fi

  ( cd "$dir" || exit 1
    if [ "$DRY_ONLY" == "1" ]; then
      OUT=$(dart pub publish --dry-run 2>&1) || true
      echo "$OUT" | tail -3 | sed 's/^/    /'
      if echo "$OUT" | grep -qE "Package validation found the following error|Sorry, your package is missing a requirement"; then
        echo -e "${RED}DRY-RUN ERRORS in $pkg${NC}"
        echo "$OUT" | grep -B2 -A6 "error" | head -20
        exit 1
      fi
      echo -e "  ${GREEN}dry-run ok${NC}"
      exit 0
    fi
    DRY_OUT=$(dart pub publish --dry-run 2>&1) || true
    if echo "$DRY_OUT" | grep -qE "Package validation found the following error|Sorry, your package is missing a requirement"; then
      echo -e "${RED}dry-run failed for $pkg (errors)${NC}"
      echo "$DRY_OUT" | grep -B2 -A6 "error" | head -20
      exit 1
    fi
    # publish with retry — new packages can trip pub.dev's per-account
    # rate limit (zuraffa_inappwebview#12)
    attempt=1
    rc=1
    while [ $attempt -le 3 ]; do
      if dart pub publish --force > "/tmp/pubpush_$pkg.log" 2>&1; then
        rc=0; break
      fi
      if grep -q "already exists" "/tmp/pubpush_$pkg.log"; then
        echo -e "  ${GREEN}published (already exists on server)${NC}"
        rc=0; break
      fi
      echo -e "  ${YELLOW}publish attempt $attempt failed for $pkg — retrying after backoff${NC}"
      tail -3 "/tmp/pubpush_$pkg.log" | sed 's/^/    /'
      sleep $((attempt * 30))
      attempt=$((attempt + 1))
    done
    if [ $rc -ne 0 ]; then
      echo -e "${RED}publish FAILED for $pkg${NC}"
      tail -10 /tmp/pubpush_$pkg.log | sed 's/^/    /'
      exit 1
    fi
    echo -e "  ${GREEN}published${NC}"
  ) || { FAILED=1; break; }

  if [ "$DRY_ONLY" != "1" ]; then
    if [ -n "$DEFER_GATES" ] && case " $DEFER_GATES " in *" $pkg "*) true ;; *) false ;; esac; then
      echo -e "  ${YELLOW}gate deferred (cyclic family) for $pkg${NC}"
      DEFERRED_PUBLISHED+=("$pkg@$PKG_VERSION")
    else
      echo -e "  ${YELLOW}waiting for $pkg $PKG_VERSION to be resolvable...${NC}"
      wait_or_tolerate "$pkg" "$PKG_VERSION" || { FAILED=1; break; }
      echo -e "  ${GREEN}resolvable${NC}"
    fi
  fi
  PUBLISHED=$((PUBLISHED+1))
done

# Drain deferred gates: the cyclic family is fully published by now.
if [ "$DRY_ONLY" != "1" ] && [ ${#DEFERRED_PUBLISHED[@]} -gt 0 ]; then
  echo -e "${BLUE}=== draining deferred gates ===${NC}"
  for entry in "${DEFERRED_PUBLISHED[@]}"; do
    pkg="${entry%@*}"; ver="${entry##*@}"
    echo -e "  ${YELLOW}waiting for $pkg $ver (deferred)...${NC}"
    wait_or_tolerate "$pkg" "$ver" || { FAILED=1; break; }
    echo -e "  ${GREEN}resolvable: $pkg${NC}"
  done
fi

if [ "$FAILED" == "1" ]; then
  echo -e "${RED}=== fleet publish INCOMPLETE — rerun publish_fleet.sh to resume (published so far: $PUBLISHED) ===${NC}"
  exit 1
fi
echo -e "${GREEN}=== fleet publish complete: $PUBLISHED published, $SKIPPED already live ===${NC}"
