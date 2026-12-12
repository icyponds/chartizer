import Foundation

// Bar-data check across every feed and timeframe, through the app's own data code:
//   CHARTIZER_VALIDATE=1 <app>/Contents/MacOS/Chartizer   (prints a table and quits; run it in a test copy)
// For each symbol and timeframe: bar count and span, median spacing against the expected one, flat bars
// (open = high = low = close), candles whose high/low don't contain open and close, duplicate or out-of-order
// times, and the largest jump in standard deviations of the bar-to-bar change (a seam between sources shows up here).

enum DataValidation {
    static let symbols: [(String, String)] = [
        ("Yahoo stock", "AAPL"), ("Yahoo ETF", "SPY"), ("Yahoo index", "^GSPC"), ("Yahoo futures", "ES1!"),
        ("Yahoo FX", "EURUSD"), ("Yahoo Tokyo", "7203.T"), ("Yahoo Taiwan", "2330.TW"), ("Rolled crude", "USOIL"),
        ("CNBC bond", "US10Y"), ("FRED daily", "FRED:SOFR"), ("FRED monthly", "FRED:CPIAUCSL"),
        ("Coinbase", "COINBASE:BTCUSD"), ("Kraken", "KRAKEN:ETHUSD"), ("Binance", "BINANCE:SOLUSDT"), ("OKX", "OKX:OKBUSDT"),
        ("Deribit DVOL", "DERIBIT:DVOL"), ("CMC total", "CRYPTOCAP:TOTAL"), ("CMC dominance", "CRYPTOCAP:BTC.D"),
        ("DefiLlama", "CRYPTOCAP:USDT"), ("Formula", "NVDA/AMD"),
    ]
    static let intervals: [Interval] = [.m1, .m5, .m15, .h1, .h4, .d1, .w1, .mo1, .mo3]

    struct Row {
        let feed: String, symbol: String, interval: Interval
        var n = 0, span = "", spacing = "", flat = 0.0, bad = 0, order = 0, jump = 0.0, jumpAt = "", spikes: [String] = [], error: String?
        var problems: [String] {
            var p: [String] = []
            if let e = error { return ["error: \(e)"] }
            if n == 0 { p.append("no bars") }
            if bad > 0 { p.append("\(bad) bad candles") }
            if order > 0 { p.append("\(order) dup/out-of-order") }
            if flat > 0.5 && !closeOnlyByDesign { p.append("\(Int(flat * 100))% flat") }
            if !spikes.isEmpty, !closeOnlyByDesign { p.append("\(spikes.count) spike(s): \(spikes.prefix(3).joined(separator: ", "))") }
            return p
        }
        /// Step series published once a day (rates, stablecoin supply): flat bars and one-day jumps are real.
        var closeOnlyByDesign: Bool { symbol.hasPrefix("FRED:") || symbol == "CRYPTOCAP:USDT" }
    }

    static func expected(_ iv: Interval) -> Double {
        if let m = iv.minutes { return Double(m * 60) }
        if let d = iv.days { return Double(d) * 86400 }
        if let w = iv.weeks { return Double(w) * 7 * 86400 }
        return Double(iv.months ?? 1) * 30.4 * 86400
    }

