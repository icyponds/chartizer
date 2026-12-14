#!/bin/sh
# iOS gesture tests (apps/apple/ios/UITests): long-presses, menus, pinches, drags and double-taps in the running app, on a fresh
# throwaway simulator that is deleted afterwards. Screenshots from each test are exported to $SHOTS if set.
# Usage: scripts/ios-ui-tests.sh [device type, default "iPhone 17 Pro"] [-only-testing:ChartizerUITests/GestureTests/testX]
cd "$(dirname "$0")/.." || exit 1
set -e
# simctl can touch the terminal from the background while shutting the device down; on a CI runner that stopped the
# script with SIGTTIN (exit 149) after the tests had passed. Ignore the terminal-access stop signals.
trap '' TTIN TTOU
(cd apps/apple/ios && xcodegen generate --quiet)
RT=$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS-[0-9-]*' | tail -1)
DEV=$(xcrun simctl create chartizer-uitests "${1:-iPhone 17 Pro}" "$RT")
OUT=$(mktemp -d)
DD=$(mktemp -d)
# xcodebuild can leave the device shutting down for a while, and delete fails until it has: retry.
# The script's own result is kept: cleanup never changes the exit code.
cleanup() {
  rc=$?
  xcrun simctl shutdown "$DEV" >/dev/null 2>&1
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do xcrun simctl delete "$DEV" >/dev/null 2>&1 && break; sleep 3; done
  xcrun simctl list devices 2>/dev/null | grep -q "$DEV" && echo "Note: could not delete the throwaway simulator $DEV"
  rm -rf "$OUT" "$DD"
  exit $rc
}
trap cleanup EXIT
trap 'exit 130' INT TERM
shift 2>/dev/null || true
status=0
xcodebuild test -quiet -project apps/apple/ios/ChartizerMobile.xcodeproj -scheme Chartizer -destination "id=$DEV" \
  -derivedDataPath "$DD" -resultBundlePath "$OUT/r.xcresult" CODE_SIGNING_ALLOWED=NO "$@" || status=$?
if [ -n "$SHOTS" ]; then
  mkdir -p "$SHOTS"
  xcrun xcresulttool export attachments --path "$OUT/r.xcresult" --output-path "$SHOTS" >/dev/null 2>&1 && echo "Screenshots in $SHOTS"
fi
[ $status = 0 ] || xcrun xcresulttool get test-results tests --path "$OUT/r.xcresult" 2>/dev/null | python3 -c '
import json, sys
def walk(n):
    if n.get("nodeType") == "Failure Message": print("  " + n.get("name", "")[:400])
    for c in n.get("children", []): walk(c)
for t in json.load(sys.stdin).get("testNodes", []): walk(t)' || true
[ $status = 0 ] && echo "iOS UI tests: OK" || echo "iOS UI tests: FAILED"
exit $status
