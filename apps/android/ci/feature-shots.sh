#!/bin/bash
# Feature screenshots on the CI emulator (android.yml): menus and sheets opened by debug extras, on demo data.
set -u
APP=io.github.chartizer
OUT=apps/android/shots
shot() { # name, extras…; WAIT=<seconds> before the capture (default 8)
  local name=$1; shift
  echo "shot $name"
  timeout 30 adb shell pm clear $APP >/dev/null
  timeout 40 adb shell am start -W -n $APP/.MainActivity --es demo 1 "$@" >/dev/null || echo "  start timed out"
  sleep "${WAIT:-8}"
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
WAIT=20 shot kraken-btc --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'KRAKEN:BTCUSD')" --es interval 4h
WAIT=20 shot binance-btc --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'BINANCE:BTCUSDT')" --es interval 1h
WAIT=20 shot okx-btc --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'OKX:BTCUSDT')" --es interval D
shot search-btc-venues --es search btc
shot grid-sheet --es popup grid
shot layouts-menu --es popup layouts
shot events-card --es events card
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
WAIT=25 shot volume-profile --es demo "$(q '')" --es demo_fallback 1 --es symbol SPY --es interval D --es studies "$(q 'VPVR,VP')"
WAIT=25 shot net-volume --es demo "$(q '')" --es demo_fallback 1 --es symbol "$(q 'COINBASE:BTCUSD')" --es interval D --es studies "$(q 'Net $ Vol')"
# Ticker logos: company logos and coin icons from the web (cached by the core), flags, commodity icons, metals, a
# formula's two legs (logo_kind's rule). Network: give the downloads time.
LOGOS='[{"op":"newList","name":"Logos","id":"B0000000-0000-4000-8000-000000000003"},{"op":"add","symbol":"AAPL"},{"op":"add","symbol":"MSFT"},{"op":"add","symbol":"COINBASE:BTCUSD"},{"op":"add","symbol":"US10Y"},{"op":"add","symbol":"NIKKEI"},{"op":"add","symbol":"GC1!"},{"op":"add","symbol":"CL1!"},{"op":"add","symbol":"ZC1!"},{"op":"add","symbol":"VIX"},{"op":"add","symbol":"NVDA/AMD"}]'
WAIT=20 shot logos --es tab watchlist --es watchlist_ops "$(q "$LOGOS")"
WAIT=15 shot financials-logo --es popup financials --es symbol AAPL
# Chart style settings: extended-hours shading in a set color and opacity, the sheet open.
shot style-sheet --es popup style --es symbol AAPL --es interval 15m --es prefs "$(q '{"chart.extHoursColor":"#2962FF","chart.extHoursOpacity":30}')"
shot ext-hours --es symbol AAPL --es interval 15m --es prefs "$(q '{"chart.extHoursColor":"#2962FF","chart.extHoursOpacity":30}')"
