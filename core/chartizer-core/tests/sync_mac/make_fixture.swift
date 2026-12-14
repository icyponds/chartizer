// Makes this fixture with the Mac's own merge code: CloudSync.swift's file list and three-way merge, taken verbatim,
// driven by the syncNow loop below (plain file I/O instead of NSFileCoordinator, same order of writes).
//
//   SRC=apps/apple/Sources/ChartizerCore/CloudSync.swift; T=$(mktemp -d)
//   { echo 'import Foundation'; echo 'enum CS {'; sed -n '/static let files:/,/^    \]$/p' $SRC
//     sed -n '/static func equal(_ a: Data/,/^    }$/p' $SRC
//     sed -n '/private func keepLocalOnly/,/^    }$/p' $SRC | sed 's/private func/static func/'
//     sed -n '/MARK: Three-way JSON merge/,/MARK: Export/p' $SRC | sed '$d'; echo '}'; } > $T/extracted.swift
//   cp core/chartizer-core/tests/sync_mac/make_fixture.swift $T/main.swift   # top-level code goes in main.swift
//   swiftc -O $T/extracted.swift $T/main.swift -o $T/macsync
//   $T/macsync core/chartizer-core/tests/sync_mac
//
// folder/: a sync folder the Mac wrote (two passes, so with .bak copies); device/: another device's files, never
// synced, edited later; expected/: the device's files and the folder after the Mac's engine synced them.

import Foundation

// The syncNow loop of CloudSync.swift with plain file I/O in place of NSFileCoordinator (same order of writes).
func pretty(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) }
func modified(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
func writeRemote(_ d: Data, _ u: URL) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: u.path) { let bak = u.appendingPathExtension("bak"); try? fm.removeItem(at: bak); try? fm.copyItem(at: u, to: bak) }
    try d.write(to: u, options: .atomic)
}
@discardableResult func syncNow(localDir: URL, dir: URL) throws -> [String] {
    let baseDir = localDir.appendingPathComponent(".sync-base", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    var changed: [String] = []
    for (name, localOnly) in CS.files {
        let lURL = localDir.appendingPathComponent(name), rURL = dir.appendingPathComponent(name)
        let bURL = baseDir.appendingPathComponent(name)
        let L = try? Data(contentsOf: lURL)
        let R = try? Data(contentsOf: rURL)
        let B = try? Data(contentsOf: bURL)
        let lr = CS.equal(L, R), lb = CS.equal(L, B), rb = CS.equal(R, B)
        if lr { if let L, !lb { try L.write(to: bURL, options: .atomic) }; continue }
        if lb, let R {
            let merged = try CS.keepLocalOnly(R, from: L, keys: localOnly)
            try merged.write(to: lURL, options: .atomic); try merged.write(to: bURL, options: .atomic)
            if merged != R { try writeRemote(merged, rURL) }
            changed.append("\(name) ← iCloud")
        } else if rb || R == nil, let L {
            try writeRemote(L, rURL); try L.write(to: bURL, options: .atomic)
            changed.append("\(name) → iCloud")
        } else if let L, let R {
            let lNewer = modified(lURL) >= modified(rURL)
            let merged = try CS.mergeJSON(base: B, local: L, remote: R, localNewer: lNewer, localOnly: localOnly)
            if merged != L { try merged.write(to: lURL, options: .atomic) }
            if merged != R { try writeRemote(merged, rURL) }
            try merged.write(to: bURL, options: .atomic)
            changed.append("\(name) merged")
        }
    }
    return changed
}

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
for sub in ["folder", "device", "expected"] { try? fm.removeItem(at: out.appendingPathComponent(sub)) }
let tmp = fm.temporaryDirectory.appendingPathComponent("czmacsync-\(UUID().uuidString)")
let mac = tmp.appendingPathComponent("mac"), folder = out.appendingPathComponent("folder")
let device = out.appendingPathComponent("device"), expected = out.appendingPathComponent("expected")
for d in [mac, folder, device, expected] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
func put(_ dir: URL, _ name: String, _ o: Any) { try! pretty(o).write(to: dir.appendingPathComponent(name)) }
func touch(_ dir: URL, _ t: Double) {
    for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !n.hasPrefix(".") {
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: t)], ofItemAtPath: dir.appendingPathComponent(n).path)
    }
}

// The Mac: its files, a first sync into the empty folder, then edits and a second sync (the folder keeps .bak copies).
var lists: [String: Any] = ["version": 1, "selectedListID": "A1000000-0000-4000-8000-000000000001", "watchlists": [
    ["id": "A1000000-0000-4000-8000-000000000001", "name": "Watchlist", "symbols": ["###INDICES", "SPY", "QQQ", "###STOCKS", "AAPL", "MSFT"]],
    ["id": "A1000000-0000-4000-8000-000000000002", "name": "Crypto", "symbols": ["COINBASE:BTCUSD", "COINBASE:ETHUSD"]]]]
