#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${ROOT_DIR}/Screenshots"
DERIVED_DATA="${ROOT_DIR}/build/ScreenshotDerivedData"
IPHONE_NAME="${IPHONE_NAME:-iPhone 17 Pro Max}"
IPAD_NAME="${IPAD_NAME:-iPad Pro 13-inch (M5)}"
WATCH_NAME="${WATCH_NAME:-Apple Watch Series 10 (46mm)}"
WATCH_SCREENSHOT_MASK="${WATCH_SCREENSHOT_MASK:-black}"
IOS_SCHEME="${IOS_SCHEME:-SaneSalesIOS}"
WATCH_SCHEME="${WATCH_SCHEME:-SaneSalesWatch}"
MAC_SCHEME="${MAC_SCHEME:-}"
MAC_CONFIGURATION="${MAC_CONFIGURATION:-}"
NAME_PREFIX="${NAME_PREFIX:-appstore-}"
DEFAULT_MARKETING_APP_ARGS="--force-pro-mode --screenshot-custom-range-start=2026-04-04 --screenshot-custom-range-end=2026-04-18"
EXTRA_APP_ARGS="${EXTRA_APP_ARGS:-${DEFAULT_MARKETING_APP_ARGS}}"
DEMO_CONNECTED_PROVIDER="${DEMO_CONNECTED_PROVIDER:-lemonsqueezy}"
SYNC_WEBSITE_IMAGES="${SYNC_WEBSITE_IMAGES:-1}"
CAPTURE_IPHONE="${CAPTURE_IPHONE:-auto}"
CAPTURE_IPAD="${CAPTURE_IPAD:-auto}"
CAPTURE_WATCH="${CAPTURE_WATCH:-auto}"
CAPTURE_MAC="${CAPTURE_MAC:-1}"
CAPTURE_SETTINGS_PANES="${CAPTURE_SETTINGS_PANES:-0}"
REQUIRE_WATCH="${REQUIRE_WATCH:-0}"
IOS_SCREENSHOT_DELAY="${IOS_SCREENSHOT_DELAY:-8}"
WATCH_SCREENSHOT_DELAY="${WATCH_SCREENSHOT_DELAY:-5}"
MINI_HOST="${MINI_HOST:-mini}"
ALLOW_LOCAL_CAPTURE="${ALLOW_LOCAL_CAPTURE:-0}"
PRUNE_STALE_SCREENSHOTS="${PRUNE_STALE_SCREENSHOTS:-1}"
SCHEME_CACHE=""

mkdir -p "${OUT_DIR}"
CAPTURE_MANIFEST="${OUT_DIR}/.capture_manifest"
captured_platforms=()
IOS_BUNDLE_ID=""
WATCH_BUNDLE_ID=""
IPHONE_UDID=""
IPAD_UDID=""
WATCH_UDID=""
ORIGINAL_KEYBOARD_UI_MODE="__UNSET__"
APP_EXTRA_ARGS=()
MAC_CAPTURE_TOOL="screencapture"

