#!/bin/bash
# Feature screenshots on the CI emulator (android.yml): menus and sheets opened by debug extras, on demo data.
set -u
APP=io.github.chartizer
OUT=apps/android/shots
launch() { # tag, extras…: a fresh start (settings cleared)
  local tag=$1; shift
  timeout 30 adb shell pm clear $APP >/dev/null
  timeout 40 adb shell am start -n $APP/.MainActivity --es demo 1 --es ci_ready "$tag" "$@" >/dev/null || echo "  start timed out"
}
shot() { # name, extras…: captured once the app says it has settled (Ci.kt, wait-ready.sh). A launch that stalls on
  # the emulator (now and then the app never gets past its splash screen) is tried once more.
  local name=$1; shift
  local tag="$name-$RANDOM"
  echo "shot $name"
  launch "$tag" "$@"
  if ! bash apps/android/ci/wait-ready.sh "$tag" 30; then
    echo "  launching again"
    timeout 30 adb shell am force-stop $APP
    tag="$name-$RANDOM"
    launch "$tag" "$@"
    bash apps/android/ci/wait-ready.sh "$tag" 45
  fi
  timeout 30 adb exec-out screencap -p > "$OUT/$name.png" || echo "  screencap timed out"
  timeout 30 adb shell am force-stop $APP
}
q() { printf "'%s'" "$1"; } # quoted for the device's shell

OPS='[{"op":"newList","name":"Swing trades","id":"B0000000-0000-4000-8000-000000000001"},{"op":"addSection","name":"Semis"},{"op":"add","symbol":"NVDA","section":"SEMIS"},{"op":"add","symbol":"AMD"},{"op":"add","symbol":"TSM"},{"op":"addSection","name":"Energy"},{"op":"add","symbol":"XOM"},{"op":"add","symbol":"USOIL"}]'
SET='{"studies":[{"id":"A","kind":"Bollinger Bands","params":[20,2],"colorHex":"#7E57C2"},{"id":"B","kind":"RSI","params":[9],"colorHex":"#E91E63","style":{"source":"hl2"}}],"movingAverages":[{"id":"1","kind":"EMA","length":21,"colorHex":"#FF9800"},{"id":"2","kind":"HMA","length":55,"colorHex":"#00897B","width":2},{"id":"3","kind":"SMA","length":200,"colorHex":"#212121"}]}'

