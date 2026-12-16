#!/bin/bash
# Chart pixels and frame times of two builds of the Mac app, side by side in test copies (scripts/test-copy.sh).
#
#   scripts/chart-compare.sh <old app> <new app> [out dir]
#       Pixels: both copies open AAPL daily and go through the same steps over MCP (drawings, indicators, a volume profile, a
#       compare, log, percent, inverted, zoom and pan, a manual price scale, the visual order, chart types, hourly bars in
#       another time zone with this Mac's in a second row). After each
#       step the chart canvas of each is drawn offscreen (ChartCaptures, debug hook CHARTIZER_CHART_PNG) and the PNGs are
#       compared pixel by pixel, and so are the window captures (toolbar, side panels). Frame times: the median `draw` of 30 offscreen draws per step (CHARTIZER_FRAME_BENCH),
#       then, on BTC-USD 1m with live ticks for 20 s, the median of the frames drawn on screen.
#       Exits 1 when any step's pixels differ. Daily stock bars are only stable while the market is closed (or compare
#       two copies of one build first to see what moves between runs).
#       Extra debug hooks for both copies go in CHART_COMPARE_ENV, e.g. CHART_COMPARE_ENV="CHARTIZER_HOVER=420,180" runs
#       every step with the crosshair at that point.
#       CHART_COMPARE_EXPECT="step1 step2" names steps whose differences are intended (a reviewed change, e.g. "intraday"):
#       they are still diffed, printed and listed at the end as declared exceptions, but don't fail the run. Every
#       other step still fails on any difference. Look at that step's images yourself.
#       CHART_COMPARE_ENV_NEW goes to the new copy only (e.g. a debug hook one build has and the other lacks).
# The copies are stopped at the end; PNGs and timings stay in the out dir (default $TMPDIR/chart-compare).
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OLD=${1:?old app}; NEW=${2:?new app}; OUT=${3:-${TMPDIR:-/tmp}/chart-compare}
TC="$ROOT/scripts/test-copy.sh"
mkdir -p "$OUT"

# Pixel diff: count and bounding box of differing pixels.
DIFF="$OUT/pxdiff"
if [ ! -x "$DIFF" ]; then
  cat > "$OUT/pxdiff.swift" <<'SWIFT'
import CoreGraphics
import ImageIO
import Foundation
func load(_ p: String) -> (Int, Int, [UInt8])? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = img.width, h = img.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, buf)
}
let a = CommandLine.arguments
guard let x = load(a[1]), let y = load(a[2]) else { print("unreadable"); exit(2) }
if x.0 != y.0 || x.1 != y.1 { print("size \(x.0)x\(x.1) vs \(y.0)x\(y.1)"); exit(1) }
var n = 0, x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
for i in 0..<(x.0 * x.1) where x.2[i * 4..<i * 4 + 4] != y.2[i * 4..<i * 4 + 4] {
    n += 1
    let px = i % x.0, py = i / x.0
    x0 = min(x0, px); x1 = max(x1, px); y0 = min(y0, py); y1 = max(y1, py)
}
print(n == 0 ? "0 pixels differ (\(x.0)x\(x.1))" : "\(n) pixels differ in x \(x0)...\(x1), y \(y0)...\(y1) (from the top)")
exit(n == 0 ? 0 : 1)
SWIFT
  swiftc -O -o "$DIFF" "$OUT/pxdiff.swift" || exit 2
fi

sock() { # copy: its control socket, where test-copy.sh put it (a short one in /tmp for a long checkout path)
  local s="$ROOT/.test-copies/$1/data/control.sock"
  if (( ${#s} >= 100 )); then s="/tmp/chartizer-local.chartizer.tc-$1.sock"; fi
  echo "$s"
}
mcp() { # copy tool json
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"chart-compare","version":"1"}}}' \
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"$2\",\"arguments\":$3}}" \
    | CHARTIZER_SOCKET="$(sock "$1")" "$ROOT/.test-copies/$1/Chartizer.app/Contents/MacOS/chartizer-mcp" >"$OUT/$1.answer" 2>/dev/null
}
start() { # copy app symbol interval
  "$TC" stop "$1" >/dev/null 2>&1; rm -rf "${OUT:?}/$1"
  local own=""; [ "$1" = cmp-new ] && own=${CHART_COMPARE_ENV_NEW:-}
  "$TC" start "$1" "$2" -- CHARTIZER_SYMBOL="$3" CHARTIZER_INTERVAL="$4" CHARTIZER_CHART_PNG="$OUT/$1" CHARTIZER_FRAME_BENCH=30 ${CHART_COMPARE_ENV:-} $own >/dev/null
  sleep 2; osascript -e "tell application id \"local.chartizer.tc-$1\" to reopen"
}
# The whole window capture too (toolbar, side panels; the canvas painted in as above). What SwiftUI draws over a chart
# (the legends) isn't in the window's layer tree, so neither capture shows it: RustCoreTests checks the legend's numbers.
window_png() { # answer-file out.png
  python3 -I - "$1" "$2" <<'PY'
import base64, re, sys
text = open(sys.argv[1]).read()
m = re.search(r'iVBORw0KGgo[A-Za-z0-9+/=\\]+', text)
if m: open(sys.argv[2], "wb").write(base64.b64decode(m.group(0).replace("\\", "")))
PY
}
capture() { for c in "$@"; do rm -f "$OUT/$c"/chart-* "$OUT/$c/window.png"; mcp "$c" screenshot '{}'; window_png "$OUT/$c.answer" "$OUT/$c/window.png"; done; }
A=cmp-old; B=cmp-new; fail=0; declared=""
expected() { case " ${CHART_COMPARE_EXPECT:-} " in *" $1 "*) return 0;; esac; return 1; }
check() { # step result-of-pxdiff rc
  [ "$3" = 0 ] && return 0
  if expected "$1"; then declared="$declared
  $1: $2"; else fail=1; fi
}
trap '"$TC" stop $A >/dev/null 2>&1; "$TC" stop $B >/dev/null 2>&1' EXIT