parse_extra_app_args() {
  APP_EXTRA_ARGS=()
  [[ -n "${EXTRA_APP_ARGS}" ]] || return 0
  while IFS= read -r -d '' arg; do
    APP_EXTRA_ARGS[${#APP_EXTRA_ARGS[@]}]="${arg}"
  done < <(
    EXTRA_APP_ARGS_VALUE="${EXTRA_APP_ARGS}" python3 - <<'PY'
import os
import shlex
import sys

for value in shlex.split(os.environ.get("EXTRA_APP_ARGS_VALUE", "")):
    sys.stdout.write(value + "\0")
PY
  )
}

parse_extra_app_args

require_marketing_args() {
  local joined=" ${APP_EXTRA_ARGS[*]} "
  for required in "--force-pro-mode" "--screenshot-custom-range-start=2026-04-04" "--screenshot-custom-range-end=2026-04-18"; do
    if [[ "${joined}" != *" ${required} "* ]]; then
      echo "Missing required marketing screenshot arg: ${required}" >&2
      echo "Use EXTRA_APP_ARGS=\"${DEFAULT_MARKETING_APP_ARGS}\" or include the missing arg in your override." >&2
      exit 1
    fi
  done
}

if [[ -n "${DEMO_CONNECTED_PROVIDER}" ]]; then
  has_demo_provider_arg=0
  for existing_arg in "${APP_EXTRA_ARGS[@]-}"; do
    if [[ "${existing_arg}" == --demo-connected-provider=* ]]; then
      has_demo_provider_arg=1
      break
    fi
  done
  if [[ "${has_demo_provider_arg}" == "0" ]]; then
    APP_EXTRA_ARGS[${#APP_EXTRA_ARGS[@]}]="--demo-connected-provider=${DEMO_CONNECTED_PROVIDER}"
  fi
fi

require_marketing_args

log() {
  printf '[screenshots] %s\n' "$1"
}

sync_website_image() {
  local source_name="$1"
  local target_name="$2"
  local source_path="${OUT_DIR}/${NAME_PREFIX}${source_name}"
  local target_path="${ROOT_DIR}/docs/images/${target_name}"

  if [[ ! -s "${source_path}" ]]; then
    return 0
  fi

  mkdir -p "$(dirname "${target_path}")"
  cp "${source_path}" "${target_path}"
  log "Synced website image: docs/images/${target_name}"
}

sync_website_images() {
  if [[ "${SYNC_WEBSITE_IMAGES}" != "1" ]]; then
    log "Skipping docs/images sync (SYNC_WEBSITE_IMAGES=${SYNC_WEBSITE_IMAGES})"
    return 0
  fi

  local platforms
  platforms="$(IFS=,; echo "${captured_platforms[*]}")"
  platforms=",${platforms},"

  if [[ "${platforms}" == *",iphone,"* ]]; then
    sync_website_image "01-onboarding-dark-6.7.png" "screenshot-iphone-onboarding.png"
    sync_website_image "02-dashboard-dark-6.7.png" "screenshot-iphone-dashboard.png"
    sync_website_image "03-orders-dark-6.7.png" "screenshot-iphone-orders.png"
    sync_website_image "04-products-dark-6.7.png" "screenshot-iphone-products.png"
    sync_website_image "05-settings-dark-6.7.png" "screenshot-iphone-settings.png"
  fi

  if [[ "${platforms}" == *",ipad,"* ]]; then
    sync_website_image "01-onboarding-dark-ipad.png" "screenshot-ipad-onboarding.png"
    sync_website_image "02-dashboard-dark-ipad.png" "screenshot-ipad-dashboard.png"
    sync_website_image "03-orders-dark-ipad.png" "screenshot-ipad-orders.png"
    sync_website_image "04-products-dark-ipad.png" "screenshot-ipad-products.png"
    sync_website_image "05-settings-dark-ipad.png" "screenshot-ipad-settings.png"
  fi

  # Keep curated macOS screenshots unless capture is explicitly reviewed.
  # Mac captures can expose system permission prompts or Basic/upgrade banners,
  # which poison website/video marketing assets.

  if [[ "${platforms}" == *",watch,"* ]]; then
    sync_website_image "01-dashboard-dark-watch.png" "screenshot-watch-dashboard.png"
  fi
  # Keep curated watch recent-sales screenshots unless capture is explicitly
  # reviewed; old demo data can contain other SaneApps product names.
}

wait_for_mac_window() {
  local app_name="$1"
  local attempts="${2:-40}"
  local delay="${3:-0.25}"
  local attempt=0

  while [[ "${attempt}" -lt "${attempts}" ]]; do
    if osascript >/dev/null 2>&1 <<EOF
tell application "System Events"
  if exists process "${app_name}" then
    tell process "${app_name}"
      if exists window 1 then
        return true
      end if
    end tell
  end if
end tell
return false
EOF
    then
      return 0
    fi

    sleep "${delay}"
    attempt=$((attempt + 1))
  done

  return 1
}

enforce_mini_first() {
  local host_short host_lc user_lc
  host_short="$(hostname -s 2>/dev/null || hostname)"
  host_lc="$(printf '%s' "${host_short}" | tr '[:upper:]' '[:lower:]')"
  user_lc="$(printf '%s' "${USER:-}" | tr '[:upper:]' '[:lower:]')"

  if [[ "${host_lc}" == *mini* ]] || [[ "${user_lc}" == "stephansmac" ]]; then
    return 0
  fi

  if [[ "${ALLOW_LOCAL_CAPTURE}" == "1" ]]; then
    log "ALLOW_LOCAL_CAPTURE=1 set; bypassing mini-first enforcement."
    return 0
  fi

  if command -v ssh >/dev/null 2>&1 && ssh -o BatchMode=yes -o ConnectTimeout=2 "${MINI_HOST}" true >/dev/null 2>&1; then
    echo "Refusing local screenshot capture while Mini is reachable." >&2
    echo "Run this on Mini instead:" >&2
    echo "  ssh ${MINI_HOST} 'cd ${ROOT_DIR} && bash scripts/capture_appstore_screenshots.sh'" >&2
    echo "Override once (only if Mini unavailable): ALLOW_LOCAL_CAPTURE=1 bash scripts/capture_appstore_screenshots.sh" >&2
    exit 2
  fi

  log "Mini unreachable; continuing locally."
}

has_scheme() {
  local scheme_name="$1"
  if [[ -z "${SCHEME_CACHE}" ]]; then
    SCHEME_CACHE="$(
      xcodebuild -project "${ROOT_DIR}/SaneSales.xcodeproj" -list 2>/dev/null \
        | awk '/Schemes:/{flag=1;next} flag && NF{print $1}'
    )"
  fi
  grep -Fxq "${scheme_name}" <<<"${SCHEME_CACHE}"
}

resolve_flag() {
  local value="$1"
  local default_enabled="$2"
  local normalized
  normalized="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')"
  case "${normalized}" in
    1|true|yes) echo 1 ;;
    0|false|no) echo 0 ;;
    auto) echo "${default_enabled}" ;;
    *) echo "${default_enabled}" ;;
  esac
}

