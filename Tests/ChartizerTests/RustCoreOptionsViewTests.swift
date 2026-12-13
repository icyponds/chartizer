import XCTest
@testable import Chartizer

// The options view's logic (the chain table, its cells, the payoff chart's numbers and gestures) against the answers
// the Swift code gave before it moved to the Rust core (fixtures/rust-core/testOptionsView.json).
extension RustCoreTests {
    static func viewPrint(_ v: PayoffView) -> String {
        "\(v.lo) \(v.hi) \(v.pnlLo.map { "\($0)" } ?? "-") \(v.pnlHi.map { "\($0)" } ?? "-")"
    }

    func testOptionsView() {
        let now = Self.optNow
        var g = FinGen(s: 0x0B7_10E5_FEED_0042)
        var chains = Self.builderChains()
        // Broken and one-sided ones too (whatever parses).
        for (i, d) in Self.optYahooBodies().enumerated() where i % 9 == 1 {
            if var c = try? OptionsProvider.parseYahoo(d, symbol: "SYM", rate: 0.04, now: now) { c.price(now: now); chains.append(c) }
        }
        let columnSets: [[OptionColumn]] = [OptionColumn.allCases, [.volume, .openInterest, .iv, .delta, .gamma, .theta, .vega, .bid, .ask], [.volume, .openInterest, .bid], [.gamma, .theta], [],
                                            [.openInterest, .iv, .delta, .gamma, .theta, .vega, .rho, .bid, .ask, .theo]]
        let widths: [CGFloat] = [0, -5, .nan, 100, 480, 700, 900, 1100, 1400, .infinity]

        // Table
        for (ci, c) in chains.enumerated() {
            for (si, cols) in columnSets.enumerated() {
                for n in [1, 3, 15, 60] {
                    for all in [false, true] {
                        for two in [false, true] where n == 15 || !all {
                            check("view.table", "\(ci)|\(si)|\(n)|\(all)|\(two)", rust: { () -> String in
                                let t = OptionChainView.tableLayout(c, columns: cols, strikeCount: n, allStrikes: all, twoSidedOnly: two)
                                let shown = t.shown.map { "\($0)" }.joined(separator: ",")
                                return "\(t.cols.map(\.rawValue).joined(separator: ",")) | \(shown) | \(t.atm) | \(t.firstAbove.map { "\($0)" } ?? "-")"
                            })
                        }
                    }
                }
            }
            for (j, q) in (c.calls + c.puts).enumerated() where j % 3 == 0 || ci < 10 {
                check("view.cells", "\(ci)|\(j)", rust: { () -> String in
                    OptionColumn.allCases.map { OptionChainView.cellText($0, q) }.joined(separator: "|")
                })
            }
        }
        check("view.cells", "nil", rust: { () -> String in OptionColumn.allCases.map { OptionChainView.cellText($0, nil) }.joined(separator: "|") })
        let odd: [Double] = [0, -0.0, 0.005, 0.015, 0.125, 2.675, 999.994, 999.995, 999.996, 1000, 1000.5, 1001.5, -999.995, -1000.5, 1e15, 1e300,
                             .nan, .infinity, -.infinity, 5e-324, 0.00005, 0.00015, 12.345, -12.345, 0.9999]
        for (i, x) in odd.enumerated() {
            let q = OptionContract(id: "X", right: i % 2 == 0 ? .call : .put, strike: 100, expiry: now, bid: x, ask: i % 3 == 0 ? nil : x * 2,
                                   last: x, change: x, volume: [0, 999, 1000, 1_500_000, -3, Int.max][i % 6], openInterest: [5, 99_999, 1_000_000_000][i % 3],
                                   sourceIV: x, iv: x, greeks: OptionGreeks(delta: x, gamma: x, theta: -x, vega: x, rho: x), theo: x)
            check("view.cells", "odd\(i)", rust: { () -> String in OptionColumn.allCases.map { OptionChainView.cellText($0, q) }.joined(separator: "|") })
        }
        for (si, cols) in columnSets.enumerated() {
            for (wi, w) in widths.enumerated() {
                check("view.fit", "\(si)|\(wi)", rust: { () -> String in "\(OptionChainView.fitScale(cols, width: w))" })
            }
        }

        // Money
        var money: [Double] = odd
        for _ in 0..<500 { money.append(pow(10, g.unit() * 14 - 4) * (g.chance(0.4) ? -1 : 1)) }
        for (i, v) in money.enumerated() {
            check("view.money", "\(i)", rust: { () -> String in "\(compactMoney(v))|\(compactSigned(v))" })
        }

        // Payoff numbers
        var analyses: [StrategyAnalysis] = []
        for (ci, c) in chains.prefix(12).enumerated() {
            var s = OptionStrategy(symbol: c.symbol)
            s.model = c.model; s.multiplier = c.multiplier; s.rate = c.rate; s.yield = c.yield
            for p in [StrategyPreset.ironCondor, .longCall, .straddle, .calendar, .callRatio] {
                s.legs = StrategyBuild.presetLegs(p, s, chain: c, next: nil, spot: c.underlying, defaultIV: 0.3, width: 1 + ci % 2, now: now)
                guard !s.legs.isEmpty, c.underlying > 0 else { continue }
                analyses.append(s.analyze(spot: c.underlying, date: now.addingTimeInterval(86400 * Double(ci % 4)), ivShift: 0, points: 41 + ci))
            }
        }
        let greeks = OptionGreeks(delta: 0, gamma: 0, theta: 0, vega: 0, rho: 0)
        analyses.append(StrategyAnalysis(cost: 0, maxProfit: nil, maxLoss: nil, breakevens: [], probProfit: nil, greeks: greeks, expiry: nil,
                                         prices: [100], atExpiry: [5], atDate: [-5]))
        analyses.append(StrategyAnalysis(cost: 0, maxProfit: nil, maxLoss: nil, breakevens: [], probProfit: nil, greeks: greeks, expiry: nil,
                                         prices: [1, 2, 3], atExpiry: [.nan, 1, 2], atDate: [0, .infinity, 0]))
        analyses.append(StrategyAnalysis(cost: 0, maxProfit: nil, maxLoss: nil, breakevens: [], probProfit: nil, greeks: greeks, expiry: nil,
                                         prices: [10, 20], atExpiry: [0.1, 0.2], atDate: [0.3, -0.1]))
        let views: [PayoffView?] = [nil, PayoffView(lo: 80, hi: 120, pnlLo: nil, pnlHi: nil), PayoffView(lo: 80, hi: 120, pnlLo: -500, pnlHi: 800),
                                    PayoffView(lo: 0, hi: 1, pnlLo: 3, pnlHi: 3.2)]
        for (ai, a) in analyses.enumerated() {
            for (vi, v) in views.enumerated() {
                check("view.pnlRange", "\(ai)|\(vi)", rust: { () -> String in let r = PayoffMath.pnlRange(a, view: v); return "\(r.0) \(r.1)" })
            }
            for f in [-0.5, 0, 0.1, 0.33333, 0.5, 0.999, 1, 1.7] where a.prices.count > 1 {
                check("view.readout", "\(ai)|\(f)", rust: { () -> String in PayoffMath.readout(a, fraction: f) })
            }
            let r = PayoffMath.pnlRange(a, view: nil)
            let x0 = a.prices.first ?? 0, x1 = a.prices.last ?? 1
            check("view.ticks", "\(ai)", rust: { () -> String in
                let t = PayoffMath.ticks(lo: r.0, hi: r.1, x0: x0, x1: x1)
                return t.ys.map { "\($0.0)=\($0.1)" }.joined(separator: ",") + " | " + t.xs.map { "\($0.0)=\($0.1)" }.joined(separator: ",")
            })
        }
        for i in 0..<400 {
            let lo = g.unit() * 2000 - 500, hi = lo + pow(10, g.unit() * 6 - 2)
            let x0 = g.unit() * 50_000, x1 = x0 + pow(10, g.unit() * 6 - 3)
            check("view.ticks", "r\(i)", rust: { () -> String in
                let t = PayoffMath.ticks(lo: lo, hi: hi, x0: x0, x1: x1)
                return t.ys.map { "\($0.0)=\($0.1)" }.joined(separator: ",") + " | " + t.xs.map { "\($0.0)=\($0.1)" }.joined(separator: ",")
            })
        }
        for i in 0..<600 {
            let spot = [0, -1, 0.004, 1, 97.3, 4321, 65_000][i % 7] * (1 + g.unit() * 0.1)
            let lo = g.chance(0.1) ? -5 : g.unit() * 200
            let hi = lo + (g.chance(0.1) ? 0 : pow(10, g.unit() * 5 - 2))
            let pl: Double? = g.chance(0.5) ? g.unit() * 1000 - 800 : nil
            let ph: Double? = pl.map { $0 + (g.chance(0.2) ? g.unit() : g.unit() * 3000) }
            let v = PayoffView(lo: lo, hi: hi, pnlLo: pl, pnlHi: ph)
            let a = g.unit() * 4 - 2, b = g.unit() * 600 - 300
            check("view.clamped", "\(i)", rust: { () -> String in Self.viewPrint(PayoffView.clamped(lo, hi, spot: spot, pnlLo: pl, pnlHi: ph)) })
            check("view.zoom", "\(i)", rust: { () -> String in Self.viewPrint(PayoffMath.zoomed(v, abs(a) + 0.01, at: lo + (hi - lo) * g.unit(), spot: spot)) })
            check("view.pan", "\(i)", rust: { () -> String in Self.viewPrint(PayoffMath.panned(v, by: b, spot: spot)) })
            check("view.drag", "\(i)", rust: { () -> String in Self.viewPrint(PayoffMath.dragged(v, dx: a, dy: a / 3, spot: spot)) })
            check("view.priceAxis", "\(i)", rust: { () -> String in Self.viewPrint(PayoffMath.priceAxisDragged(v, b, spot: spot)) })
            check("view.pnlAxis", "\(i)", rust: { () -> String in
                Self.viewPrint(PayoffMath.pnlAxisDragged(v, b, lo: -100 - abs(b), hi: 50 + abs(a) * 10, spot: spot))
            })
            check("view.pinch", "\(i)", rust: { () -> String in Self.viewPrint(PayoffMath.pinched(v, [0, 0.01, 0.5, 1, 1.3, 4][i % 6], fraction: a, spot: spot)) })
            check("view.scroll", "\(i)", rust: { () -> String in
                let s = PayoffMath.scrolled(dx: [0, b, -3, 0.5][i % 4], dy: [0, a * 10, b, -0.2][(i / 4) % 4], precise: i % 2 == 0, fraction: a,
                                            width: [0, 300, 812.5][i % 3], x0: lo, x1: hi)
                return "\(s.pan.map { "\($0)" } ?? "-") \(s.zoom.map { "\($0.factor) \($0.price)" } ?? "-")"
            })
        }
        report()
    }
}
