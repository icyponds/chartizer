#!/bin/sh
# iOS smoke test: a fresh install on a new, throwaway simulator must start with the shipped defaults (the same as the
# Mac: Defaults.swift, LocalWatchlists.defaults) and open each tab. Builds the simulator app first unless SKIP_BUILD=1;
# the app is taken from $CHARTIZER_DIST (default dist), where ./build.sh ios sim puts it.
# Usage: scripts/ios-smoke.sh [device type, default "iPhone 18 Pro"]
cd "$(dirname "$0")/.." || exit 1
set -e
[ "$SKIP_BUILD" = 1 ] || ./build.sh ios sim >/dev/null 2>&1 || { echo "FAIL: the iOS simulator app did not build (./build.sh ios sim)"; exit 1; }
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
# With KEEP_SCREENS, the README's features too (after the first-run check, so they don't change it): each a fresh
# launch with debug hooks (CLAUDE.md), name then KEY=VALUE pairs for the app.
shot() {
  name=$1; shift; vars=""
  for kv in "$@"; do vars="$vars SIMCTL_CHILD_$kv"; done
  env $vars xcrun simctl launch --terminate-running-process "$DEV" "$BID" >/dev/null || echo "$name did not launch"
  sleep 10
  xcrun simctl io "$DEV" screenshot "$OUT/$name.png" >/dev/null 2>&1 || echo "no screen for $name"
}
if [ -n "$KEEP_SCREENS" ]; then
  shot type-heikin-ashi CHARTIZER_TAB=chart CHARTIZER_DO=type:heikin
  shot type-baseline CHARTIZER_TAB=chart CHARTIZER_DO=type:baseline
  shot scale-log CHARTIZER_TAB=chart CHARTIZER_DO=log
  shot scale-percent CHARTIZER_TAB=chart CHARTIZER_DO=pct
  shot tf-12m CHARTIZER_TAB=chart CHARTIZER_SYMBOL=SPY CHARTIZER_INTERVAL=12M
  shot aapl-15m CHARTIZER_TAB=chart CHARTIZER_SYMBOL=AAPL CHARTIZER_INTERVAL=15m
  shot btc-chart CHARTIZER_TAB=chart CHARTIZER_SYMBOL=COINBASE:BTCUSD CHARTIZER_INTERVAL=1h
  shot us500-chart CHARTIZER_TAB=chart CHARTIZER_SYMBOL=US500 CHARTIZER_INTERVAL=1h
  shot compare-formula CHARTIZER_TAB=chart CHARTIZER_COMPARE=MSFT,NVDA/AMD
  shot studies-vwap-rsi CHARTIZER_TAB=chart CHARTIZER_SYMBOL=SPY CHARTIZER_INTERVAL=1h CHARTIZER_STUDIES=VWAP,VPVR,RSI
  shot sheet-indicators CHARTIZER_TAB=chart CHARTIZER_SHEET=indicators
  shot sheet-ma CHARTIZER_TAB=chart CHARTIZER_SHEET=ma
  shot sheet-study CHARTIZER_TAB=chart CHARTIZER_STUDIES=RSI CHARTIZER_SHEET=study
  shot sheet-style CHARTIZER_TAB=chart CHARTIZER_SHEET=style
  shot sheet-financials CHARTIZER_TAB=chart CHARTIZER_SYMBOL=AAPL CHARTIZER_SHEET=financials
  shot sheet-options-strategy CHARTIZER_TAB=chart CHARTIZER_SYMBOL=AAPL CHARTIZER_SHEET=options CHARTIZER_OPTIONS_PAGE=strategy CHARTIZER_DO=strategy:iron_condor
  shot sheet-curve CHARTIZER_TAB=chart CHARTIZER_SYMBOL=CL1! CHARTIZER_SHEET=curve
  shot sheet-portfolio CHARTIZER_TAB=chart CHARTIZER_SHEET=portfolio
  shot search-eurusd CHARTIZER_TAB=search CHARTIZER_QUERY=eurusd
  shot search-us10y CHARTIZER_TAB=search CHARTIZER_QUERY=us10y
  shot search-unrate CHARTIZER_TAB=search CHARTIZER_QUERY=unrate
  shot settings-chart CHARTIZER_TAB=settings CHARTIZER_SETTINGS_PAGE=chart
  shot settings-data CHARTIZER_TAB=settings CHARTIZER_SETTINGS_PAGE=data
  shot settings-sync CHARTIZER_TAB=settings CHARTIZER_SETTINGS_PAGE=sync
  shot settings-appearance CHARTIZER_TAB=settings CHARTIZER_SETTINGS_PAGE=appearance
fi
[ -n "$KEEP_SCREENS" ] && { mkdir -p "$KEEP_SCREENS"; cp "$OUT"/*.png "$KEEP_SCREENS"/; echo "Screens in $KEEP_SCREENS"; }
exit $status