    static func check(_ feed: String, _ sym: String, _ iv: Interval, _ b: [Bar]) -> Row {
        var r = Row(feed: feed, symbol: sym, interval: iv)
        r.n = b.count
        guard b.count > 1 else { return r }
        let df = DateFormatter(); df.dateFormat = iv.isIntraday ? "MM-dd HH:mm" : "yyyy-MM-dd"; df.timeZone = TimeZone(identifier: "UTC")
        r.span = "\(df.string(from: b[0].time))…\(df.string(from: b[b.count - 1].time))"
        var gaps: [Double] = []
        for i in 1..<b.count {
            let g = b[i].time.timeIntervalSince(b[i - 1].time)
            if g <= 0 { r.order += 1 } else { gaps.append(g) }
        }
        gaps.sort()
        // Typical spacing: the lower quartile, so overnight and weekend gaps don't count.
        let med = gaps.isEmpty ? 0 : gaps[gaps.count / 4]
        let exp = expected(iv)
        r.spacing = String(format: "%.2f×", med / exp)
        r.flat = Double(b.filter { $0.open == $0.high && $0.high == $0.low && $0.low == $0.close }.count) / Double(b.count)
        r.bad = b.filter { $0.high < max($0.open, $0.close) - 1e-9 * abs($0.high) || $0.low > min($0.open, $0.close) + 1e-9 * abs($0.low) || $0.low > $0.high }.count
        // Largest bar-to-bar change of the close, in standard deviations (robust: median absolute deviation).
        var ch: [(Double, Int)] = []
        for i in 1..<b.count where b[i - 1].close != 0 { ch.append((b[i].close / b[i - 1].close - 1, i)) }
        let vals = ch.map(\.0).sorted()
        if vals.count > 10 {
            let mid = vals[vals.count / 2]
            let mad = vals.map { abs($0 - mid) }.sorted()[vals.count / 2] * 1.4826
            // A spike: one bar far off (25σ) whose neighbours agree with each other - a bad print, not a market move.
            if mad > 0, b.count > 2 {
                for i in 1..<(b.count - 1) where b[i - 1].close != 0 {
                    let out = abs(b[i].close / b[i - 1].close - 1), back = abs(b[i + 1].close / b[i - 1].close - 1)
                    if out > 25 * mad + abs(mid), back < out * 0.2 { r.spikes.append(df.string(from: b[i].time)) }
                }
            }
            if mad > 0, let top = ch.max(by: { abs($0.0 - mid) < abs($1.0 - mid) }) {
                r.jump = abs(top.0 - mid) / mad
                r.jumpAt = df.string(from: b[top.1].time)
            }
        }
        return r
    }

    @MainActor static func run() async {
        let p = RoutedProvider(stocks: YahooProvider())
        // CHARTIZER_VALIDATE="SYMBOL|tf|time prefix": print the bars around a time instead of the table.
        if let spec = ProcessInfo.processInfo.environment["CHARTIZER_VALIDATE"], spec.contains("|") {
            let f = spec.split(separator: "|").map(String.init)
            let iv = Interval(rawValue: f[1]) ?? .d1
            let b = (try? await p.bars(symbol: f[0], interval: iv)) ?? []
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"; df.timeZone = TimeZone(identifier: "UTC")
            if let i = b.firstIndex(where: { df.string(from: $0.time).hasPrefix(f.count > 2 ? f[2] : "") }) {
                for x in b[max(0, i - 4)...min(b.count - 1, i + 4)] {
                    print(df.string(from: x.time), x.open, x.high, x.low, x.close, x.volume)
                }
            }
            return
        }
        var rows: [Row] = []
        for (feed, sym) in symbols {
            for iv in intervals {
                do { rows.append(check(feed, sym, iv, try await p.bars(symbol: sym, interval: iv))) }
                catch { var r = Row(feed: feed, symbol: sym, interval: iv); r.error = "\(error)".prefix(60).description; rows.append(r) }
            }
        }
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
        print(pad("feed", 15) + pad("symbol", 18) + pad("tf", 4) + pad("bars", 7) + pad("span", 26) + pad("spacing", 9)
              + pad("flat", 6) + pad("max jump", 22) + "problems")
        for r in rows {
            print(pad(r.feed, 15) + pad(r.symbol, 18) + pad(r.interval.rawValue, 4) + pad("\(r.n)", 7) + pad(r.span, 26)
                  + pad(r.spacing, 9) + pad("\(Int((r.flat * 100).rounded()))%", 6)
                  + pad(r.jump > 0 ? String(format: "%.0fσ %@", r.jump, r.jumpAt) : "", 22) + r.problems.joined(separator: "; "))
        }
        let bad = rows.filter { !$0.problems.isEmpty }
        print("\n\(rows.count) checks, \(bad.count) with problems")
        fflush(stdout)
    }
}
