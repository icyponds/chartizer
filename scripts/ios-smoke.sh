#!/bin/sh
# iOS smoke test: a fresh install on a new, throwaway simulator must start with the shipped defaults (the same as the
# Mac: Defaults.swift, LocalWatchlists.defaults) and open each tab. Builds the simulator app first unless SKIP_BUILD=1;
# the app is taken from $CHARTIZER_DIST (default dist), where ./build-ios.sh sim puts it.
# Usage: scripts/ios-smoke.sh [device type, default "iPhone 18 Pro"]
cd "$(dirname "$0")/.." || exit 1
set -e
[ "$SKIP_BUILD" = 1 ] || ./build-ios.sh sim >/dev/null 2>&1 || { echo "FAIL: the iOS simulator app did not build (./build-ios.sh sim)"; exit 1; }
APP=${CHARTIZER_DIST:-dist}/Chartizer-iOS-sim.app; BID=io.github.icypools.chartizer
[ -d "$APP" ] || { echo "No $APP"; exit 1; }
RT=$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS-[0-9-]*' | tail -1)
DEV=$(xcrun simctl create chartizer-smoke "${1:-iPhone 18 Pro}" "$RT")
OUT=$(mktemp -d)
cleanup() { xcrun simctl shutdown "$DEV" >/dev/null 2>&1 || true; xcrun simctl delete "$DEV" >/dev/null 2>&1 || true; rm -rf "$OUT"; }
trap cleanup EXIT
xcrun simctl boot "$DEV"; xcrun simctl bootstatus "$DEV" -b >/dev/null
xcrun simctl install "$DEV" "$APP"
status=0
for tab in watchlists chart search settings; do
  SIMCTL_CHILD_CHARTIZER_SELFTEST=1 SIMCTL_CHILD_CHARTIZER_TAB=$tab xcrun simctl launch --terminate-running-process "$DEV" "$BID" >/dev/null
  sleep 8
  xcrun simctl io "$DEV" screenshot "$OUT/$tab.png" >/dev/null 2>&1
  pgrep -f "$BID" >/dev/null 2>&1 || true
  [ -s "$OUT/$tab.png" ] || { echo "FAIL: no screen for the $tab tab"; status=1; }
done
DATA=$(xcrun simctl get_app_container "$DEV" "$BID" data)
REPORT="$DATA/Documents/selftest.json"
[ -f "$REPORT" ] || { echo "FAIL: the app wrote no selftest.json (did it crash?)"; exit 1; }
if grep -q '"ok" : true' "$REPORT"; then echo "iOS smoke test: OK (first-run defaults match, 4 tabs open)"
else echo "FAIL: first-run state differs from the shipped defaults:"; cat "$REPORT"; status=1; fi
[ -n "$KEEP_SCREENS" ] && { mkdir -p "$KEEP_SCREENS"; cp "$OUT"/*.png "$KEEP_SCREENS"/; echo "Screens in $KEEP_SCREENS"; }
exit $status
