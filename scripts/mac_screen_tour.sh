#!/usr/bin/env bash
# Opens every Mac screen at the store size and the minimum size and saves a picture of each.
# Pictures: outputs/visual-audit/mac-tour/. Look at every one before a release.
# Run on the Mini's desktop session, under SaneMaster.rb heavy_run:
#   MAC_SHOT_COMMAND=<tool taking APP WIDTH HEIGHT OUT.png> scripts/mac_screen_tour.sh
# MAC_TOUR_ONLY='welcome|settings-license' retakes just the matching screens and keeps the other pictures.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

main() { # read whole before it starts, so an edit during a run cannot break it
missing=0
: "${MAC_SHOT_COMMAND:?Set MAC_SHOT_COMMAND to the window picture tool}"
derived="build/MacTourDerivedData"
out="outputs/visual-audit/mac-tour"
sizes=(${MAC_TOUR_SIZES:-1440x900 900x572})

quit_app() { # a normal quit only; stop and report if the app stays open
  pgrep -x SaneSales >/dev/null || return 0
  osascript -e 'tell application "SaneSales" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 40); do
    pgrep -x SaneSales >/dev/null || return 0
    sleep 0.25
  done
  echo "SaneSales did not quit within 10 seconds" >&2
  return 1
}

quit_app
xcodegen generate --quiet
nice -n 10 xcodebuild build -quiet -project SaneSales.xcodeproj -scheme SaneSales -configuration Debug \
  -destination "platform=macOS,arch=arm64" -derivedDataPath "${derived}" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
app="$(pwd)/${derived}/Build/Products/Debug/SaneSales.app"
[ -n "${MAC_TOUR_ONLY:-}" ] || trash "${out}" 2>/dev/null || true
mkdir -p "${out}"
trap 'quit_app || true' EXIT

shoot() { # name, then launch arguments
  local name="$1" size
  shift
  [[ -z "${MAC_TOUR_ONLY:-}" || "${name}" =~ ^(${MAC_TOUR_ONLY})$ ]] || return 0
  quit_app
  # The window reads this before --force-onboarding can change it, so start the way a new customer does.
  if [[ " $* " == *" --force-onboarding "* ]]; then
    for prefs in ~/Library/Preferences ~/Library/Containers/com.sanesales.app/Data/Library/Preferences; do
      defaults write "${prefs}/com.sanesales.app.plist" hasSeenWelcome -bool false
    done
    sleep 1
  fi
  # Every option is one word (--name=value): macOS opens a stray value as a file and shows no window.
  open -na "${app}" --args --sane-no-keychain "$@"
  for _ in $(seq 1 40); do
    pgrep -x SaneSales >/dev/null && break
    sleep 0.25
  done
  sleep 4
  for size in "${sizes[@]}"; do
    ${MAC_SHOT_COMMAND} SaneSales "${size%x*}" "${size#*x}" "$(pwd)/${out}/${name}-${size}.png" "${before:-}" ||
      { echo "MISSING ${name}-${size}"; missing=$((missing + 1)); }
  done
}

demo=(--demo --skip-onboarding --force-pro-mode)
custom=(--custom-range-start=2026-04-08 --custom-range-end=2026-04-18)
# A sheet is its own window, so the welcome needs the whole-area picture.
SHOT_REGION=1 shoot welcome --force-onboarding
shoot dashboard-today "${demo[@]}" --selected-range=Today --screenshot-tab=dashboard
shoot orders-today "${demo[@]}" --selected-range=Today --screenshot-tab=orders
for tab in dashboard orders products; do
  shoot "${tab}-custom" "${demo[@]}" --screenshot-tab="${tab}" "${custom[@]}"
done
shoot dashboard-all "${demo[@]}" --selected-range=All --screenshot-tab=dashboard
shoot dashboard-7d "${demo[@]}" --selected-range=7D --screenshot-tab=dashboard
for tab in dashboard orders products; do
  shoot "${tab}-two-currencies" "${demo[@]}" --screenshot-tab="${tab}" --selected-range=30D --screenshot-mixed-currency
done
for tab in general providers data license about; do
  shoot "settings-${tab}" "${demo[@]}" --screenshot-tab=settings --screenshot-settings-tab="${tab}"
done
for tab in dashboard orders products settings; do
  shoot "no-store-${tab}" --skip-onboarding --force-pro-mode --screenshot-tab="${tab}"
done

# Screens that need a click first. The picture covers the whole window area, so sheets show.
click() { echo "peekaboo see --app SaneSales >/dev/null; peekaboo click '$1' --app SaneSales --foreground --wait-for 5s"; }
export SHOT_REGION=1
shoot custom-dates-sheet "${demo[@]}" --screenshot-tab=dashboard --screenshot-custom-range-sheet
before="$(click 'Demo Buyer 08')"
shoot order-detail "${demo[@]}" --screenshot-tab=orders "${custom[@]}"
before="$(click 'Connect')"
shoot connect-sheet --skip-onboarding --force-pro-mode \
  --screenshot-tab=settings --screenshot-settings-tab=providers
before="$(click 'Report')"
shoot bug-report "${demo[@]}" --screenshot-tab=settings --screenshot-settings-tab=about
before="$(click 'Manage'); sleep 1; peekaboo click 'Disconnect' --app SaneSales --foreground --wait-for 5s"
both=("${sizes[@]}")
for one in "${both[@]}"; do # a fresh launch each: a second click would leave a menu open, and an open menu holds Quit
  sizes=("${one}")
  shoot disconnect-question "${demo[@]}" --screenshot-tab=settings --screenshot-settings-tab=providers
done

# The other welcome pages, one launch each. Quitting between them also proves Quit works over a sheet.
sizes=(1440x900)
for page in 2 3 4 5 6 7; do
  before=""
  for _ in $(seq 2 "${page}"); do # look again each time: the tool forgets the buttons once the page changes
    before="${before}$(click Next) || touch '$(pwd)/${out}/missed-click'; sleep 1; "
  done
  shoot "welcome-page${page}" --force-onboarding
done
trash "${out}"/*.raw.png "${out}"/*.display 2>/dev/null || true
ls "${out}"
if [ -e "${out}/missed-click" ]; then
  trash "${out}/missed-click"
  echo "A welcome Next click missed, so the pages are wrong" >&2
  exit 5
fi
[ "${missing}" -eq 0 ] || { echo "${missing} pictures are missing" >&2; exit 4; }
}

main "$@"
exit
