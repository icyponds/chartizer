import SwiftUI

/// How fresh a symbol's feed is, decided by exchange with a "D" badge (chartizer_core::feeds::feed_delay).
enum FeedDelay: Equatable {
    case delayed(minutes: Int, source: String)
    case endOfDay(source: String)

    var tooltip: String {
        switch self {
        case let .delayed(m, s): return "Delayed \(m) min (\(s))"
        case let .endOfDay(s): return "End of day (\(s))"
        }
    }

    private struct Key: Hashable { let raw: String; let effective: String? }
    private static let memoLock = NSLock()
    nonisolated(unsafe) private static var memo: [Key: FeedDelay?] = [:]
    nonisolated(unsafe) private static var memoDay = 0

    /// nil = real-time (or as close as the free feed gets): US stocks/ETFs, US indices, FX, crypto, CNBC bond yields.
    /// Memoized per symbol and day (every watchlist row asks on each redraw).
    static func of(_ raw: String) -> FeedDelay? {
        let eff = IndexCFD.effective(raw)
        let key = Key(raw: raw, effective: eff)
        let day = Int(Date().timeIntervalSince1970 / 86400)
        memoLock.lock()
        if day != memoDay { memo.removeAll(); memoDay = day }
        let hit = memo[key]
        memoLock.unlock()
        if let hit { return hit }
        var a = RustCore.clock(Date())
        a["raw"] = raw
        a["effective"] = eff ?? NSNull()
        guard let r = RustCore.call("feedDelay", a) else { return nil }
        let d: FeedDelay?
        switch r["kind"] as? String {
        case "delayed": d = .delayed(minutes: (r["minutes"] as? NSNumber)?.intValue ?? 0, source: r["source"] as? String ?? "")
        case "eod": d = .endOfDay(source: r["source"] as? String ?? "")
        default: d = nil
        }
        memoLock.lock()
        if memo.count >= 4096 { memo.removeAll(keepingCapacity: true) }
        memo[key] = .some(d)
        memoLock.unlock()
        return d
    }
}

/// Small orange superscript "D" (or grey "EOD") right of a symbol name.
struct DelayBadge: View {
    let symbol: String
    var body: some View {
        if let d = FeedDelay.of(symbol) {
            Group {
                switch d {
                case .delayed: Text("D").foregroundStyle(Color(hex: "#FF9800"))
                case .endOfDay: Text("EOD").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 8, weight: .bold))
            .baselineOffset(6)
            .lineLimit(1).fixedSize()
            .help(d.tooltip)
        }
    }
}