device_udid_exact() {
  local device_name="$1"
  xcrun simctl list devices available --json \
    | jq -r --arg NAME "${device_name}" '.devices[][] | select(.name == $NAME) | .udid' \
    | head -n1
}

device_udid_first_matching() {
  local pattern="$1"
  xcrun simctl list devices available --json \
    | jq -r --arg PATTERN "${pattern}" '.devices[][] | select(.name | test($PATTERN; "i")) | .udid' \
    | head -n1
}

device_udid_auto() {
  local preferred_name="$1"
  local fallback_pattern="$2"
  local udid
  udid="$(device_udid_exact "${preferred_name}")"
  if [[ -z "${udid}" ]]; then
    udid="$(device_udid_first_matching "${fallback_pattern}")"
  fi
  echo "${udid}"
}

boot_device() {
  local udid="$1"
  xcrun simctl boot "${udid}" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "${udid}" -b
  xcrun simctl ui "${udid}" appearance dark >/dev/null 2>&1 || true
  xcrun simctl status_bar "${udid}" override \
    --time "9:41" \
    --dataNetwork wifi \
    --wifiMode active \
    --wifiBars 3 \
    --batteryState charged \
    --batteryLevel 100 >/dev/null 2>&1 || true
}

app_bundle_variants() {
  local bundle_id="$1"
  printf '%s\n' "${bundle_id}"
  case "${bundle_id}" in
    com.sanesales.app) printf '%s\n' "com.sanesales.dev" ;;
    com.sanesales.dev) printf '%s\n' "com.sanesales.app" ;;
  esac
}

clean_simulator_app_variants() {
  local udid="$1"
  local bundle_id="$2"

  while IFS= read -r candidate; do
    [[ -z "${candidate}" ]] && continue
    xcrun simctl terminate "${udid}" "${candidate}" >/dev/null 2>&1 || true
    xcrun simctl uninstall "${udid}" "${candidate}" >/dev/null 2>&1 || true
  done < <(app_bundle_variants "${bundle_id}" | awk '!seen[$0]++')
}

capture_ios_shot() {
  local udid="$1"
  local bundle_id="$2"
  local output_file="$3"
  shift 3

  xcrun simctl terminate "${udid}" "${bundle_id}" >/dev/null 2>&1 || true
  xcrun simctl launch "${udid}" "${bundle_id}" -- "$@" >/dev/null
  sleep "${IOS_SCREENSHOT_DELAY}"
  xcrun simctl io "${udid}" screenshot "${output_file}" >/dev/null
  log "Saved ${output_file}"
}

capture_watch_shot() {
  local udid="$1"
  local bundle_id="$2"
  local output_file="$3"
  shift 3

  xcrun simctl terminate "${udid}" "${bundle_id}" >/dev/null 2>&1 || true
  xcrun simctl launch "${udid}" "${bundle_id}" -- "$@" >/dev/null
  sleep "${WATCH_SCREENSHOT_DELAY}"
  xcrun simctl io "${udid}" screenshot --mask "${WATCH_SCREENSHOT_MASK}" "${output_file}" >/dev/null
  log "Saved ${output_file}"
}

