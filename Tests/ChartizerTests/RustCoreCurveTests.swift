import XCTest
@testable import Chartizer

// The futures curve's logic (which curve a symbol charts, its contracts, their labels, and what the curve window shows:
// summary, past closes, value axis, tips, table) against the answers the Swift code gave before it moved to the Rust
// core (fixtures/rust-core/testFuturesCurve.json).
extension RustCoreTests {
    static func curveSpecText(_ s: CurveSpec?) -> String {
        guard let s else { return "-" }
        return "\(s.root) \(s.exchange) \(s.name) \(s.months) \(s.count)"
    }

    static func curveModelText(_ m: CurveModel) -> String {
        func cell(_ c: CurveModel.Cell) -> String { "\(c.text)~\(c.color ?? "-")" }
        let tiles = m.tiles.map { (t: CurveModel.Tile) -> String in "\(t.title)~\(t.value)~\(t.color ?? "-")~\(t.help)" }
        let past = m.past.map { (p: [Double?]) -> String in p.map { $0.map { "\($0)" } ?? "-" }.joined(separator: ",") }
        let tips = m.tips.map { (t: [CurveModel.Cell]) -> String in t.map(cell).joined(separator: "^") }
        let table = m.table.map { (t: [CurveModel.Cell]) -> String in t.map(cell).joined(separator: "^") }
        return [tiles.joined(separator: "|"), m.labels.joined(separator: ","), past.joined(separator: "/"),
                "\(m.lo) \(m.hi) \(m.ticks)", tips.joined(separator: "|"), table.joined(separator: "|")].joined(separator: "\n")
    }

