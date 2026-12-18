#!/usr/bin/env bash
# Proves the Apple Watch app gets its sales from the iPhone app, on a paired pair of simulators.
#   1. Both apps start empty; the watch shows "Open SaneSales on iPhone" (before.png).
#   2. A sales summary is saved on the iPhone and the app is reopened, which sends it.
#   3. The watch's own storage must then hold the same summary, and its screen shows it (after.png).
# Run on the Mini after a build: scripts/watch_sync_proof.sh [derived data folder]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
derived="${1:-build/ScreenTourDerivedData}"
out="outputs/visual-audit/watch-sync"
group="group.com.sanesales.app"
phone_app="${derived}/Build/Products/Debug-iphonesimulator/SaneSales.app"
watch_app="${derived}/Build/Products/Debug-watchsimulator/SaneSalesWatch.app"
[[ -d "${phone_app}" ]] || phone_app="$(find "${derived}/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name '*.app' ! -name '*Runner*' | head -1)"
[[ -d "${phone_app}" && -d "${watch_app}" ]] || { echo "Build the iPhone and watch apps first" >&2; exit 2; }
phone_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${phone_app}/Info.plist")"
watch_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${watch_app}/Info.plist")"
mkdir -p "${out}"

json_get() { python3 -c "import json,sys; d=json.load(sys.stdin); $1"; }
watch_runtime="$(xcrun simctl list runtimes -j | json_get 'print([r["identifier"] for r in d["runtimes"] if r["platform"]=="watchOS" and r["isAvailable"]][-1])')"
ios_runtime="$(xcrun simctl list runtimes -j | json_get 'print([r["identifier"] for r in d["runtimes"] if r["platform"]=="iOS" and r["isAvailable"]][-1])')"
phone="$(xcrun simctl create 'SaneSales Sync Phone' com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "${ios_runtime}")"
watch="$(xcrun simctl create 'SaneSales Sync Watch' com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-10-46mm "${watch_runtime}")"
cleanup() {
  xcrun simctl shutdown "${watch}" >/dev/null 2>&1 || true
  xcrun simctl shutdown "${phone}" >/dev/null 2>&1 || true
  xcrun simctl delete "${watch}" "${phone}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

pair="$(xcrun simctl pair "${watch}" "${phone}")"
xcrun simctl pair_activate "${pair}" >/dev/null 2>&1 || true
xcrun simctl bootstatus "${phone}" -b >/dev/null
xcrun simctl bootstatus "${watch}" -b >/dev/null
xcrun simctl install "${phone}" "${phone_app}"
xcrun simctl install "${watch}" "${watch_app}"

# A watch simulator turns its screen off, and then a picture times out. Opening the app wakes it.
photo() {
  local try
  for try in 1 2 3 4 5; do
    xcrun simctl launch "${watch}" "${watch_id}" >/dev/null || true
    sleep 4
    if xcrun simctl io "${watch}" screenshot --mask=black "${out}/$1.png" >/dev/null 2>&1; then return 0; fi
    echo "picture $1: try ${try} failed" >&2
  done
  return 1
}
rm -f "${out}/before.png" "${out}/after.png"
photo before

# The same JSON the app writes: one marked amount that no demo data contains.
now="$(python3 -c 'import time; print(time.time()-978307200)')"
snapshot="$(python3 - "${now}" <<'PY'
import json, sys
now = float(sys.argv[1])
print(json.dumps(dict(
    todayRevenue=77731, todayOrders=3, thirtyDayRevenue=177731, thirtyDayOrders=9, monthRevenue=177731,
    monthOrders=9, allTimeRevenue=977731, allTimeOrders=41, currency="USD", lastUpdated=now,
    providerRows=[dict(provider="stripe", orderCount=41, revenueCents=977731, currency="USD")],
    recentRows=[dict(productName="Sync Proof", provider="stripe", amountCents=77731, currency="USD", createdAt=now)])).encode().hex())
PY
)"
xcrun simctl launch "${phone}" "${phone_id}" --skip-onboarding >/dev/null
prefs=""
for _ in $(seq 1 60); do # the app has started once its shared settings folder exists
  prefs="$(xcrun simctl get_app_container "${phone}" "${phone_id}" "${group}" 2>/dev/null || true)/Library/Preferences"
  [[ -d "${prefs}" ]] && break
  sleep 0.5
done
xcrun simctl terminate "${phone}" "${phone_id}" >/dev/null
xcrun simctl spawn "${phone}" defaults write "$(xcrun simctl get_app_container "${phone}" "${phone_id}" "${group}")/Library/Preferences/${group}" sales_snapshot -data "${snapshot}"
xcrun simctl launch "${phone}" "${phone_id}" --skip-onboarding >/dev/null

arrived=""
for _ in $(seq 1 45); do
  store="$(xcrun simctl get_app_container "${watch}" "${watch_id}" "${group}" 2>/dev/null || true)/Library/Preferences/${group}.plist"
  if [[ -f "${store}" ]] && plutil -extract sales_snapshot raw -o - "${store}" 2>/dev/null | base64 -d 2>/dev/null | grep -q '"todayRevenue": *77731'; then
    arrived=yes
    break
  fi
  sleep 2
done
if [[ -z "${arrived}" ]]; then
  echo "FAIL: nothing reached the watch within 90 seconds" >&2
  photo after || true
  exit 1
fi
echo "PASS: the watch stored the summary the iPhone sent (\$777.31 today)"
photo after || { echo "FAIL: the sync worked but no picture could be taken" >&2; exit 3; }
echo "PASS: pictures saved in ${out}"