capture_mac_shot() {
  local app_path="$1"
  local output_file="$2"
  shift 2

  local x=80
  local y=60
  local width=1020
  local height=640
  local tab_name="dashboard"
  local settings_tab_name="general"
  local i

  for (( i=1; i <= $#; i++ )); do
    if [[ "${!i}" == "--screenshot-tab" ]]; then
      local next_index=$((i + 1))
      if (( next_index <= $# )); then
        tab_name="${!next_index}"
      fi
    fi

    if [[ "${!i}" == "--screenshot-settings-tab" ]]; then
      local next_settings_index=$((i + 1))
      if (( next_settings_index <= $# )); then
        settings_tab_name="${!next_settings_index}"
      fi
    fi
  done

  case "${tab_name}" in
    dashboard)
      width=1020
      height=700
      ;;
    orders)
      width=1080
      height=728
      ;;
    products)
      width=980
      height=680
      ;;
    settings)
      case "${settings_tab_name}" in
        general)
          width=1040
          height=680
          ;;
        providers)
          width=980
          height=620
          ;;
        data)
          width=980
          height=640
          ;;
        license)
          width=940
          height=560
          ;;
        about)
          width=980
          height=620
          ;;
        *)
          width=980
          height=640
          ;;
      esac
      ;;
  esac

  # App Store screenshot validation expects a stable macOS canvas.
  width=1280
  height=900

  pkill -x SaneSales >/dev/null 2>&1 || true
  open -na "${app_path}" --args "$@" >/dev/null 2>&1
  if ! wait_for_mac_window "SaneSales" 60 0.25; then
    echo "Timed out waiting for the SaneSales window before capture." >&2
    return 1
  fi
  sleep 0.8

  osascript <<EOF >/dev/null
tell application "SaneSales" to activate
delay 0.2
tell application "System Events"
  tell process "SaneSales"
    set frontmost to true
    if exists window 1 then
      set position of window 1 to {${x}, ${y}}
      set size of window 1 to {${width}, ${height}}
    end if
  end tell
end tell
EOF
  sleep 1.1

  if [[ "${MAC_CAPTURE_TOOL}" == "peekaboo" ]]; then
    /opt/homebrew/bin/peekaboo image --app "SaneSales" --retina --path "${output_file}" --json >/tmp/sanesales-peekaboo-capture.json
  else
    screencapture -x -R "${x},${y},${width},${height}" "${output_file}"
  fi
  log "Saved ${output_file}"
}

check_mac_capture_prereqs() {
  if ! osascript <<'OSA' >/dev/null 2>&1
tell application "System Events"
  name of first process whose frontmost is true
end tell
OSA
  then
    echo "macOS screenshot capture blocked: osascript lacks Assistive Access." >&2
    echo "Grant Accessibility permission to Terminal/Codex on the Mini and re-run." >&2
    return 1
  fi

  if screencapture -x /tmp/sanesales-screencap-preflight.png >/dev/null 2>&1; then
    MAC_CAPTURE_TOOL="screencapture"
    rm -f /tmp/sanesales-screencap-preflight.png
    return 0
  fi

  if command -v /opt/homebrew/bin/peekaboo >/dev/null 2>&1; then
    MAC_CAPTURE_TOOL="peekaboo"
    log "screencapture cannot access display; using Peekaboo app-window capture for macOS screenshots."
    return 0
  fi

  echo "macOS screenshot capture blocked: screencapture cannot access display and Peekaboo is unavailable." >&2
  echo "Run this script from an active GUI session on the Mini or install Peekaboo." >&2
  return 1
}

prepare_mac_focus_state() {
  ORIGINAL_KEYBOARD_UI_MODE="$(defaults read -g AppleKeyboardUIMode 2>/dev/null || echo '__UNSET__')"
  defaults write -g AppleKeyboardUIMode -int 0 >/dev/null 2>&1 || true
}

restore_mac_focus_state() {
  if [[ "${ORIGINAL_KEYBOARD_UI_MODE}" == "__UNSET__" ]]; then
    defaults delete -g AppleKeyboardUIMode >/dev/null 2>&1 || true
  else
    defaults write -g AppleKeyboardUIMode -int "${ORIGINAL_KEYBOARD_UI_MODE}" >/dev/null 2>&1 || true
  fi
}

