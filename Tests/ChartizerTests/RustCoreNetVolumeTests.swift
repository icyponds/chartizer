import XCTest
@testable import Chartizer

// Net dollar volume's logic (legs, venue plan, dollar sums, the wash-trade filter, FX conversion, the indicator's
// lines and note) against the answers the Swift code gave before it moved to the Rust core
// (fixtures/rust-core/testNetVolume.json).
extension RustCoreTests {
    static func nvText(_ m: [Date: Double]) -> String {
        m.sorted { $0.key < $1.key }.map { "\($0.key.timeIntervalSince1970):\($0.value)" }.joined(separator: ",")
    }

    static func nvBars(_ g: inout FinGen, _ n: Int, t0: Double, step: Double, odd: Bool) -> [Bar] {
        var p = 10 + g.unit() * 1000
        return (0..<n).map { (i: Int) -> Bar in
            p *= 1 + (g.unit() - 0.5) * 0.04
            let hi = p * (1 + g.unit() * 0.02), lo = p * (1 - g.unit() * 0.02)
            var v = g.unit() * 1e6
            var c = p
            if odd {
                let weird: [Double] = [0, -1, .nan, .infinity, 1e-12, 1e18]
                if g.chance(0.1) { v = g.pick(weird) }
                if g.chance(0.08) { c = g.pick([0, -2, 1e-9]) }
            }
            let jitter = g.chance(0.2) ? Double(g.int(4)) * 3600 : 0
            return Bar(time: Date(timeIntervalSince1970: t0 + Double(i) * step + jitter), open: p, high: hi, low: lo, close: c, volume: v)
        }
    }

