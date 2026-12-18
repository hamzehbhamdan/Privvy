#!/bin/zsh
# Build, install and launch Money in a simulator, skipping the lock (debug builds only).
# Usage: [SIM_UDID=...] [EXTRA_ARGS="-tab spending"] [WAIT=8] tools/run_sim.sh [screenshot.png]
# Tabs: home, spending, budget, investments, accounts. EXTRA_ARGS="-ask" opens the Ask sheet.
set -e
cd "$(dirname "$0")/.."
UDID=${SIM_UDID:-booted}
# xcodebuild needs a real id, so turn "booted" into the id of the running simulator.
if [[ $UDID == booted ]]; then
  UDID=$(xcrun simctl list devices booted | grep -Eo "[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}" | head -1)
  [[ -n $UDID ]] || { echo "No booted simulator: boot one or set SIM_UDID"; exit 1; }
fi
[[ -d Money.xcodeproj ]] || xcodegen generate >/dev/null
xcodebuild -project Money.xcodeproj -scheme Money -destination "id=$UDID" -derivedDataPath .build/DerivedData build 2>&1 | grep -E "error:|BUILD" | head -40
APP=.build/DerivedData/Build/Products/Debug-iphonesimulator/Money.app
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")  # from Config/*.xcconfig
xcrun simctl boot $UDID 2>/dev/null || true
xcrun simctl terminate $UDID $BUNDLE_ID 2>/dev/null || true
xcrun simctl install $UDID $APP
xcrun simctl launch $UDID $BUNDLE_ID -skipLock ${=EXTRA_ARGS:-}
if [[ -n "$1" ]]; then sleep ${WAIT:-8}; xcrun simctl io $UDID screenshot "$1" >/dev/null 2>&1; echo "shot: $1"; fi