SUPPORTS_WATCH=0
enforce_mini_first
xcodegen generate --project "${ROOT_DIR}/project.yml" >/dev/null 2>&1 || true
if has_scheme "${WATCH_SCHEME}"; then
  SUPPORTS_WATCH=1
fi

WANT_IPHONE=0
WANT_IPAD=0
WANT_WATCH="$(resolve_flag "${CAPTURE_WATCH}" "${SUPPORTS_WATCH}")"
WANT_MAC="$(resolve_flag "${CAPTURE_MAC}" 1)"

if has_scheme "${IOS_SCHEME}"; then
  log "Building iOS app (simulator)..."
  xcodebuild \
    -project "${ROOT_DIR}/SaneSales.xcodeproj" \
    -scheme "${IOS_SCHEME}" \
    -configuration Release-AppStore \
    -destination "generic/platform=iOS Simulator" \
    -derivedDataPath "${DERIVED_DATA}" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    build >/dev/null

  IOS_APP="${DERIVED_DATA}/Build/Products/Release-AppStore-iphonesimulator/SaneSales.app"
  if [[ ! -d "${IOS_APP}" ]]; then
    echo "Missing built iOS app at ${IOS_APP}" >&2
    exit 1
  fi
  IOS_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${IOS_APP}/Info.plist")"

  DEVICE_FAMILIES="$(plutil -extract UIDeviceFamily json -o - "${IOS_APP}/Info.plist" 2>/dev/null || echo '[]')"
  SUPPORTS_IPHONE="$(jq -r 'if index(1) != null then 1 else 0 end' <<<"${DEVICE_FAMILIES}")"
  SUPPORTS_IPAD="$(jq -r 'if index(2) != null then 1 else 0 end' <<<"${DEVICE_FAMILIES}")"
  WANT_IPHONE="$(resolve_flag "${CAPTURE_IPHONE}" "${SUPPORTS_IPHONE}")"
  WANT_IPAD="$(resolve_flag "${CAPTURE_IPAD}" "${SUPPORTS_IPAD}")"

  if [[ "${WANT_IPHONE}" == "1" ]]; then
    IPHONE_UDID="$(device_udid_auto "${IPHONE_NAME}" "iphone")"
    if [[ -z "${IPHONE_UDID}" ]]; then
      echo "Could not find an iPhone simulator (preferred: ${IPHONE_NAME})." >&2
      exit 1
    fi
    log "Booting iPhone simulator..."
    boot_device "${IPHONE_UDID}"
    clean_simulator_app_variants "${IPHONE_UDID}" "${IOS_BUNDLE_ID}"
    log "Installing iOS app on iPhone simulator..."
    xcrun simctl install "${IPHONE_UDID}" "${IOS_APP}"
    log "Capturing iPhone screenshots..."
    capture_ios_shot "${IPHONE_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}01-onboarding-dark-6.7.png" --force-onboarding
    capture_ios_shot "${IPHONE_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}02-dashboard-dark-6.7.png" --demo --screenshot-tab dashboard "${APP_EXTRA_ARGS[@]-}"
    capture_ios_shot "${IPHONE_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}03-orders-dark-6.7.png" --demo --screenshot-tab orders "${APP_EXTRA_ARGS[@]-}"
    capture_ios_shot "${IPHONE_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}04-products-dark-6.7.png" --demo --screenshot-tab products "${APP_EXTRA_ARGS[@]-}"
    capture_ios_shot "${IPHONE_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}05-settings-dark-6.7.png" --demo --screenshot-tab settings "${APP_EXTRA_ARGS[@]-}"
    captured_platforms+=("iphone")
    # The Mini's mini-sim-guard allows one booted simulator; shut the iPhone down before the iPad boots.
    xcrun simctl terminate "${IPHONE_UDID}" "${IOS_BUNDLE_ID}" >/dev/null 2>&1 || true
    xcrun simctl shutdown "${IPHONE_UDID}" >/dev/null 2>&1 || true
  else
    log "Skipping iPhone screenshots (unsupported or CAPTURE_IPHONE=${CAPTURE_IPHONE})"
  fi

  if [[ "${WANT_IPAD}" == "1" ]]; then
    IPAD_UDID="$(device_udid_auto "${IPAD_NAME}" "ipad")"
    if [[ -z "${IPAD_UDID}" ]]; then
      echo "Could not find an iPad simulator (preferred: ${IPAD_NAME})." >&2
      exit 1
    fi
    log "Booting iPad simulator..."
    boot_device "${IPAD_UDID}"
    clean_simulator_app_variants "${IPAD_UDID}" "${IOS_BUNDLE_ID}"
    log "Installing iOS app on iPad simulator..."
    xcrun simctl install "${IPAD_UDID}" "${IOS_APP}"
    log "Capturing iPad screenshots..."
    capture_ios_shot "${IPAD_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}01-onboarding-dark-ipad.png" --force-onboarding
    capture_ios_shot "${IPAD_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}02-dashboard-dark-ipad.png" --demo --screenshot-tab dashboard "${APP_EXTRA_ARGS[@]-}"
    capture_ios_shot "${IPAD_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}03-orders-dark-ipad.png" --demo --screenshot-tab orders "${APP_EXTRA_ARGS[@]-}"
    capture_ios_shot "${IPAD_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}04-products-dark-ipad.png" --demo --screenshot-tab products "${APP_EXTRA_ARGS[@]-}"
    capture_ios_shot "${IPAD_UDID}" "${IOS_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}05-settings-dark-ipad.png" --demo --screenshot-tab settings "${APP_EXTRA_ARGS[@]-}"
    captured_platforms+=("ipad")
  else
    log "Skipping iPad screenshots (unsupported or CAPTURE_IPAD=${CAPTURE_IPAD})"
  fi
