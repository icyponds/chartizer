#!/bin/bash
# Idle cost of a build of the Mac app: CPU % and wake-ups a second of a test copy left alone, from proc_pid_rusage
# (no sudo). Not in CI (shared runners are too noisy); run it before and after a change that adds timers or polling.
#
#   scripts/idle-wakeups.sh <app> [state] [seconds] [budget]
#     state: shown (default; the app counts as visible), minimized or hidden (CHARTIZER_WINDOW_STATE)
#     seconds: how long to measure after a minute's settling (default 120)
#     budget: wake-ups a second above which it fails (default 8 shown, 3 minimized / hidden)
#   IDLE_ENV="KEY=VALUE …" passes more debug hooks (e.g. CHARTIZER_SYMBOL=COINBASE:BTC-USD CHARTIZER_INTERVAL=1m).
# The copy (idle-check, or IDLE_NAME) shows AAPL 5m with the default watchlist; its hiding timer is slowed (CHARTIZER_PUSH_EVERY).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=${1:?app}; STATE=${2:-shown}; SECS=${3:-120}
case "$STATE" in shown) BUDGET=${4:-8} ;; minimized|hidden) BUDGET=${4:-3} ;; *) echo "state: shown, minimized or hidden" >&2; exit 2 ;; esac
NAME=${IDLE_NAME:-idle-check}
trap '"$ROOT/scripts/test-copy.sh" stop $NAME >/dev/null 2>&1 || true' EXIT
# shellcheck disable=SC2086
"$ROOT/scripts/test-copy.sh" start $NAME "$APP" -- CHARTIZER_SYMBOL=AAPL CHARTIZER_INTERVAL=5m CHARTIZER_PUSH_EVERY=5 \
  CHARTIZER_WINDOW_STATE="$STATE" CHARTIZER_WINDOW_AFTER=20 ${IDLE_ENV:-} >/dev/null
sleep 2
osascript -e "tell application id \"local.chartizer.tc-$NAME\" to reopen" >/dev/null
PID=$(cat "$ROOT/.test-copies/$NAME/pid")
sleep 60
python3 -I - "$SECS" "$PID" "$BUDGET" "$STATE" <<'PY'
import ctypes, sys, time
lib = ctypes.CDLL('/usr/lib/libproc.dylib')
class TB(ctypes.Structure): _fields_ = [('numer', ctypes.c_uint32), ('denom', ctypes.c_uint32)]
tb = TB(); ctypes.CDLL('/usr/lib/libSystem.dylib').mach_timebase_info(ctypes.byref(tb))
def ru(pid):
    buf = (ctypes.c_uint64 * 40)()   # rusage_info_v2: uuid, user, system, package idle and interrupt wake-ups, …
    if lib.proc_pid_rusage(pid, 2, buf) != 0: sys.exit("idle-wakeups: the copy quit")
    return (buf[2] + buf[3]) * tb.numer / tb.denom / 1e9, buf[4] + buf[5]
secs, pid, budget, state = float(sys.argv[1]), int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
a = ru(pid); t0 = time.time(); time.sleep(secs); b = ru(pid); dt = time.time() - t0
cpu, w = (b[0] - a[0]) / dt * 100, (b[1] - a[1]) / dt
print(f"idle-wakeups: {state}: cpu {cpu:.2f} %, {w:.1f} wake-ups/s over {dt:.0f} s (budget {budget:g})")
sys.exit(1 if w > budget else 0)
PY