put(mac, "watchlists.json", lists)
put(mac, "layouts.json", ["current": "C1000000-0000-4000-8000-000000000001", "includeSymbol": false, "layouts": [
    ["id": "C1000000-0000-4000-8000-000000000001", "name": "Two charts", "preset": ["rows": 1, "columns": 2]]]])
var settings: [String: Any] = ["autoScale": true, "inverted": false, "locked": false, "logScale": false, "percentScale": false,
    "symbol": "SPY", "interval": "1D", "compareSymbols": ["QQQ"], "watchlistWidth": 260, "zoom": ["1D": 150], "provider": "yahoo",
    "appearance": "system", "lightTheme": "paper", "darkTheme": "midnight", "drawings": [String: Any](),
    "studies": [["id": "D1000000-0000-4000-8000-000000000001", "kind": "rsi", "params": [14], "colorHex": "#7E57C2"]],
    "movingAverages": [["id": "E1000000-0000-4000-8000-000000000001", "kind": "ema", "length": 20, "colorHex": "#2962FF"]]]
put(mac, "settings.json", settings)
var prefs: [String: Any] = ["chart.timeZone": "exchange", "chart.rightMargin": 6, "tf.favorites": ["1D", "1W"], "sync.enabled": true,
    "aiControl": true, "watchlist.colWidths": ["last": 80]]
put(mac, "prefs.json", prefs)
put(mac, "portfolios.json", [["id": "F1000000-0000-4000-8000-000000000001", "name": "Balanced", "base": "USD", "dividends": true,
    "rebalance": "quarterly", "start": "2024-01-02T14:30:00Z", "startValue": 10000,
    "holdings": [["id": "F2000000-0000-4000-8000-000000000001", "symbol": "SPY", "weight": 60, "short": false],
                 ["id": "F2000000-0000-4000-8000-000000000002", "symbol": "TLT", "weight": 40, "short": false]]]])
put(mac, "themes.json", [Any]())
touch(mac, 1_700_000_000)
print("mac 1:", try syncNow(localDir: mac, dir: folder))
var w = (lists["watchlists"] as! [[String: Any]])
w[0]["symbols"] = ["###INDICES", "SPY", "QQQ", "###STOCKS", "AAPL", "MSFT", "NVDA"]
lists["watchlists"] = w
put(mac, "watchlists.json", lists)
settings["studies"] = (settings["studies"] as! [Any]) + [["id": "D1000000-0000-4000-8000-000000000002", "kind": "macd", "params": [12, 26, 9], "colorHex": "#2962FF"]]
settings["symbol"] = "AAPL"
put(mac, "settings.json", settings)
prefs["chart.rightMargin"] = 10
put(mac, "prefs.json", prefs)
touch(mac, 1_700_000_050)
print("mac 2:", try syncNow(localDir: mac, dir: folder))
touch(folder, 1_700_000_060)

// Another device (the files a Linux / Windows / Android app keeps, under the Mac's names), edited later, never synced.
put(device, "watchlists.json", ["version": 1, "selectedListID": "B1000000-0000-4000-8000-000000000001", "watchlists": [
    ["id": "B1000000-0000-4000-8000-000000000001", "name": "Watchlist", "symbols": ["###INDICES", "SPY", "QQQ", "DIA", "###STOCKS", "AAPL", "MSFT"]]]])
put(device, "settings.json", ["studies": [["id": "D9000000-0000-4000-8000-000000000001", "kind": "rsi", "params": [14], "colorHex": "#7E57C2"]],
    "movingAverages": [["id": "E9000000-0000-4000-8000-000000000001", "kind": "ema", "length": 20, "colorHex": "#2962FF"],
                       ["id": "E9000000-0000-4000-8000-000000000002", "kind": "sma", "length": 200, "colorHex": "#FF6D00"]],
    "drawings": [String: Any](), "magnet": false, "compareSymbols": ["IWM"]])
put(device, "prefs.json", ["appearance": "dark", "chart.rightMargin": 8, "aiControl": false, "chart.eth": true])
put(device, "themes.json", [["id": "custom-1", "name": "Mine", "family": "paper"]])
touch(device, 1_700_000_100)

// What the Mac's engine makes of it: the device's files and the folder after one pass.
let dev2 = tmp.appendingPathComponent("dev2"), folder2 = tmp.appendingPathComponent("folder2")
try fm.copyItem(at: device, to: dev2); try fm.copyItem(at: folder, to: folder2)
touch(dev2, 1_700_000_100); touch(folder2, 1_700_000_060)
print("device:", try syncNow(localDir: dev2, dir: folder2))
for (src, sub) in [(dev2, "local"), (folder2, "folder")] {
    let d = expected.appendingPathComponent(sub)
    try fm.createDirectory(at: d, withIntermediateDirectories: true)
    for n in try fm.contentsOfDirectory(atPath: src.path) where n.hasSuffix(".json") {
        try fm.copyItem(at: src.appendingPathComponent(n), to: d.appendingPathComponent(n))
    }
}
try? fm.removeItem(at: tmp)