else
  log "Skipping iOS/iPad screenshots (scheme missing: ${IOS_SCHEME})"
fi

if [[ "${WANT_WATCH}" == "1" ]]; then
  WATCH_UDID="$(device_udid_auto "${WATCH_NAME}" "apple watch")"
  if [[ -z "${WATCH_UDID}" ]]; then
    if [[ "${REQUIRE_WATCH}" == "1" ]]; then
      echo "Watch capture requested but no watchOS simulator is available." >&2
      exit 1
    fi
    log "Skipping watch screenshots (no watchOS simulator available)."
  else
    log "Building watchOS app (simulator)..."
    xcodebuild \
      -project "${ROOT_DIR}/SaneSales.xcodeproj" \
      -scheme "${WATCH_SCHEME}" \
      -configuration Debug \
      -destination "generic/platform=watchOS Simulator" \
      -derivedDataPath "${DERIVED_DATA}" \
      build >/dev/null

    WATCH_APP="${DERIVED_DATA}/Build/Products/Debug-watchsimulator/SaneSalesWatch.app"
    if [[ ! -d "${WATCH_APP}" ]]; then
      echo "Missing built watchOS app at ${WATCH_APP}" >&2
      exit 1
    fi
    WATCH_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${WATCH_APP}/Info.plist")"

    log "Booting watch simulator..."
    boot_device "${WATCH_UDID}"
    log "Installing watchOS app on simulator..."
    xcrun simctl install "${WATCH_UDID}" "${WATCH_APP}"
    log "Capturing watchOS screenshots..."
    capture_watch_shot "${WATCH_UDID}" "${WATCH_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}01-dashboard-dark-watch.png" --demo "${APP_EXTRA_ARGS[@]-}"
    capture_watch_shot "${WATCH_UDID}" "${WATCH_BUNDLE_ID}" "${OUT_DIR}/${NAME_PREFIX}02-recent-dark-watch.png" --demo --focus-recent "${APP_EXTRA_ARGS[@]-}"
    captured_platforms+=("watch")
  fi
else
  log "Skipping watch screenshots (unsupported or CAPTURE_WATCH=${CAPTURE_WATCH})"
fi

