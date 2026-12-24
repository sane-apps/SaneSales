#!/usr/bin/env bash
# Opens every iPhone/iPad screen on each release device size, and saves a picture of each, plus a list of text that may be cut off.
# Pictures: outputs/visual-audit/ios-tour/<device>/. Look at every one before a release.
# Run on the Mini: SaneMaster.rb heavy_run --name sanesales-screen-tour -- sane-sim-run --book 60 sanesales-tour -- scripts/screen_tour.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
derived="build/ScreenTourDerivedData"
project="$(ls -d ./*.xcodeproj | head -1)"
devices=("${@:-}")
[[ -n "${devices[0]}" ]] || devices=("SaneSales Small iPhone" "iPhone 17 Pro Max" "iPad Pro 13-inch (M5)")

if ! xcrun simctl list devices available | grep -q "SaneSales Small iPhone ("; then
  runtime="$(xcrun simctl list runtimes available | awk '/^iOS/ {print $NF}' | tail -1)"
  for type in iPhone-SE-3rd-generation iPhone-13-mini iPhone-12-mini iPhone-17e iPhone-16e; do
    xcrun simctl create "SaneSales Small iPhone" "com.apple.CoreSimulator.SimDeviceType.${type}" "${runtime}" >/dev/null 2>&1 && break
  done
fi

command -v xcodegen >/dev/null && xcodegen generate --quiet
nice -n 10 xcodebuild build-for-testing -quiet -project "${project}" -scheme SaneSalesIOS \
  -destination "generic/platform=iOS Simulator" -derivedDataPath "${derived}"

[[ "${SCREEN_TOUR_BUILD_ONLY:-0}" == 1 ]] && exit 0
status=0
for device in "${devices[@]}"; do
  echo "== ${device}"
  trash "outputs/visual-audit/ios-tour/${device// /-}" 2>/dev/null || true
  nice -n 10 xcodebuild test-without-building -project "${project}" -scheme SaneSalesIOS \
    -destination "platform=iOS Simulator,name=${device}" -derivedDataPath "${derived}" \
    -only-testing:SaneSalesIOSUITests/ScreenTourUITests 2>&1 |
    grep -E "error:|Test Case.*(passed|failed)|Executed|Cut-off|^[0-9]{2}-" || true
  [[ "${PIPESTATUS[0]}" -eq 0 ]] || status=1
  xcrun simctl shutdown "${device}" >/dev/null 2>&1 || true
done
find outputs/visual-audit/ios-tour -name '*.png' | sort
exit "${status}"