step() { # name wait [tool json]...
  local name=$1 wait=$2; shift 2
  while [ $# -gt 0 ]; do mcp $A "$1" "$2"; mcp $B "$1" "$2"; shift 2; done
  sleep "$wait"; capture $A $B
  for f in "$OUT/$A"/chart-*.png; do
    [ -f "$f" ] || { echo "$name: no chart captured"; fail=1; continue; }
    local k; k=$(basename "$f" .png)
    local rc=0; r=$("$DIFF" "$f" "$OUT/$B/$k.png") || rc=$?; check "$name" "$k: $r" $rc
    printf '%-8s %s: %s\n         old %s         new %s\n' "$name" "$k" "$r" "$(cat "$OUT/$A/$k.txt" 2>/dev/null)" "$(cat "$OUT/$B/$k.txt" 2>/dev/null)"
    cp "$f" "$OUT/$name-$k-old.png"; cp "$OUT/$B/$k.png" "$OUT/$name-$k-new.png"
  done
  if [ -f "$OUT/$A/window.png" ] && [ -f "$OUT/$B/window.png" ]; then
    local rc=0; r=$("$DIFF" "$OUT/$A/window.png" "$OUT/$B/window.png") || rc=$?; check "$name" "window: $r" $rc
    printf '%-8s window: %s\n' "$name" "$r"
    cp "$OUT/$A/window.png" "$OUT/$name-window-old.png"; cp "$OUT/$B/window.png" "$OUT/$name-window-new.png"
  fi
}

start $A "$OLD" AAPL 1d; start $B "$NEW" AAPL 1d; sleep 12
step base 2
step drawings 2 add_drawing '{"tool":"Trend line","points":[{"time":"2026-03-02","price":215},{"time":"2026-10-01","price":300}]}' \
  add_drawing '{"tool":"Rectangle","points":[{"time":"2025-11-03","price":260},{"time":"2026-01-05","price":285}]}' \
  add_drawing '{"tool":"Fib retracement","points":[{"time":"2026-04-01","price":200},{"time":"2026-08-03","price":290}]}' \
  add_drawing '{"tool":"Parallel channel","points":[{"time":"2025-08-01","price":200},{"time":"2025-12-01","price":270},{"time":"2025-10-01","price":215}]}' \
  add_drawing '{"tool":"Long position","points":[{"time":"2026-11-02","price":320},{"time":"2026-12-01","price":345},{"time":"2026-12-01","price":305}]}' \
  add_drawing '{"tool":"Ray","points":[{"time":"2025-09-02","price":230},{"time":"2025-10-01","price":245}]}' \
  add_drawing '{"tool":"Horizontal ray","points":[{"time":"2026-06-01","price":250}]}' \
  add_drawing '{"tool":"Date & price range","points":[{"time":"2026-05-01","price":210},{"time":"2026-07-01","price":240}]}'
step studies 3 add_indicator '{"name":"Bollinger Bands"}' add_indicator '{"name":"RSI"}' add_indicator '{"name":"Volume Profile (Visible Range)"}'
step compare 6 add_compare '{"symbol":"MSFT"}'
step panes 3 add_indicator '{"name":"MACD"}' move_pane '{"id":"MACD","index":0}'
step log 2 set_toggles '{"log":true}'
step percent 2 set_toggles '{"log":false,"percent":true}'
step invert 2 set_toggles '{"percent":false,"invert":true}'
step zoom 2 set_toggles '{"invert":false}' set_zoom '{"width":60}' pan_chart '{"bars":20}'
step manual 2 set_price_scale '{"auto":false,"stretch":1.4,"shift":5}'
step order 2 set_price_scale '{"auto":true}' set_visual_order '{"item":"volume","move":"front"}'
step line 2 set_chart_type '{"type":"Line"}'
step bars 2 set_chart_type '{"type":"Bars"}'
# Intraday times in another zone with this Mac's in a second row (axis and crosshair). Live bars while the market is open.
step intraday 6 set_time_zone '{"zone":"Asia/Tokyo","show_local":true}' set_timeframe '{"timeframe":"1h"}'

# Live ticks: frames drawn on screen while BTC-USD 1m ticks.
for c in $A $B; do "$TC" stop $c >/dev/null 2>&1; done
start $A "$OLD" BTC-USD 1m; start $B "$NEW" BTC-USD 1m; sleep 10
for c in $A $B; do mcp $c add_indicator '{"name":"Bollinger Bands"}'; mcp $c add_indicator '{"name":"RSI"}'; done
capture $A $B; sleep 20; capture $A $B
echo "ticks    old $(cat "$OUT/$A/chart-0.txt" 2>/dev/null)"
echo "         new $(cat "$OUT/$B/chart-0.txt" 2>/dev/null)"
if [ -n "$declared" ]; then
  echo "Declared exceptions (CHART_COMPARE_EXPECT=\"$CHART_COMPARE_EXPECT\"), not counted as failures:$declared"
  [ -n "${GITHUB_STEP_SUMMARY:-}" ] && printf '### Declared chart differences (not failures)\n```%s\n```\n' "$declared" >> "$GITHUB_STEP_SUMMARY"
fi
exit $fail