if [[ "${WANT_MAC}" == "1" ]]; then
  if [[ -z "${MAC_SCHEME}" ]]; then
    if has_scheme "SaneSales-AppStore"; then
      MAC_SCHEME="SaneSales-AppStore"
    else
      MAC_SCHEME="SaneSales"
    fi
  fi
  if [[ -z "${MAC_CONFIGURATION}" ]]; then
    if [[ "${MAC_SCHEME}" == "SaneSales-AppStore" ]]; then
      MAC_CONFIGURATION="Release-AppStore"
    else
      MAC_CONFIGURATION="Debug"
    fi
  fi
  prepare_mac_focus_state
  trap 'restore_mac_focus_state' EXIT
  check_mac_capture_prereqs
  log "Building macOS app (${MAC_SCHEME}, ${MAC_CONFIGURATION})..."
  xcodebuild \
    -project "${ROOT_DIR}/SaneSales.xcodeproj" \
    -scheme "${MAC_SCHEME}" \
    -configuration "${MAC_CONFIGURATION}" \
    -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "${DERIVED_DATA}" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    build >/dev/null

  MAC_APP="${DERIVED_DATA}/Build/Products/${MAC_CONFIGURATION}/SaneSales.app"
  if [[ ! -d "${MAC_APP}" ]]; then
    echo "Missing built macOS app at ${MAC_APP}" >&2
    exit 1
  fi

  log "Capturing macOS screenshots..."
  capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}01-onboarding-dark-mac.png" --force-onboarding
  capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}02-dashboard-dark-mac.png" --demo --skip-onboarding --screenshot-tab dashboard "${APP_EXTRA_ARGS[@]-}"
  capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}03-orders-dark-mac.png" --demo --skip-onboarding --screenshot-tab orders "${APP_EXTRA_ARGS[@]-}"
  capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}04-products-dark-mac.png" --demo --skip-onboarding --screenshot-tab products "${APP_EXTRA_ARGS[@]-}"
  capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}05-settings-dark-mac.png" --demo --skip-onboarding --screenshot-tab settings "${APP_EXTRA_ARGS[@]-}"
  if [[ "${CAPTURE_SETTINGS_PANES}" == "1" ]]; then
    capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}05-settings-general-dark-mac.png" --demo --skip-onboarding --screenshot-tab settings --screenshot-settings-tab general "${APP_EXTRA_ARGS[@]-}"
    capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}05-settings-providers-dark-mac.png" --demo --skip-onboarding --screenshot-tab settings --screenshot-settings-tab providers "${APP_EXTRA_ARGS[@]-}"
    capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}05-settings-data-dark-mac.png" --demo --skip-onboarding --screenshot-tab settings --screenshot-settings-tab data "${APP_EXTRA_ARGS[@]-}"
    capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}05-settings-license-dark-mac.png" --demo --skip-onboarding --screenshot-tab settings --screenshot-settings-tab license "${APP_EXTRA_ARGS[@]-}"
    capture_mac_shot "${MAC_APP}" "${OUT_DIR}/${NAME_PREFIX}05-settings-about-dark-mac.png" --demo --skip-onboarding --screenshot-tab settings --screenshot-settings-tab about "${APP_EXTRA_ARGS[@]-}"
  fi
  captured_platforms+=("mac")
  restore_mac_focus_state
  trap - EXIT
else
  log "Skipping macOS screenshots (CAPTURE_MAC=${CAPTURE_MAC})"
fi

pkill -x SaneSales >/dev/null 2>&1 || true
if [[ -n "${IOS_BUNDLE_ID}" && -n "${IPHONE_UDID}" ]]; then
  xcrun simctl terminate "${IPHONE_UDID}" "${IOS_BUNDLE_ID}" >/dev/null 2>&1 || true
fi
if [[ -n "${IOS_BUNDLE_ID}" && -n "${IPAD_UDID}" ]]; then
  xcrun simctl terminate "${IPAD_UDID}" "${IOS_BUNDLE_ID}" >/dev/null 2>&1 || true
fi
if [[ -n "${WATCH_BUNDLE_ID}" && -n "${WATCH_UDID}" ]]; then
  xcrun simctl terminate "${WATCH_UDID}" "${WATCH_BUNDLE_ID}" >/dev/null 2>&1 || true
fi

{
  echo "platforms=$(IFS=,; echo "${captured_platforms[*]}")"
  echo "generated_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
} > "${CAPTURE_MANIFEST}"

sync_website_images

if [[ "${PRUNE_STALE_SCREENSHOTS}" == "1" ]]; then
  while IFS= read -r -d '' stale_file; do
    if command -v trash >/dev/null 2>&1; then
      trash "${stale_file}"
    else
      rm -f "${stale_file}"
    fi
    log "Pruned stale screenshot: ${stale_file}"
  done < <(find "${OUT_DIR}" -maxdepth 1 -type f -name '*.png' ! -name "${NAME_PREFIX}*" -print0)
fi

log "Done. Fresh screenshots are in ${OUT_DIR}"
log "Capture manifest: ${CAPTURE_MANIFEST}"
