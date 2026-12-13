#if RUST_CORE
import XCTest
@testable import Chartizer

/// The Swift code against the Rust core on the same inputs (any build with the Rust core, the default):
/// `swift test --filter RustCoreTests`. For every function the app switches to Rust, the Swift
/// result (RustCore.enabled off) must equal the Rust core's to the last bit (Apple's libm on both sides), and the
/// switched function (RustCore.enabled on) must return the Rust core's answer.
final class RustCoreTests: XCTestCase {
    var checked: [String: Int] = [:]
    var failures: [String] = []

    override func tearDown() {
        RustCore.enabled = true
        super.tearDown()
    }

    func swiftOnly<T>(_ f: () -> T) -> T {
        RustCore.enabled = false
        defer { RustCore.enabled = true }
        return f()
    }

    @nonobjc func same(_ a: Double, _ b: Double) -> Bool { a.bitPattern == b.bitPattern || (a.isNaN && b.isNaN) }
    @nonobjc func same(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) { case (nil, nil): true; case let (x?, y?): same(x, y); default: false }
    }
    @nonobjc func same(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { same($0, $1) } }
    @nonobjc func same(_ a: [Bar], _ b: [Bar]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy {
            same($0.time.timeIntervalSince1970, $1.time.timeIntervalSince1970) && $0.time == $1.time && same($0.open, $1.open)
                && same($0.high, $1.high) && same($0.low, $1.low) && same($0.close, $1.close) && same($0.volume, $1.volume)
        }
    }
    @nonobjc func same(_ a: OptionGreeks, _ b: OptionGreeks) -> Bool {
        same([a.delta, a.gamma, a.theta, a.vega, a.rho], [b.delta, b.gamma, b.theta, b.vega, b.rho])
    }
    @nonobjc func same(_ a: StudyOutput, _ b: StudyOutput) -> Bool {
        a.lines.count == b.lines.count && zip(a.lines, b.lines).allSatisfy { x, y in
            x.name == y.name && same(x.values, y.values) && x.colorHex == y.colorHex && x.style == y.style
                && same(Double(x.width), Double(y.width)) && x.colors == y.colors && x.hidden == y.hidden
        } && same(a.levels, b.levels) && same(a.range?.0, b.range?.0) && same(a.range?.1, b.range?.1)
            && a.fills.count == b.fills.count && zip(a.fills, b.fills).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
            && a.levelFill == b.levelFill && a.precision == b.precision && a.note == b.note && a.noteDetail == b.noteDetail
    }
    @nonobjc func same(_ a: VPProfile?, _ b: VPProfile?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?):
            return x.start == y.start && x.end == y.end && same(x.lo, y.lo) && same(x.step, y.step) && x.poc == y.poc && x.vaLow == y.vaLow
                && x.vaHigh == y.vaHigh && same(x.rows.map(\.up), y.rows.map(\.up)) && same(x.rows.map(\.down), y.rows.map(\.down))
        default: return false
        }
    }
    @nonobjc func same(_ a: PortfolioResult, _ b: PortfolioResult) -> Bool {
        same(a.bars, b.bars) && same(a.geometric, b.geometric) && a.weights.count == b.weights.count
            && zip(a.weights, b.weights).allSatisfy { same($0, $1) } && same(a.pnl, b.pnl) && same(a.cash, b.cash)
            && a.startedAt == b.startedAt && a.rebalances == b.rebalances && a.interval == b.interval && same(a.shares, b.shares)
            && same(a.fxRates, b.fxRates) && a.states.count == b.states.count
            && zip(a.states, b.states).allSatisfy { same($0.shares, $1.shares) && same($0.cash, $1.cash) && same($0.paid, $1.paid)
                && same($0.geoBase, $1.geoBase) && $0.period == $1.period }
    }
    @nonobjc func same(_ a: StrategyAnalysis, _ b: StrategyAnalysis) -> Bool {
        same(a.cost, b.cost) && same(a.maxProfit, b.maxProfit) && same(a.maxLoss, b.maxLoss) && same(a.breakevens, b.breakevens)
            && same(a.probProfit, b.probProfit) && same(a.greeks, b.greeks) && a.expiry == b.expiry && same(a.prices, b.prices)
            && same(a.atExpiry, b.atExpiry) && same(a.atDate, b.atDate)
    }

    /// Swift (`swift`, run with RustCore off) against the Rust core (`rust`, which must answer), and the switched function
    /// (`swift` again, now with RustCore on) against the Rust core too.
    func check<T>(_ area: String, _ what: @autoclosure () -> String, swift: () -> T, rust: () -> T?, _ eq: (T, T) -> Bool) {
        checked[area, default: 0] += 1
        let s = swiftOnly(swift)
        guard let r = rust() else { failures.append("\(area) \(what()): the Rust core gave no answer"); return }
        if !eq(s, r) { failures.append("\(area) \(what()): Swift and Rust differ") }
        if !eq(swift(), r) { failures.append("\(area) \(what()): the switched function didn't return the Rust result") }
    }

    func firstDifference(_ a: [Bar], _ b: [Bar]) -> String {
        guard a.count == b.count else { return "\(a.count) vs \(b.count) bars" }
        for (i, (x, y)) in zip(a, b).enumerated() where !same([x], [y]) {
            return "bar \(i): Swift \([x.time.timeIntervalSince1970, x.open, x.high, x.low, x.close, x.volume]), Rust \([y.time.timeIntervalSince1970, y.open, y.high, y.low, y.close, y.volume])"
        }
        return "same"
    }

    func report() {
        print("RustCoreTests: " + checked.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
              + "; \(failures.count) differences")
        for f in failures.prefix(40) { print("  " + f) }
        XCTAssert(failures.isEmpty, "\(failures.count) differences, first: \(failures.first ?? "")")
    }

    static func bars(_ n: Int, seed: UInt64 = 42, start: Double = 100, t0: Double = 1_700_000_000, step: Double = 86_400) -> [Bar] {
        GoldenExportTests.bars(n, seed: seed, start: start, t0: t0, step: step)
    }

    // MARK: -

    func testIndicators() {
        let b = Self.bars(400, seed: 42, start: 100, t0: 1_700_000_000, step: 86_400)
        var x = b.map(\.close)
        for i in [120, 121, 260] { x[i] = .nan }
        for n in [1, 2, 5, 14, 20, 50] {
            for (f, sw) in [("sma", TA.sma), ("ema", TA.ema), ("rma", TA.rma), ("wma", TA.wma), ("stdev", TA.stdev), ("highest", TA.highest),
                            ("lowest", TA.lowest), ("rsi", TA.rsi), ("change", TA.change)] as [(String, ([Double], Int) -> [Double])] {
                check("ta", "\(f) \(n)", swift: { sw(x, n) }, rust: { RustCore.ta(f, x: x, n: n) }, same)
            }
            check("ta", "atr \(n)", swift: { TA.atr(b, n) }, rust: { RustCore.ta("atr", bars: b, n: n) }, same)
        }
        check("ta", "trueRange", swift: { TA.trueRange(b) }, rust: { RustCore.ta("trueRange", bars: b) }, same)

        // Every indicator on long, short, two-bar and empty series; moving-average types, price sources, odd parameters.
        let series: [String: [Bar]] = ["main": Self.bars(400, seed: 7), "short": Self.bars(3, seed: 9), "two": Self.bars(2, seed: 11), "empty": [],
                                       "intraday": Self.bars(500, seed: 12, t0: 1_709_900_000, step: 300)]
        func add(_ st: Study, _ name: String, intraday: Bool = false, utc: Bool = false) {
            check("study", "\(st.kind.rawValue) \(st.params) \(name)", swift: { st.compute(series[name] ?? GoldenExportTests.calendarSeries[name]!, intraday: intraday, utcSessions: utc) },
                  rust: { RustCore.study(st, series[name] ?? GoldenExportTests.calendarSeries[name]!, intraday: intraday, utc: utc) }, same)
        }
        for k in StudyKind.allCases where k != .vpVisible && k != .vpFixed {
            for name in ["main", "short", "two", "empty", "intraday"] { add(Study(k), name, intraday: name == "intraday") }
        }
        for k in [StudyKind.bb, .keltner, .macd, .envelope, .bbPct, .bbWidth] {
            for m in MovingAverage.Kind.allCases { var st = Study(k); var y = StudyStyle(); y.maType = m; st.style = y; add(st, "main") }
        }
        for k in StudyKind.allCases where k.defaultSource != nil {
            for src in PriceSource.allCases { var st = Study(k); var y = StudyStyle(); y.source = src; st.style = y; add(st, "main") }
        }
        let tweaks: [(StudyKind, [Double])] = [(.bb, [10, 1.5]), (.psar, [0.01, 0.01, 0.1]), (.supertrend, [7, 2.5]), (.ichimoku, [7, 22, 44]),
                                               (.linreg, [30, 1]), (.linreg, [500, 2]), (.aroon, [10]), (.hma, [9]), (.hma, [1]),
                                               (.stochRSI, [7, 9, 2, 4]), (.ultimate, [3, 6, 12]), (.keltner, [15, 1.5, 5]),
                                               (.envelope, [10, 5]), (.roc, [400]), (.cci, [0]), (.rsi, [2.6]), (.macd, [3, 2, 1]), (.atr, [-4])]
        for (k, ps) in tweaks { var st = Study(k); st.params = ps; add(st, "main") }
        // VWAP: every anchor, New York and UTC sessions, bands and fills, and one saved before anchors existed.
        for name in ["daily", "hourly", "m15", "crypto"] {
            for a in [nil, "D", "W", "M", "3M", "6M", "12M", "visible", "t:1709800000", "t:0", "4h", "bogus"] as [String?] {
                for utc in [false, true] {
                    var st = Study(.vwap); st.vw?.anchor = a
                    add(st, name, intraday: name != "daily", utc: utc)
                }
            }
        }
        var bands = Study(.vwap); bands.vw?.bands = [true, true, true]; bands.vw?.fill = false; bands.params = [1.5, 2.25, 0.75, 0.2]
        add(bands, "hourly", intraday: true)
        var legacy = Study(.vwap); legacy.vw = nil
        add(legacy, "daily")
        // A chart's studies in one call (ChartView.recompute): the same as each on its own.
        let batch = StudyKind.allCases.filter { $0 != .vpVisible && $0 != .vpFixed }.map { Study($0) } + [bands, legacy]
        for (name, intraday, utc) in [("main", false, false), ("intraday", true, false), ("intraday", true, true), ("empty", false, false)] {
            check("studies", "all \(name) utc \(utc)", swift: { Study.computeAll(batch, series[name]!, intraday: intraday, utcSessions: utc) },
                  rust: { RustCore.studies(batch, series[name]!, intraday: intraday, utc: utc) }) { a, b in a.count == b.count && zip(a, b).allSatisfy { same($0, $1) } }
        }
        // Moving averages (chart MA lines).
        let v = b.map(\.volume)
        for k in MovingAverage.Kind.allCases {
            for n in [1, 3, 9, 20, 200, 500] {
                check("ma", "\(k.rawValue) \(n)", swift: { k.compute(x, n, volume: v) }, rust: { RustCore.movingAverage(k, x, n, volume: v) }, same)
            }
        }
        report()
    }

    func testBars() {
        var messy = Self.bars(120, seed: 21)
        messy.swapAt(10, 11); messy.insert(messy[30], at: 31)
        let b40 = messy[40]; messy[40] = Bar(time: b40.time, open: b40.open, high: b40.high, low: b40.low, close: b40.close * 30, volume: 0)
        let b60 = messy[60]; messy[60] = Bar(time: b60.time, open: b60.open * 25, high: b60.high * 25, low: b60.low, close: b60.close, volume: 0)
        let b70 = messy[70]; messy[70] = Bar(time: b70.time, open: .nan, high: b70.high, low: b70.low, close: b70.close, volume: 1)
        let b80 = messy[80]; messy[80] = Bar(time: b80.time, open: b80.open, high: b80.high * 40, low: b80.low / 40, close: b80.close, volume: 0)
        let b90 = messy[90]; messy[90] = Bar(time: b90.time, open: b90.open, high: b90.low, low: b90.high, close: b90.close, volume: 5)
        let flat = Self.bars(60, seed: 22).map { Bar(time: $0.time, open: $0.close, high: $0.close, low: $0.close, close: $0.close, volume: 0) }
        let cs = GoldenExportTests.calendarSeries
        for (name, input) in [("messy", messy), ("flat", flat), ("short", Array(messy.prefix(15))), ("main", Self.bars(400, seed: 7)),
                              ("hourly", cs["hourly"]!), ("one", Array(messy.prefix(1))), ("empty", [])] {
            for (d, s) in [(false, false), (true, false), (true, true), (false, true)] {
                check("clean", "\(name) \(d) \(s)", swift: { BarCleaner.clean(input, despike: d, snapshots: s) },
                      rust: { RustCore.clean(input, despike: d, snapshots: s) }, same)
            }
        }
        let zones = ["America/New_York", "UTC", "Europe/Rome", "Asia/Tokyo", "Australia/Sydney", TimeZone.current.identifier]
        for (name, input) in cs {
            for iv in Interval.allCases {
                for tz in zones {
                    let z = TimeZone(identifier: tz)!
                    check("resample", "\(name) \(iv.rawValue) \(tz)", swift: { resample(input, to: iv, timeZone: z) },
                          rust: { RustCore.resample(input, to: iv, timeZone: z) }, same)
                }
            }
        }
        for size in [1, 2, 3, 7, 1000] {
            check("aggregate", "\(size)", swift: { aggregate(cs["hourly"]!, size: size) }, rust: { RustCore.aggregate(cs["hourly"]!, size: size) }, same)
        }
        var samples: [(Date, Double)] = []
        for k in 0..<300 {
            let v: Double = k % 7 == 3 ? .nan : k % 41 == 0 ? .infinity : 1.1 + Double(k % 5) * 0.001
            samples.append((Date(timeIntervalSince1970: 1_700_000_000 + Double(k) * 60), v))
        }
        check("samples", "300", swift: { candlesFromSamples(samples) }, rust: { RustCore.candlesFromSamples(samples) }, same)
        for (name, input) in cs {
            check("heikinAshi", name, swift: { heikinAshi(input) }, rust: { RustCore.heikinAshi(input) }, same)
        }
        report()
    }

    static func tree(_ e: Expr?) -> String {
        guard let e else { return "nil" }
        switch e {
        case .num(let n): return String(n.bitPattern, radix: 16)
        case .sym(let s): return s
        case .unary(let c, let x): return "(\(c) \(tree(x)))"
        case .bin(let c, let a, let b): return "(\(c) \(tree(a)) \(tree(b)))"
        }
    }

    func testFormulas() {
        let texts = ["AAPL/COST", "(NVDA+AMD)/2", "SPY*2-QQQ", "aapl", "2330", "BTC-USD/ETH-USD", "BRK-B*2", "-SPY", "--SPY+1", "SPY/0",
                     "SPY/(QQQ-QQQ)", "1/SPY", "SPY+", "(SPY", "SPY)", "  spy  /  qqq ", "ES1!/NQ1!", "^GSPC/^IXIC", "EURUSD=X*2",
                     "COINBASE:BTCUSD/COINBASE:ETHUSD", "A-1", "A - B", "3.5*X", "1.2.3*X", "X*.5", "", "+", "SPY QQQ", "X_Y/Z", "A-B-C",
                     "(A+B)*(C-D)/E", "2*3", "SPY*-1", "0.1*SPY+0.30000000000000004", "ÄPFEL/straße", "日経/SPY", "FRED:SOFR - FRED:IORB",
                     "1e5*SPY", "SPY/1234567890.123456789", "((((A))))", "A/B/C/D", "PF:X/SPY"]
        for t in texts {
            check("exprParse", t, swift: { Self.tree(Expr.parse(t)) }, rust: { RustCore.parse(t).map { Self.tree($0) } }, ==)
        }
        let cs = GoldenExportTests.calendarSeries
        for (text, names, iv) in [("AAPL/COST", ["daily", "daily"], Interval.d1), ("(NVDA+AMD)/2", ["hourly", "crypto"], .h1),
                                  ("NVDA*2-AMD", ["hourly", "crypto"], .d1), ("NVDA/(AMD-AMD)", ["daily", "daily"], .d1),
                                  ("-NVDA*0.5+AMD/3", ["m15", "hourly"], .m15)] {
            let e = Expr.parse(text)!
            var series: [String: [Date: Bar]] = [:]
            var times: Set<Date>?
            for (k, sym) in ["NVDA", "AMD", "AAPL", "COST"].filter({ text.contains($0) }).enumerated() {
                var m: [Date: Bar] = [:]
                for bar in (k == 1 ? Array(cs[names[k]]!.dropFirst(5)) : cs[names[k]]!) {
                    m[ExpressionProvider.bucket(bar.time, iv, timeZone: TimeZone(identifier: "America/New_York")!)] = bar
                }
                series[sym] = m
                times = times.map { $0.intersection(m.keys) } ?? Set(m.keys)
            }
            check("exprCombine", text, swift: { ExpressionProvider.combine(e, series: series, times: times ?? []) },
                  rust: { RustCore.combine(e, series: series, times: times ?? []) }, same)
        }
        report()
    }

    func testOptions() {
        for right in OptionRight.allCases {
            for s in [0.0, 50, 95, 100, 105, 250] {
                for k in [0.0, 90, 100, 110] {
                    for t in [0.0, 1.0 / 365, 0.1, 0.5, 2] {
                        for (r, q) in [(0.0, 0.0), (0.04, 0.0), (0.05, 0.02)] {
                            for vol in [0.0, 0.05, 0.25, 1.2] {
                                let tag = "\(right) \([s, k, t, r, q, vol])"
                                check("optionPrice", tag, swift: { OptionMath.price(right, s: s, k: k, t: t, r: r, q: q, vol: vol) },
                                      rust: { RustCore.price(right, s: s, k: k, t: t, r: r, q: q, vol: vol) }, same)
                                check("optionGreeks", tag, swift: { OptionMath.greeks(right, s: s, k: k, t: t, r: r, q: q, vol: vol) },
                                      rust: { RustCore.greeks(right, s: s, k: k, t: t, r: r, q: q, vol: vol) }, same)
                                let p = swiftOnly { OptionMath.price(right, s: s, k: k, t: t, r: r, q: q, vol: vol) }
                                for target in [p, p * 1.37 + 0.01] {
                                    check("impliedVol", tag, swift: { OptionMath.impliedVol(right, price: target, s: s, k: k, t: t, r: r, q: q) },
                                          rust: { RustCore.impliedVol(right, price: target, s: s, k: k, t: t, r: r, q: q) }, same)
                                }
                            }
                        }
                    }
                }
            }
        }
        for x in stride(from: -9.0, through: 9.0, by: 0.37) {
            check("ncdf", "\(x)", swift: { OptionMath.ncdf(x) }, rust: { RustCore.scalar(3, x) }, same)
            check("npdf", "\(x)", swift: { OptionMath.npdf(x) }, rust: { RustCore.scalar(4, x) }, same)
        }
        // Every preset, several models, dates and zooms; one evaluated at a clock time with a fraction of a second.
        let now = 1_750_000_000.0
        for (pi, p) in StrategyPreset.allCases.enumerated() {
            for variant in 0..<5 {
                var st = OptionStrategy(symbol: "X")
                st.model = variant == 2 ? .black76 : .bsm
                st.yield = variant == 1 ? 0.015 : 0
                st.multiplier = variant == 3 ? 50 : 100
                let spot = variant == 3 ? 4000.0 : 100.0, step = spot * 0.05
                for (li, l) in p.legs.enumerated() {
                    let expiry = now + (l.3 ? 60 : 30) * 86400 + Double(variant) * 86400
                    let k = spot + Double(l.2) * step
                    let iv = 0.22 + Double((pi + li) % 5) * 0.03
                    let t = OptionMath.years(Date(timeIntervalSince1970: expiry), from: Date(timeIntervalSince1970: now))
                    let px = l.0.right.map { r in swiftOnly { OptionMath.price(r, s: spot, k: k, t: t, r: st.rate, q: st.model == .black76 ? st.rate : st.yield, vol: iv) } } ?? 0
                    st.legs.append(OptionLeg(kind: l.0, quantity: l.1, strike: l.0 == .underlying ? spot : k, expiry: Date(timeIntervalSince1970: expiry), price: px, iv: iv))
                }
                let date = variant == 4 ? Date(timeIntervalSince1970: now + 0.123456789) : Date(timeIntervalSince1970: now + Double(variant * 5) * 86400)
                let shift = variant == 1 ? 0.1 : variant == 2 ? -0.2 : 0
                let range: ClosedRange<Double>? = variant == 3 ? spot * 0.8...spot * 1.2 : nil
                let points = variant == 0 ? 241 : 61
                let sp = spot * (variant == 2 ? 1.03 : 1)
                check("analyze", "\(p.rawValue) #\(variant)", swift: { st.analyze(spot: sp, date: date, ivShift: shift, range: range, points: points) },
                      rust: { RustCore.analyze(st, spot: sp, date: date, ivShift: shift, range: range, points: points) }, same)
            }
        }
        report()
    }

    func testPortfolios() {
        // Daily bars are matched by date in the device's zone: run with TZ=Europe/Rome, TZ=Asia/Tokyo… to try others.
        do {
            let zone = TimeZone.current.identifier
            var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
            let t0 = 1_700_000_000.0
            let inputs: [String: [Bar]] = [
                "a": Self.bars(400, seed: 31, start: 100, t0: t0),
                "b": Self.bars(400, seed: 32, start: 50, t0: t0 + 3600).filter { !ny.isDateInWeekend($0.time) },
                "c": Self.bars(380, seed: 33, start: 20, t0: t0 + 20 * 86_400 - 5 * 3600),
                "fx": Self.bars(400, seed: 34, start: 1.1, t0: t0 - 2 * 3600).map { Bar(time: $0.time, open: $0.open / 100 + 1.05, high: $0.high / 100 + 1.05, low: $0.low / 100 + 1.05, close: $0.close / 100 + 1.05, volume: 0) },
                "ha": Self.bars(300, seed: 35, t0: 1_709_900_000, step: 3600),
                "hb": Self.bars(300, seed: 36, start: 30, t0: 1_709_900_000, step: 3600).enumerated().filter { $0.offset % 7 != 3 }.map(\.element),
            ]
            let divs: [ChartEvent] = (0..<5).map { ChartEvent(time: Date(timeIntervalSince1970: t0 + Double(40 + $0 * 90) * 86_400), kind: .dividend, value: 0.5 + Double($0) * 0.1, estimate: nil) }
                + [ChartEvent(time: Date(timeIntervalSince1970: t0 + 100 * 86_400), kind: .earnings, value: 3, estimate: 2.5),
                   ChartEvent(time: Date(timeIntervalSince1970: t0 + 130 * 86_400), kind: .dividend, value: nil, estimate: nil)]
            func h(_ s: String, _ w: Double, short: Bool = false, cur: String? = nil) -> Holding { Holding(symbol: s, weight: w, short: short, currency: cur) }
            let specs: [(String, [Holding], Double, Double, Rebalance, Bool)] = [
                ("6040", [h("a", 60), h("b", 40)], t0, 10_000, .never, false),
                ("ls", [h("a", 80), h("c", 30, short: true)], t0 + 50 * 86_400, 25_000, .monthly, false),
                ("fx3", [h("a", 30), h("b", 30), h("c", 20, cur: "EUR")], t0 + 20 * 86_400, 10_000, .quarterly, true),
                ("yearly", [h("a", 50), h("c", 50, short: true)], t0 - 100 * 86_400, 1_000, .yearly, true),
                ("empty", [], t0, 10_000, .never, false),
                ("late", [h("a", 100)], t0 + 900 * 86_400, 10_000, .never, false),
            ]
            for (name, hs, start, value, reb, div) in specs {
                let p = Portfolio(name: name, holdings: hs, start: Date(timeIntervalSince1970: start), startValue: value, rebalance: reb, dividends: div)
                let input = PortfolioEngine.Input(bars: hs.map { inputs[$0.symbol]! }, fx: hs.map { $0.currency == nil ? nil : inputs["fx"]! },
                                                  dividends: hs.map { $0.symbol == "a" || $0.symbol == "c" ? divs : [] })
                check("portfolio", "\(name) D \(zone)", swift: { PortfolioEngine.build(p, input, interval: .d1) },
                      rust: { RustCore.portfolio(p, input, interval: .d1, daily: nil) }) { a, b in
                    let ok = self.same(a, b)
                    if !ok { print("portfolio \(name) \(zone): \(self.firstDifference(a.bars, b.bars)); started \(String(describing: a.startedAt)) / \(String(describing: b.startedAt)); rebalances \(a.rebalances.count) / \(b.rebalances.count); tz \(TimeZone.current.identifier)") }
                    return ok
                }
                let daily = swiftOnly { PortfolioEngine.build(p, input, interval: .d1) }
                for iv in [Interval.w1, .w2, .mo1, .mo3, .mo12] {
                    check("portfolioLonger", "\(name) \(iv.rawValue) \(zone)", swift: { PortfolioEngine.longer(daily, interval: iv) },
                          rust: { RustCore.longer(daily, interval: iv) }, same)
                }
            }
            // Intraday continuing the daily series.
            let hp = Portfolio(name: "Hourly", holdings: [h("ha", 70), h("hb", 20, short: true)], start: Date(timeIntervalSince1970: 1_709_900_000), startValue: 10_000, rebalance: .monthly)
            let hd = [inputs["ha"]!, inputs["hb"]!].map { b in swiftOnly { resample(b, to: .d1) } }
            let daily = swiftOnly { PortfolioEngine.build(hp, .init(bars: hd, fx: [nil, nil], dividends: [[], []]), interval: .d1) }
            let hi = PortfolioEngine.Input(bars: [inputs["ha"]!, inputs["hb"]!], fx: [nil, nil], dividends: [[], []])
            check("portfolio", "hourly resumed \(zone)", swift: { PortfolioEngine.build(hp, hi, interval: .h1, resume: { PortfolioEngine.resumeState(daily, at: $0) }, daily: daily) },
                  rust: { RustCore.portfolio(hp, hi, interval: .h1, daily: daily) }, same)
        }
        report()
    }

    func testVolumeProfiles() {
        let cs = GoldenExportTests.calendarSeries
        let d = cs["daily"]!
        for (rows, va) in [(24, 70.0), (1, 70.0), (7, 50.0), (100, 100.0), (24, 0.5), (24, 150.0), (0, 70.0)] {
            check("profile", "\(rows) \(va)", swift: { VolumeProfile.build(d[...], rows: rows, valueArea: va) },
                  rust: { RustCore.profile(d[...], rows: rows, valueArea: va, from: nil, to: nil) }, same)
        }
        check("profile", "range", swift: { VolumeProfile.build(d[10..<300], rows: 24, valueArea: 70, from: d[100].time, to: d[160].time) },
              rust: { RustCore.profile(d[10..<300], rows: 24, valueArea: 70, from: d[100].time, to: d[160].time) }, same)
        for (chart, iv, fine) in [("hourly", Interval.h1, "m15"), ("hourly", .h1, ""), ("m15", .m15, ""), ("daily", .d1, "hourly"), ("daily", .d1, ""), ("crypto", .h1, "")] {
            for p in [Interval.m15, .h4, .d1, .w1, .mo1, .mo3, .mo12, .m1, .d2, .w2] {
                for utc in [false, true] {
                    check("profilesFixed", "\(chart) \(p.rawValue) \(fine) \(utc)",
                          swift: { VolumeProfile.fixed(chart: cs[chart]!, fine: fine.isEmpty ? nil : cs[fine]!, chartInterval: iv, period: p, rows: 24, valueArea: 70, utc: utc) },
                          rust: { RustCore.profiles(chart: cs[chart]!, fine: fine.isEmpty ? nil : cs[fine]!, chartInterval: iv, period: p, rows: 24, valueArea: 70, utc: utc) },
                          { $0.count == $1.count && zip($0, $1).allSatisfy { self.same($0, $1) } })
                }
            }
        }
        report()
    }

    func testSymbolsCurvesFinancials() {
        let now = Date()
        for raw in GoldenSymbolsTests.symbols {
            check("symbol", "yahoo \(raw)", swift: { SymbolMap.yahoo(raw) }, rust: { RustCore.string("yahoo", raw) }, ==)
            check("symbol", "display \(raw)", swift: { SymbolMap.display(raw) }, rust: { RustCore.string("display", raw) }, ==)
            check("symbol", "fred \(raw)", swift: { SymbolMap.fredSeries(raw) }, rust: { RustCore.optString("fred", raw) }, ==)
            check("symbol", "cnbc \(raw)", swift: { SymbolMap.cnbcSymbol(raw) }, rust: { RustCore.optString("cnbc", raw) }, ==)
            check("symbol", "dvol \(raw)", swift: { SymbolMap.dvolCurrency(raw) }, rust: { RustCore.optString("dvol", raw) }, ==)
            check("symbol", "crypto \(raw)", swift: { SymbolMap.cryptoProduct(raw) }, rust: { RustCore.optString("cryptoProduct", raw) }, ==)
            check("symbol", "unsupported \(raw)", swift: { SymbolMap.unsupported(raw) }, rust: { RustCore.flag("unsupported", raw) }, ==)
            check("symbol", "hasFinancials \(raw)", swift: { SymbolMap.hasFinancials(raw) }, rust: { RustCore.flag("hasFinancials", raw) }, ==)
            check("symbol", "hasExtended \(raw)", swift: { SymbolMap.hasExtendedSession(raw) }, rust: { RustCore.flag("hasExtended", raw) }, ==)
            check("symbol", "multiplier \(raw)", swift: { SymbolMap.futuresMultiplier(raw) }, rust: { RustCore.num(RustCore.symbol("multiplier", raw)) }, same)
            check("symbol", "cap \(raw)", swift: { CapSeries.of(raw)?.rawValue }, rust: { RustCore.optString("cap", raw) }, ==)
            check("symbol", "yahooContract \(raw)", swift: { FuturesInfo.yahooContract(raw, now: now) },
                  rust: { RustCore.optString("yahooContract", raw, now: now) }, ==)
        }
        for t in [1_767_225_600.0, 1_768_435_199, 1_768_867_200, 1_781_222_400, 1_798_761_599, 1_700_000_000] {
            let d = Date(timeIntervalSince1970: t)
            for n in ["CL2!", "CL12!", "ES2!", "ZC2!", "GC2!", "6E2!", "FDAX2!", "ZC11!", "NG5!"] {
                check("symbol", "yahooContract \(n) \(t)", swift: { FuturesInfo.yahooContract(n, now: d) },
                      rust: { RustCore.optString("yahooContract", n, now: d) }, ==)
            }
        }
        var seed: UInt64 = 99
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        var priceSets: [[Double]] = [[], [70], [70, 70], [70, 71], [71, 70], [70, 70.05], [0, 0, 0], [0, 1e-12, 0], [-5, -4, -3], [.nan, 1, 2],
                                     (0..<12).map { 60 + Double($0) }, (0..<20).map { 80 - Double($0) * 0.5 }, [1, 2, 1, 2, 1, 2, 1, 2]]
        for k in 0..<60 {
            let n = k % 15 + 1, drift = (rnd() - 0.5) * 0.02, noise = rnd() * 0.01
            var p = 50 + rnd() * 100
            priceSets.append((0..<n).map { _ in p *= 1 + drift + (rnd() - 0.5) * noise; return p })
        }
        for p in priceSets {
            check("curveStructure", "\(p.count)", swift: { let s = CurveStructure(p); return "\(s.label) \(s.up) \(s.down) \(s.flat)" },
                  rust: { RustCore.curveStructure(p).map { "\($0.label) \($0.up) \($0.down) \($0.flat)" } }, ==)
        }
        for i in 0..<500 {
            let d = Date(timeIntervalSince1970: 1_672_531_200 + Double(i) * 86_400 * 2.5)
            check("financials", "key \(d)", swift: { FinancialsProvider.key(d) }, rust: { RustCore.finKey(d) }, ==)
            check("financials", "quarter \(d)", swift: { quarterLabel(d) }, rust: { RustCore.quarterLabel(d) }, ==)
        }
        report()
    }

    /// Recorded Yahoo responses (core/chartizer-data/tests/fixtures/yahoo) and a made-up one with numbers whose shortest
    /// text has 17 digits, read by the Swift parser and by chartizer-data's.
    func testYahooParse() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../core/chartizer-data/tests/fixtures/yahoo")
        var bodies: [(String, Data, Bool)] = []
        for (f, fx) in [("spy_1d.json", false), ("eurusd_1d.json", true), ("aapl_5m.json", false), ("missing.json", false)] {
            bodies.append((f, try Data(contentsOf: dir.appendingPathComponent(f)), fx))
        }
        // Made up: Yahoo's numbers are 32-bit floats written as doubles (up to 17 digits), from 1e-6 to 1e6.
        var s: UInt64 = 7
        func r() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
        func chart(_ value: () -> Double) -> String {
            var ts: [String] = [], o: [String] = [], hi: [String] = [], lo: [String] = [], c: [String] = [], v: [String] = []
            for i in 0..<5000 {
                let p = value(), q = value()
                ts.append(String(1_700_000_000 + i * 60)); o.append(i % 97 == 5 ? "null" : "\(p)"); hi.append("\(max(p, q))"); lo.append("\(min(p, q))")
                c.append(i % 89 == 7 ? "\"\(q)\"" : "\(q)"); v.append(i % 13 == 0 ? "null" : "\(Int(r() * 1e9))")
            }
            return "{\"chart\":{\"result\":[{\"meta\":{\"currency\":\"EUR\",\"regularMarketPrice\":1.0812345678901234},\"timestamp\":[\(ts.joined(separator: ","))],"
                + "\"indicators\":{\"quote\":[{\"open\":[\(o.joined(separator: ","))],\"high\":[\(hi.joined(separator: ","))],\"low\":[\(lo.joined(separator: ","))],"
                + "\"close\":[\(c.joined(separator: ","))],\"volume\":[\(v.joined(separator: ","))]}]}}],\"error\":null}}"
        }
        let yahooLike = chart { Double(Float((1 + r() * 9) * pow(10, Double(Int(r() * 6))))) }
        bodies.append(("float32 prices 1…1e6", Data(yahooLike.utf8), false))
        bodies.append(("float32 prices 1…1e6, FX", Data(yahooLike.utf8), true))
        // Below 1, and any double: Foundation's JSON reader rounds some 17-digit numbers to a neighbour, where Swift's own
        // Double(String) and the Rust core (serde_json with float_roundtrip) read the nearest double. Counted, not failed.
        for (label, value) in [("float32 prices 1e-6…1", { Double(Float((1 + r() * 9) * pow(10, Double(Int(r() * 6) - 7)))) }),
                               ("arbitrary doubles 1e-15…1e15", { r() * pow(10, Double(Int(r() * 30) - 15)) })] as [(String, () -> Double)] {
          var foundationOff = 0, rustOff = 0, total = 0
          for _ in 0..<20_000 {
            let x = value(), text = "\(x)"
            let viaJSON = (try? JSONSerialization.jsonObject(with: Data("[\(text)]".utf8)) as? [NSNumber])?.first?.doubleValue
            let body = Data("{\"chart\":{\"result\":[{\"timestamp\":[0],\"indicators\":{\"quote\":[{\"open\":[\(text)],\"high\":[\(text)],\"low\":[\(text)],\"close\":[\(text)]}]}}]}}".utf8)
            let viaRust = (try? RustCore.yahooBars(body, symbol: "X", fxFix: false)?.get())?.bars.first?.close
            total += 1
            if viaJSON != Double(text) { foundationOff += 1 }
            if viaRust != Double(text) { rustOff += 1 }
        }
          print("RustCoreTests number reading, \(label): of \(total), JSONSerialization misreads \(foundationOff), the Rust core \(rustOff)")
          if rustOff > 0 { failures.append("yahoo: the Rust core misread \(rustOff) numbers") }
        }
        for (name, body, fx) in bodies {
            checked["yahoo", default: 0] += 1
            guard let rust = RustCore.yahooBars(body, symbol: "X", fxFix: fx) else { failures.append("yahoo \(name): no answer"); continue }
            let obj = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            let result = ((obj?["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first
            switch (rust, result) {
            case (.success(let got), let res?):
                let want = YahooProvider.parseBars(res, fxFix: fx)
                if !same(want, got.bars) { failures.append("yahoo \(name): bars differ, \(firstDifference(want, got.bars))") }
                if got.currency != (res["meta"] as? [String: Any])?["currency"] as? String { failures.append("yahoo \(name): currency differs") }
                if want.isEmpty { failures.append("yahoo \(name): no bars parsed") }
            case (.failure(let e), nil):
                if e.localizedDescription != "No data found, symbol may be delisted" { failures.append("yahoo \(name): error \(e.localizedDescription)") }
            default: failures.append("yahoo \(name): one side failed")
            }
        }
        report()
    }

    /// What a call costs on the chart's hot paths (5,000 bars), Swift (RustCore off) against the Rust core:
    /// `CHARTIZER_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter RustCoreTests/testPerformance`.
    /// Prints the median of many runs; fails (with CHARTIZER_BENCH=1) when a path is over 1.2× Swift and 0.1 ms slower.
    func testPerformance() {
        let b = Self.bars(5000, seed: 3), intra = Self.bars(5000, seed: 4, t0: 1_709_900_000, step: 300)
        let studies = StudyKind.allCases.filter { $0 != .vpVisible && $0 != .vpFixed && $0 != .netVolume }.map { Study($0) }
        func median(_ runs: Int, _ f: () -> Void) -> Double {
            f()
            var t = [Double]()
            for _ in 0..<runs { let s = DispatchTime.now().uptimeNanoseconds; f(); t.append(Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6) }
            return t.sorted()[runs / 2]
        }
        let cases: [(String, () -> Void)] = [
            ("heikinAshi", { _ = heikinAshi(b) }),
            ("heikinAshi per frame", { _ = RustCore.enabled ? HeikinAshiCache.bars(b) : heikinAshi(b) }),
            ("RSI", { _ = Study(.rsi).compute(b, intraday: false) }),
            ("\(studies.count) studies", { _ = Study.computeAll(studies, b, intraday: false) }),
            ("resample 5m→1h", { _ = resample(intra, to: .h1) }),
            ("BarCleaner", { _ = BarCleaner.clean(b, despike: true) }),
            ("display ×100", { for _ in 0..<100 { _ = SymbolMap.display("NASDAQ:AAPL") } }),
            ("greeks ×1000", { for i in 0..<1000 { _ = OptionMath.greeks(.call, s: 100, k: 80 + Double(i % 40), t: 0.25, r: 0.04, q: 0.01, vol: 0.3) } }),
        ]
        var lines = [String](), slow = [String]()
        for (name, f) in cases {
            let runs = 41
            let sw = swiftOnly { median(runs, f) }, rs = median(runs, f)
            lines.append(String(format: "%@ %.3f vs %.3f (%.2f×)", name, sw, rs, rs / sw))
            if rs > sw * 1.2 && rs - sw > 0.1 { slow.append(name) }
        }
        print("RustCoreTests performance (ms, Swift vs Rust): " + lines.joined(separator: "; "))
        if ProcessInfo.processInfo.environment["CHARTIZER_BENCH"] == "1" { XCTAssert(slow.isEmpty, "slower than Swift: \(slow)") }
    }
}
#endif
