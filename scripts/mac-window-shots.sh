#!/bin/bash
# Captures every window a running Mac test copy has (the main window and panels such as Financials or the theme
# editor, hidden below the desktop picture by CHARTIZER_HIDDEN=1) with `screencapture -l <window id>`, nothing else on
# the screen: <prefix>-<n>.png, largest window first. For CI captures (apple.yml) and local evidence runs.
# Usage: scripts/mac-window-shots.sh <pid> <prefix>
set -u
pid=${1:?pid}; prefix=${2:?prefix}
ids=$(swift - "$pid" 2>/dev/null <<'SWIFT'
import CoreGraphics
let pid = Int32(CommandLine.arguments[1]) ?? 0
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }
    .compactMap { w -> (Int, Double)? in
        guard let id = w[kCGWindowNumber as String] as? Int, let b = w[kCGWindowBounds as String] as? [String: Double],
              let wd = b["Width"], let h = b["Height"], wd > 200, h > 150 else { return nil }
        return (id, wd * h)
    }
    .sorted { $0.1 > $1.1 }
print(mine.map { String($0.0) }.joined(separator: " "))
SWIFT
)
n=0
for id in $ids; do
  n=$((n + 1))
  screencapture -x -o -l "$id" "$prefix-$n.png" 2>/dev/null || echo "mac-window-shots: window $id not captured"
done
echo "mac-window-shots: $n window(s) of pid $pid -> $prefix-*.png"