    func testNetVolume() {
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        defer { NSTimeZone.default = saved }
        var g = FinGen(s: 0x0E7_701_0BEE_F00D)
        typealias S = NetVolumeService
        let ivs: [Interval] = [.d1, .h1, .m5, .w1]

        // Legs
        let currencies: [String?] = [nil, "", "usd", "USD", "EUR", "eur", "JPY", " GBP", "CHF"]
        for k in 0..<40 {
            var p = Portfolio(name: "P\(k)")
            p.base = ["USD", "EUR", "usd", "JPY"][k % 4]
            p.holdings = (0..<(k % 6)).map { (i: Int) -> Holding in
                Holding(symbol: ["AAPL", "BTCUSD", "COINBASE:ETHUSD", "SAP.DE", "7203.T", "CL1!", "ES1!", "EURUSD"][(i + k) % 8],
                        weight: 10, short: (i + k) % 3 == 0, currency: currencies[(i * 3 + k) % currencies.count])
            }
            check("nv.legs", "p\(k)", rust: { () -> String in
                S.legs(p.symbol, portfolio: p).map { "\($0.name)~\($0.symbol)~\($0.sign)~\($0.fx ?? "-")" }.joined(separator: "|")
            })
        }
        for sym in ["AAPL", "BTCUSD", "COINBASE:BTCUSD", "", "PF:NOPE", "SPY/QQQ", "CL1!", "ethusdt"] {
            check("nv.legs", sym, rust: { () -> String in
                S.legs(sym, portfolio: nil).map { "\($0.name)~\($0.symbol)~\($0.sign)~\($0.fx ?? "-")" }.joined(separator: "|")
            })
        }

        // Venue plan
        var pairs: [CryptoPair] = []
        for v in CryptoVenue.allCases {
            for b in ["BTC", "ETH", "btc", "SOL"] {
                for q in ["USD", "USDT", "USDC", "EUR", "BTC", "usd"] {
                    pairs.append(CryptoPair(venue: v, base: b, quote: q, rest: "\(b)-\(q)", ws: "\(b)\(q)", perp: false))
                    if q != "EUR" { pairs.append(CryptoPair(venue: v, base: b, quote: q, rest: "\(b)-\(q)-P", ws: "\(b)\(q)P", perp: true)) }
                }
            }
        }
        let excludedSets: [[String]] = [[], ["BINANCE"], ["COINBASE", "OKX"], ["binance"], CryptoVenue.allCases.map(\.rawValue), ["X"]]
        for base in ["BTC", "ETH", "SOL", "btc", "DOGE", ""] {
            for (ei, ex) in excludedSets.enumerated() {
                for perps in [false, true] {
                    var o = NetVolumeOptions(); o.excluded = ex; o.perps = perps
                    let some = (0..<pairs.count).filter { _ in g.chance(0.7) }.map { pairs[$0] }
                    for (li, list) in [pairs, some, []].enumerated() {
                        check("nv.plan", "\(base)|\(ei)|\(perps)|\(li)", rust: { () -> String in
                            let r = S.venuePlan(list, base: base, options: o)
                            return r.fetch.map { "\($0.name)=\($0.symbol)" }.joined(separator: ",") + " / " + r.leftOut.joined(separator: ",")
                        })
                    }
                }
            }
        }

        // Own dollars, FX conversion
        for k in 0..<60 {
            let iv = ivs[k % ivs.count]
            let steps: [Double] = [86_400, 43_200, 10_800]
            let step: Double = iv.isIntraday ? 3600 : steps[k % 3]
            let b = Self.nvBars(&g, [0, 1, 5, 40, 300][k % 5], t0: 1_700_000_000 + Double(k) * 7919, step: step, odd: k % 4 == 3)
            check("nv.own", "\(k)", rust: { () -> String in Self.nvText(S.ownDollars(b, interval: iv)) })
            let fxSteps: [Double] = [86_400, 3600, 50_000]
            let fxCounts: [Int] = [0, 1, 3, 30, 200]
            let fx = Self.nvBars(&g, fxCounts[(k + 2) % 5], t0: 1_700_000_000 + Double(k % 7 - 3) * 86_400, step: fxSteps[k % 3], odd: k % 5 == 4)
            let fxShuffled = k % 6 == 0 ? fx.reversed() : fx
            let dv = S.ownDollars(b, interval: iv)
            check("nv.convert", "\(k)", rust: { () -> String in Self.nvText(S.convert(dv, fx: fxShuffled, interval: iv)) })
        }

        // Venues summed with the filter
        let names = ["Coinbase", "Kraken", "Binance", "OKX", "Hyperliquid", "Binance perp", "OKX perp", "Hyperliquid perp"]
        for k in 0..<80 {
            let iv = ivs[k % ivs.count]
            let n = k % 9
            let len = [1, 5, 30, 120][k % 4]
            var fetched: [(name: String, bars: [Bar]?)] = []
            for i in 0..<n {
                var b: [Bar]? = Self.nvBars(&g, len, t0: 1_700_000_000, step: iv.isIntraday ? 300 : 86_400, odd: k % 5 == 2)
                // A wash-trading venue: huge volume on a tiny range.
                if i == 1, k % 3 == 0, let bb = b {
                    b = bb.map { Bar(time: $0.time, open: $0.open, high: $0.close * 1.00001, low: $0.close, close: $0.close, volume: $0.volume * 1000) }
                }
                if g.chance(0.08) { b = nil }
                if g.chance(0.05) { b = [] }
                if g.chance(0.1), let bb = b { b = Array(bb.dropFirst(g.int(max(1, bb.count)))) }
                fetched.append((names[(i + k) % names.count], b))
            }
            for drop in [true, false] {
                check("nv.venues", "\(k)|\(drop)", rust: { () -> String in
                    let r = S.venueSum(fetched, interval: iv, dropOutliers: drop)
                    return Self.nvText(r.sum) + " / " + r.counted.joined(separator: ",") + " / " + r.filtered.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
                })
            }
        }
        let meds: [[Double]] = [[], [1], [2, 1], [3, 1, 2], [1, 1, 1, 1], [-1, 5, 2, 8], [0.1, 0.2, 0.3, 1e300, -1e300], [-0.0, 0.0, 1]]
        for (i, m) in meds.enumerated() { check("nv.median", "\(i)", rust: { () -> String in "\(S.median(m))" }) }

        // Legs added up
        for k in 0..<40 {
            let nl = k % 6
            let legs = (0..<nl).map { (i: Int) -> S.Leg in S.Leg(name: "L\(i)", symbol: "S\(i)", sign: (i + k) % 3 == 0 ? -1 : 1, fx: nil) }
            let perLeg = legs.indices.map { (i: Int) -> [Date: Double] in
                S.ownDollars(Self.nvBars(&g, [0, 3, 25][(i + k) % 3], t0: 1_700_000_000 + Double(i) * 86_400, step: 86_400, odd: k % 4 == 1), interval: .d1)
            }
            check("nv.assemble", "\(k)", rust: { () -> String in
                let r = S.assemble(perLeg, legs: legs)
                return Self.nvText(r.net) + " / " + Self.nvText(r.gross) + " / " + r.holdings.map { "\($0.name)=" + Self.nvText($0.values) }.joined(separator: ";")
            })
        }

        // The indicator's lines and note
        for k in 0..<60 {
            let iv = ivs[k % ivs.count]
            var o = NetVolumeOptions()
            o.mode = NetVolumeOptions.Mode.allCases[k % 3]
            let colors: [String] = [Palette.blue, "#FF00AA", "#2962ff"]
            var st = Study(.netVolume)
            st.colorHex = colors[k % 3]
            st.nv = o
            let daySteps: [Double] = [86_400, 21_600]
            let barCounts: [Int] = [0, 1, 20, 150]
            let bars = Self.nvBars(&g, barCounts[k % 4], t0: 1_700_000_000, step: iv.isIntraday ? 3600 : daySteps[k % 2], odd: k % 5 == 1)
            var series: S.Series?
            if k % 4 != 0 {
                var s = S.Series()
                let own = S.ownDollars(bars, interval: iv)
                // In time order: the generator's draws mustn't follow the dictionary's (per-run) order.
                let keys = own.keys.sorted()
                func some(_ p: Double, flip: Bool) -> [Date: Double] {
                    var m: [Date: Double] = [:]
                    for t in keys where g.chance(p) { m[t] = own[t]! * (flip && g.chance(0.3) ? -1 : 1) }
                    return m
                }
                s.net = some(0.8, flip: true)
                s.gross = some(0.8, flip: false)
                if k % 7 != 0 { s.holdings = (0..<(k % 5)).map { (i: Int) -> (name: String, values: [Date: Double]) in ("H\(i)", some(0.7, flip: false)) } }
                if k % 3 == 1 {
                    s.venues = (0..<(1 + k % 3)).map { (i: Int) -> S.VenueReport in
                        var r = S.VenueReport(coin: ["BTC", "ETH", "SOL"][i])
                        r.counted = Array(names.prefix((i + k) % 5))
                        if (i + k) % 2 == 0 { r.leftOut = ["Binance"] }
                        if (i + k) % 3 == 0 { r.filtered = ["Kraken": 3, "OKX perp": 1] }
                        return r
                    }
                }
                series = s
            }
            for sym in ["BTCUSD", ""] {
                check("nv.output", "\(k)|\(sym)", rust: { () -> String in
                    let out = S.output(st, symbol: sym, interval: iv, bars: bars, series: series)
                    let lines = out.lines.map { (l: StudyLine) -> String in
                        "\(l.name)~\(l.colorHex)~\(l.style)~\(l.width)~\(l.values)~\(l.colors.map { $0.joined(separator: ",") } ?? "-")"
                    }
                    return lines.joined(separator: "|") + " / \(out.levels) / \(out.note ?? "-") / \(out.noteDetail ?? "-")"
                })
            }
        }
        report()
    }
}