adb shell "cmd uimode night no"
for p in lists row:3 add; do shot "watchlist-${p/:/-}" --es tab watchlist --es popup $p --es watchlist_ops "$(q "$OPS")"; done
for p in studies averages; do shot "settings-$p" --es popup $p --es settings "$(q "$SET")"; done
shot drawings --es draw_demo 1
adb shell "cmd uimode night yes"
shot drawings-dark --es draw_demo 1
adb shell "cmd uimode night no"
shot compare --es compare "$(q 'QQQ,IWM,NVDA/AMD')"
shot compare-dialog --es compare "$(q 'QQQ,AAPL/MSFT')" --es popup compare
shot search-toyota --es search toyota
shot grid-2x2 --es grid 2x2 --es interval D
# Dragged dividers (rows 65/35, the top row's cells 60/40) and the shared crosshair across the charts.
shot grid-dragged --es grid 2x2 --es grid_sizes "$(q '0.65,0.35;0.6,0.4;0.5,0.5')" --es interval D --es hover "$(q '100,150')"
# Crypto from Kraken, Binance and OKX (public market data: demo off, generated bars only if the network fails).
shot kraken-btc --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'KRAKEN:BTCUSD')" --es interval 4h
shot binance-btc --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'BINANCE:BTCUSDT')" --es interval 1h
shot okx-btc --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'OKX:BTCUSDT')" --es interval D
shot search-btc-venues --es search btc
shot grid-sheet --es popup grid
shot layouts-menu --es popup layouts
shot events-card --es events card
shot extended-line --es symbol AAPL --es interval D --es ext_line 1
shot financials-eps --es popup financials
shot financials-overview --es popup financials-overview
shot financials-annual --es popup financials-annual
shot financials-estimates --es popup financials-estimates
shot financials-dividends --es popup financials-dividends
shot financials-statements --es popup financials-statements
shot curve-crude --es symbol "$(q 'CL1!')" --es popup curve --es overlays "$(q '1M,1Y')"
shot options-chain --es popup options
shot options-condor --es popup "$(q 'options:Iron condor')"
shot portfolios --es popup portfolios
shot settings-tab --es tab settings
shot settings-zones --es tab settings --es popup zones
shot theme-editor --es tab settings --es popup theme-edit
shot sync-settings --es tab settings --es popup sync --es sync_demo 1
shot data-sources --es tab settings --es popup data-sources
shot theme-custom-dark --es popup theme-demo --es prefs "$(q '{"appearance":"dark"}')"
shot theme-midnight --es prefs "$(q '{"appearance":"dark","darkTheme":"midnight","chart.timeZone":"Asia/Tokyo"}')"
# Watchlist tick flash (demo: a forced flash kept lit on SPY's row), futures names under the tickers.
shot tick-flash --es tab watchlist --es flash SPY
FUT='[{"op":"newList","name":"Futures","id":"B0000000-0000-4000-8000-000000000002"},{"op":"add","symbol":"ZC1!"},{"op":"add","symbol":"ZCZ26"},{"op":"add","symbol":"CL2!"},{"op":"add","symbol":"ES1!"},{"op":"add","symbol":"GC1!"},{"op":"add","symbol":"SPY"}]'
shot futures-names --es tab watchlist --es watchlist_ops "$(q "$FUT")"
# Custom starred timeframes as chips, with the grouped picker open.
shot timeframes-custom --es prefs "$(q '{"tf.favorites":["1m","2h","D","W"]}')" --es popup timeframes
# Inverted scale with the price axis stretched.
shot scale-inverted --es interval D --es scale "$(q 'invert,stretch')"
# Volume profiles (visible range and fixed period) and net dollar volume (public market data; generated bars on failure).
shot volume-profile --es demo "$(q '')" --es demo_fallback 1 --es symbol SPY --es interval D --es studies "$(q 'VPVR,VP')"
shot net-volume --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'COINBASE:BTCUSD')" --es interval D --es studies "$(q 'Net $ Vol')"
# Ticker logos: company logos and coin icons from the web (cached by the core), flags, commodity icons, metals, a
# formula's two legs (logo_kind's rule). Network: give the downloads time.
LOGOS='[{"op":"newList","name":"Logos","id":"B0000000-0000-4000-8000-000000000003"},{"op":"add","symbol":"AAPL"},{"op":"add","symbol":"MSFT"},{"op":"add","symbol":"COINBASE:BTCUSD"},{"op":"add","symbol":"US10Y"},{"op":"add","symbol":"NIKKEI"},{"op":"add","symbol":"GC1!"},{"op":"add","symbol":"CL1!"},{"op":"add","symbol":"ZC1!"},{"op":"add","symbol":"VIX"},{"op":"add","symbol":"NVDA/AMD"}]'
shot logos --es tab watchlist --es watchlist_ops "$(q "$LOGOS")"
shot financials-logo --es popup financials --es symbol AAPL
# Chart style settings: extended-hours shading in a set color and opacity, the sheet open.
shot style-sheet --es popup style --es symbol AAPL --es interval 15m --es prefs "$(q '{"chart.extHoursColor":"#2962FF","chart.extHoursOpacity":30}')"
shot ext-hours --es symbol AAPL --es interval 15m --es prefs "$(q '{"chart.extHoursColor":"#2962FF","chart.extHoursOpacity":30}')"
# Watchlist tab strip (several lists) with the Semis section folded.
shot watchlist-collapsed --es tab watchlist --es watchlist_ops "$(q "$OPS")" --es collapse SEMIS
# Watchlist badges: D (delayed: Tokyo, London) and EOD (FRED) beside the names, a post-market price under AAPL's.
BADGES='[{"op":"newList","name":"Badges","id":"B0000000-0000-4000-8000-000000000004"},{"op":"add","symbol":"AAPL"},{"op":"add","symbol":"7203.T"},{"op":"add","symbol":"VOD.L"},{"op":"add","symbol":"FRED:SOFR"},{"op":"add","symbol":"US10Y"}]'
shot watchlist-badges --es tab watchlist --es watchlist_ops "$(q "$BADGES")" --es ext_demo AAPL
# Chart style saved with the chart's settings: an area chart with a thick pink line and a heavy fill; thin bars.
shot style-area --es interval D --es settings "$(q '{"chartStyle":{"type":"Area","areaOpacity":0.5,"lineWidth":3,"lineColor":"#E91E63"}}')"
shot style-thin-candles --es interval D --es settings "$(q '{"chartStyle":{"type":"Candles","thickness":0.25,"monoBars":false,"upBody":"#2962FF","downBody":"#FF9800"}}')"
# Settings export / import (the buttons' core calls, debug hook settings_io): the outcome in the Sync section, then
# the imported watchlist in the tab strip.
shot settings-file --es tab settings --es popup sync --es settings_io 1
shot settings-file-imported --es tab watchlist --es settings_io 1
# Zoom remembered as a candle width: a saved 18-point width shown on a daily and on an hourly chart alike.
shot zoom-daily --es interval D --es settings "$(q '{"zoom":{"*|w":18}}')"
shot zoom-hourly --es interval 1h --es settings "$(q '{"zoom":{"*|w":18}}')"
# Indicator pane axis stretch: RSI's pane squeezed by a drag on its axis (saved with the indicator), MACD's untouched.
shot pane-unstretched --es interval D --es studies "$(q 'RSI,MACD')"
shot pane-stretch --es interval D --es studies "$(q 'RSI,MACD')" --es pane_drag 90
# VWAP anchored to the month with ±1σ and ±2σ bands, and its settings (anchor, bands, fill).
VW='{"studies":[{"id":"V","kind":"VWAP","params":[1,2,3],"colorHex":"#2962FF","vw":{"anchor":"M","bands":[true,true,false],"fill":true}}]}'
shot vwap-month-bands --es interval 1h --es settings "$(q "$VW")"
shot vwap-settings --es interval 1h --es popup studies --es settings "$(q "$VW")"
# Dates with a calendar and quick dates: the portfolio editor's start date.
shot portfolio-date --es popup portfolio-edit
# The drawing tools strip folded to one button (and unfolded in the drawings shot above).
shot drawing-rail-folded --es draw_demo 1 --es rail_folded 1
# A perpetual's funding and open interest under the Feed chip; an index name's source (and its menu: Automatic,
# Hyperliquid perpetual, CME futures, cash index); NAS100 picked from the perpetual shows its funding line.
shot perp-funding --es symbol "$(q 'HYPERLIQUID:BTCUSD.P')" --es interval 1h
shot index-feed --es symbol NAS100 --es interval 1h
shot index-feed-menu --es symbol NAS100 --es interval 1h --es popup index-feed
shot index-feed-perp --es symbol NAS100 --es interval 1h --es index_feed perp
# Options: the Columns choice (each side; strikes, All, Greeks above the chain), a chain with the chosen columns,
# a saved strategy (Saved menu open), the payoff zoomed in, and the title's symbol switcher.
shot options-columns --es popup options-columns
shot options-chain-columns --es popup options --es raw_prefs "$(q '{"options.columns.phone":["iv","delta","bid","ask"],"options.strikes":6}')"
shot options-saved --es popup "$(q 'options:Iron condor|save=Weekly condor')"
shot options-payoff-zoom --es popup "$(q 'options:Bull call spread|zoom=0.4')"
shot financials-switcher --es popup financials --es panel_search 1
# A tapped line, volume or pane: selected (drawn stronger) with its Remove / Hide bar; Arrange all, front to back.
shot select-volume --es select_series volume
shot select-pane --es studies RSI --es select_series pane
shot arrange-all --es studies "$(q 'BB,VWAP')" --es popup arrange
# Undo / redo of your own changes: an indicator removed, the menu with Undo; and undone (the indicator back, Redo on).
shot undo-menu --es studies "$(q 'RSI,MACD')" --es popup undo
adb logcat -c
shot undone --es studies "$(q 'RSI,MACD')" --es popup undone
adb logcat -d -s Chartizer > "$OUT/logcat-undone.txt" || true
# Menus mark the current choice with a checkmark: the chart type, a crypto Feed menu, the layouts.
shot menu-type-check --es popup type-menu
shot menu-layouts-check --es popup layouts
# The chart style sheet once the app is up (the first shot can catch the launch screen).
shot style-sheet-full --es popup style
# README features: two more chart types, log and percent scale, the 12-month timeframe, the time axis in another
# zone with the emulator's own as a second row (intraday), another index name's sources and the search across FX,
# bonds and economic data.
shot type-heikin-ashi --es interval D --es settings "$(q '{"chartStyle":{"type":"Heikin-Ashi"}}')"
shot type-baseline --es interval D --es settings "$(q '{"chartStyle":{"type":"Baseline"}}')"
shot scale-log --es interval D --es scale log
shot scale-percent --es interval D --es scale percent
shot tf-12m --es symbol SPY --es interval 12M
shot tz-tokyo-15m --es symbol AAPL --es interval 15m --es prefs "$(q '{"chart.timeZone":"Asia/Tokyo","chart.showLocalTime":true}')"
shot index-feed-menu-us500 --es symbol US500 --es interval 1h --es popup index-feed
shot search-eurusd --es search eurusd
shot search-us10y --es search us10y
shot search-unrate --es search unrate
# The volume and the moving averages are indicators: their cards in the indicator settings (Shown, Remove); then
# removed, the price takes the volume's band. Last: these shots save the chart without them.
shot settings-builtins --es popup studies
shot volume-removed --es interval D --es studies "$(q '-Vol,RSI')"
shot volume-and-averages-removed --es interval D --es studies "$(q '-Vol,-MA')"