    func testFuturesCurve() {
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        defer { NSTimeZone.default = saved }
        var g = FinGen(s: 0xC0_47E5_0F_FEED_77)

        // Which curve
        let roots = ["CL", "BZ", "NG", "RB", "HO", "GC", "SI", "HG", "PL", "PA", "ZC", "ZW", "ZS", "ZL", "ZM", "KC", "SB", "CC", "CT",
                     "LE", "HE", "ES", "NQ", "RTY", "YM", "ZN", "ZB", "ZF", "ZT", "6E", "6J", "6B"]
        var raws = ["USOIL", "wti", "UKOIL", "BRENT", "NATGAS", "NGAS", "XAUUSD", "GOLD", "XAGUSD", "SILVER", "COPPER", "XPTUSD", "XPDUSD",
                    "SPX", "NDX", "EURUSD", "TVC:USOIL", "OANDA:XAUUSD", "FX:EURUSD", "NYMEX:CL1!", "CL1!", "CL2!", "CL3!", "cl1!", "MCL1!",
                    "MGC1!", "MES1!", "MNQ1!", "ESZ2026", "ESZ26", "CLF27", "GCG27.CMX", "CL=F", "GC=F", "ES=F", "XX=F", "AAPL", "BTCUSD",
                    "", ":", "::", "1!", "!", "A1!", "ABCD1!", "ZC11!", "6E1!", "6E2!", "RTY1!", "RTY2!", "YM1!", "ZN1!", "ZT2!", "HE1!",
                    "LE1!", "SPY", "^GSPC", "QQQ", "DX1!", "VX1!", "BTC1!", "FDAX1!", "NG2!", "  CL1!", "CL1! ", "ÇL1!", "CBOT:ZS1!", "COMEX:SI1!"]
        raws += roots.flatMap { [$0 + "1!", $0 + "2!", $0 + "=F", $0] }
        let clocks: [Double] = [1_781_000_000, 1_767_225_599, 1_767_225_600, 1_735_689_600.5, 0, -86_400.25, 4_102_444_800, 1_798_761_599]
        for (ti, t) in clocks.enumerated() {
            for r in raws {
                check("curve.spec", "\(ti)|\(r)", rust: { () -> String in
                    Self.curveSpecText(CurveSpec.of(r, now: Date(timeIntervalSince1970: t)))
                })
            }
        }

        // Contracts
        var times = clocks
        for _ in 0..<60 { times.append(1_500_000_000 + g.unit() * 600_000_000) }
        for (ti, t) in times.enumerated() {
            for r in roots where ti < 8 || g.chance(0.3) {
                let spec = CurveSpec.of(r + "1!")!
                check("curve.contracts", "\(ti)|\(r)", rust: { () -> String in
                    spec.contracts(from: Date(timeIntervalSince1970: t)).map { "\($0.symbol) \($0.month.timeIntervalSince1970)" }.joined(separator: ",")
                })
            }
        }

        // Labels
        var months: [Double] = [0, -1, 1, -0.5, 86_399.5, 1_798_761_599, 1_798_761_600, 1_767_225_600, 978_307_200, -2_208_988_800, 4_102_444_800, 32_503_680_000]
        for _ in 0..<200 { months.append((g.unit() - 0.3) * 4_000_000_000) }
        for (i, m) in months.enumerated() {
            let c = CurveContract(symbol: "X", month: Date(timeIntervalSince1970: m), last: 1, closes: [])
            check("curve.label", "\(i)", rust: { () -> String in c.label })
        }

        // What the window shows
        let now = 1_781_000_000.0
        let day = 86_400.0
        let spec = CurveSpec.of("CL1!")!
        let list = spec.contracts(from: Date(timeIntervalSince1970: now))
        func contracts(_ n: Int, base: Double, slope: Double, gaps: Bool, odd: Bool) -> [CurveContract] {
            (0..<n).map { (i: Int) -> CurveContract in
                let k = i % list.count
                let days = g.int(5) == 0 ? g.int(40) : 380
                var closes: [(Date, Double)] = []
                for d in 0..<days where !gaps || g.int(7) != 0 {
                    let t = now - Double(days - 1 - d) * day - Double(g.int(3)) * 3600
                    closes.append((Date(timeIntervalSince1970: t), base + slope * Double(i) + Double(days - d) * 0.02 + (g.unit() - 0.5) * 2))
                }
                var last = closes.last?.1 ?? base + slope * Double(i)
                if odd {
                    let weird: [Double] = [0, -0.0, .nan, .infinity, -.infinity, -3, 1e-9, 1e15, 0.005, -0.005]
                    if g.chance(0.3) { last = g.pick(weird) }
                    if g.chance(0.3), !closes.isEmpty { closes[g.int(closes.count)].1 = g.pick(weird) }
                }
                return CurveContract(symbol: list[k].symbol, month: list[k].month, last: last, closes: closes)
            }
        }
        typealias Overlay = FuturesCurveView.Overlay
        let subsets: [[Overlay]] = (0..<16).map { (m: Int) -> [Overlay] in Overlay.allCases.enumerated().filter { m & (1 << $0.offset) != 0 }.map(\.element) }
        var sets: [[CurveContract]] = [[], contracts(1, base: 70, slope: 0.3, gaps: false, odd: false)]
        for n in [2, 3, 5, 11, 12, 13, 24, 26] {
            sets.append(contracts(n, base: 70, slope: 0.3, gaps: false, odd: false))
            sets.append(contracts(n, base: 2400, slope: -4, gaps: true, odd: false))
            sets.append(contracts(n, base: 0.006, slope: 0.0001, gaps: false, odd: false))
            sets.append(contracts(n, base: 70, slope: 0, gaps: true, odd: true))
        }
        for _ in 0..<30 { sets.append(contracts(2 + g.int(24), base: g.unit() * 5000 - 100, slope: g.unit() * 4 - 2, gaps: g.chance(0.5), odd: g.chance(0.4))) }
        let flat = [CurveContract(symbol: "A", month: list[0].month, last: 0, closes: []), CurveContract(symbol: "B", month: list[1].month, last: 0, closes: [])]
        sets.append(flat)
        let nows = [now, now - 1, now + 0.5, now + 400 * day, now - 500 * day]
        for (si, cs) in sets.enumerated() {
            for (oi, shown) in subsets.enumerated() where oi % 5 == 0 || si < 12 || oi == 15 {
                for (ni, t) in nows.enumerated() where ni == 0 || oi == 15 {
                    check("curve.model", "\(si)|\(oi)|\(ni)", rust: { () -> String in
                        Self.curveModelText(CurveModel.make(cs, shown: shown, now: Date(timeIntervalSince1970: t)))
                    })
                }
            }
        }
        report()
    }
}
