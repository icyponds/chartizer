import XCTest
@testable import Chartizer

/// Writes the golden files the Rust core is tested against (core/golden/*.json): fixed inputs and what today's Swift
/// code returns for them. Runs only when asked: `GOLDEN_OUT=core/golden swift test --filter GoldenExportTests`.
/// Numbers are written as their exact bit pattern (16 hex digits), so nothing is lost to decimal formatting.
final class GoldenExportTests: XCTestCase {
    var out: URL? { ProcessInfo.processInfo.environment["GOLDEN_OUT"].map { URL(fileURLWithPath: $0) } }

    /// A deterministic random walk (64-bit LCG), with a few gaps and flat and outsized bars.
    static func bars(_ n: Int, seed: UInt64 = 42, start: Double = 100, t0: Double = 1_700_000_000, step: Double = 86_400) -> [Bar] {
        var s = seed
        func r() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
        var out: [Bar] = [], c = start
        let t0 = Date(timeIntervalSince1970: t0)
        for i in 0..<n {
            let o = c * (1 + (r() - 0.5) * 0.004)
            c = max(1, o * (1 + (r() - 0.5) * (i % 97 == 50 ? 0.12 : 0.03)))
            let h = max(o, c) * (1 + r() * 0.01), l = min(o, c) * (1 - r() * 0.01)
            let v = (i % 53 == 7) ? 0 : (1_000_000 * (0.5 + r()) * (i % 89 == 3 ? 6 : 1)).rounded()
            out.append(Bar(time: t0.addingTimeInterval(Double(i) * step), open: o, high: h, low: l, close: c, volume: v))
        }
        return out
    }

    static func f(_ x: Double) -> String { String(format: "%016llx", x.bitPattern) }
    static func j(_ x: [Double]) -> [String] { x.map(f) }
    static func j(_ b: [Bar]) -> [[String: Any]] {
        b.map { ["t": f($0.time.timeIntervalSince1970), "o": f($0.open), "h": f($0.high), "l": f($0.low), "c": f($0.close), "v": f($0.volume)] }
    }

    func write(_ name: String, _ obj: Any) throws {
        guard let out else { return }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let d = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try d.write(to: out.appendingPathComponent(name))
    }

    func testTA() throws {
        try XCTSkipIf(out == nil, "set GOLDEN_OUT to write goldens")
        let b = Self.bars(400)
        var x = b.map(\.close)
        for i in [120, 121, 260] { x[i] = .nan }          // gaps: the averages restart after them
        var cases: [[String: Any]] = []
        for n in [1, 2, 5, 14, 20, 50] {
            cases.append(["n": n, "sma": Self.j(TA.sma(x, n)), "ema": Self.j(TA.ema(x, n)), "rma": Self.j(TA.rma(x, n)),
                          "wma": Self.j(TA.wma(x, n)), "stdev": Self.j(TA.stdev(x, n)), "highest": Self.j(TA.highest(x, n)),
                          "lowest": Self.j(TA.lowest(x, n)), "rsi": Self.j(TA.rsi(x, n)), "change": Self.j(TA.change(x, n)),
                          "atr": Self.j(TA.atr(b, n))])
        }
        try write("ta.json", ["bars": Self.j(b), "x": Self.j(x), "true_range": Self.j(TA.trueRange(b)), "cases": cases])
    }

    static func styleName(_ s: StudyLine.Style) -> String {
        switch s { case .line: "line"; case .histogram: "histogram"; case .dots: "dots"; case .dashed: "dashed"; case .stepped: "stepped" }
    }

    static func j(_ o: StudyOutput) -> [String: Any] {
        var d: [String: Any] = [
            "lines": o.lines.map { l -> [String: Any] in
                var x: [String: Any] = ["name": l.name, "values": j(l.values), "color": l.colorHex, "style": styleName(l.style),
                                        "width": f(Double(l.width)), "hidden": l.hidden]
                if let c = l.colors { x["colors"] = c }
                return x
            },
            "levels": j(o.levels),
            "fills": o.fills.map { [$0.0, $0.1, $0.2] as [Any] },
        ]
        if let r = o.range { d["range"] = [f(r.0), f(r.1)] }
        return d
    }

    func testStudies() throws {
        try XCTSkipIf(out == nil, "set GOLDEN_OUT to write goldens")
        let series: [String: [Bar]] = ["main": Self.bars(400, seed: 7), "short": Self.bars(3, seed: 9), "two": Self.bars(2, seed: 11),
                                       "empty": []]
        var cases: [[String: Any]] = []
        func add(_ st: Study, _ name: String, intraday: Bool = false) {
            let o = st.compute(series[name]!, intraday: intraday)
            var c: [String: Any] = ["kind": st.kind.rawValue, "params": Self.j(st.params), "color": st.colorHex, "series": name,
                                    "intraday": intraday, "out": Self.j(o)]
            if let s = st.style?.source { c["source"] = s.rawValue }
            if let m = st.style?.maType { c["ma_type"] = m.rawValue }
            cases.append(c)
        }
        let skip: Set<StudyKind> = [.vwap, .vpVisible, .vpFixed]
        for k in StudyKind.allCases where !skip.contains(k) {
            for name in ["main", "short", "two", "empty"] { add(Study(k), name) }
        }
        for k in [StudyKind.bb, .keltner, .macd, .envelope, .bbPct] {
            for m in MovingAverage.Kind.allCases { var st = Study(k); var y = StudyStyle(); y.maType = m; st.style = y; add(st, "main") }
        }
        for k in [StudyKind.rsi, .macd, .cci, .bb, .hv, .supertrend] {
            for src in PriceSource.allCases { var st = Study(k); var y = StudyStyle(); y.source = src; st.style = y; add(st, "main") }
        }
        add(Study(.hv), "main", intraday: true)
        let tweaks: [(StudyKind, [Double])] = [(.bb, [10, 1.5]), (.psar, [0.01, 0.01, 0.1]), (.supertrend, [7, 2.5]), (.ichimoku, [7, 22, 44]),
                                               (.linreg, [30, 1]), (.linreg, [500, 2]), (.aroon, [10]), (.hma, [9]), (.hma, [1]),
                                               (.stochRSI, [7, 9, 2, 4]), (.ultimate, [3, 6, 12]), (.keltner, [15, 1.5, 5]),
                                               (.envelope, [10, 5]), (.roc, [400]), (.cci, [0])]
        for (k, ps) in tweaks { var st = Study(k); st.params = ps; add(st, "main") }
        try write("studies.json", ["series": series.mapValues { Self.j($0) }, "cases": cases])
    }

    static func j(_ p: VPProfile?) -> Any {
        guard let p else { return NSNull() }
        return ["start": f(p.start.timeIntervalSince1970), "end": f(p.end.timeIntervalSince1970), "lo": f(p.lo), "step": f(p.step),
                "up": j(p.rows.map(\.up)), "down": j(p.rows.map(\.down)), "poc": p.poc, "va_low": p.vaLow, "va_high": p.vaHigh]
    }

    /// Series for the calendar-based modules: daily over two years, hourly and 15-minute across the March 2024 DST change.
    static var calendarSeries: [String: [Bar]] {
        ["daily": bars(560, seed: 3, t0: 1_700_000_000 + 260 * 86_400), "hourly": bars(260, seed: 5, t0: 1_709_900_000, step: 3600),
         "m15": bars(300, seed: 6, t0: 1_709_990_000, step: 900),
         "crypto": bars(150, seed: 8, t0: 1_710_000_000, step: 3600)]
    }

    func testVWAPAndProfiles() throws {
        try XCTSkipIf(out == nil, "set GOLDEN_OUT to write goldens")
        let series = Self.calendarSeries
        // Period starts for every timeframe, in New York and UTC, across DST changes and month / year ends.
        var starts: [[String: Any]] = []
        let times: [Double] = [1_709_600_000, 1_710_053_999, 1_710_054_000, 1_710_057_600, 1_710_100_000, 1_730_613_600, 1_730_617_200,
                               1_735_689_599, 1_735_689_600, 1_704_067_200, 1_711_929_600, 1_719_791_999, 1_700_000_000, 1_000_000_000,
                               1_727_740_800.5, 1_709_251_200]
        for t in times {
            for iv in Interval.allCases {
                for utc in [false, true] {
                    starts.append(["t": Self.f(t), "interval": iv.rawValue, "utc": utc,
                                   "start": Self.f(VolumeProfile.periodStart(Date(timeIntervalSince1970: t), iv, utc: utc).timeIntervalSince1970)])
                }
            }
        }
        // VWAP through Study.compute, for every anchor.
        var vwaps: [[String: Any]] = []
        let anchors: [String?] = [nil, "D", "W", "M", "3M", "6M", "12M", "visible", "t:1709800000", "t:1800000000", "t:0", "4h", "bogus"]
        for name in ["daily", "hourly", "m15", "crypto"] {
            for a in anchors {
                for utc in [false, true] where !utc || name == "crypto" || a == nil || a == "D" {
                    var st = Study(.vwap); st.vw?.anchor = a
                    let intraday = name != "daily"
                    vwaps.append(["series": name, "anchor": a ?? NSNull(), "utc": utc, "intraday": intraday, "bands": [true, true, false], "fill": true,
                                  "params": Self.j(st.params), "out": Self.j(st.compute(series[name]!, intraday: intraday, utcSessions: utc))])
                }
            }
        }
        for (bands, fill, params) in [([true, true, true], false, [1.5, 2.25, 0.75, 0.2]), ([false, true, false], true, [1, 2, 3, 2.5]),
                                      ([false, false, false], true, [1, 2, 3, 1.5])] as [([Bool], Bool, [Double])] {
            var st = Study(.vwap); st.vw?.bands = bands; st.vw?.fill = fill; st.params = params
            vwaps.append(["series": "hourly", "anchor": NSNull(), "utc": false, "intraday": true, "bands": bands, "fill": fill,
                          "params": Self.j(params), "out": Self.j(st.compute(series["hourly"]!, intraday: true))])
        }
        var legacy = Study(.vwap); legacy.vw = nil      // saved before anchors: no bands
        vwaps.append(["series": "daily", "anchor": NSNull(), "utc": false, "intraday": false, "legacy": true, "params": Self.j(legacy.params),
                      "out": Self.j(legacy.compute(series["daily"]!, intraday: false))])
        // Single profiles.
        var builds: [[String: Any]] = []
        let d = series["daily"]!
        for (rows, va) in [(24, 70.0), (1, 70.0), (7, 50.0), (100, 100.0), (24, 0.5), (24, 150.0), (0, 70.0)] {
            builds.append(["rows": rows, "va": Self.f(va), "out": Self.j(VolumeProfile.build(d[...], rows: rows, valueArea: va))])
        }
        let from = d[100].time, to = d[160].time
        builds.append(["rows": 24, "va": Self.f(70), "from": Self.f(from.timeIntervalSince1970), "to": Self.f(to.timeIntervalSince1970),
                       "out": Self.j(VolumeProfile.build(d[...], rows: 24, valueArea: 70, from: from, to: to))])
        builds.append(["rows": 24, "va": Self.f(70), "from": Self.f(9e9), "out": Self.j(VolumeProfile.build(d[...], rows: 24, valueArea: 70, from: Date(timeIntervalSince1970: 9e9)))])
        // Fixed-period profiles, with and without finer bars.
        var fixed: [[String: Any]] = []
        let h = series["hourly"]!, m15 = series["m15"]!
        for (chart, iv, fine) in [("hourly", Interval.h1, "m15"), ("hourly", .h1, ""), ("m15", .m15, ""), ("daily", .d1, "hourly"), ("daily", .d1, "")] {
            for p in [Interval.m15, .h4, .d1, .w1, .mo1, .mo3, .mo12, .m1, .d2, .w2] {
                for utc in [false, true] where !utc || p == .d1 || p == .h4 {
                    let ps = VolumeProfile.fixed(chart: series[chart]!, fine: fine.isEmpty ? nil : series[fine]!, chartInterval: iv, period: p,
                                                 rows: 24, valueArea: 70, utc: utc)
                    fixed.append(["chart": chart, "interval": iv.rawValue, "fine": fine, "period": p.rawValue, "utc": utc, "out": ps.map { Self.j($0) }])
                }
            }
        }
        _ = (h, m15)
        var meta: [[String: Any]] = []
        for iv in Interval.allCases {
            meta.append(["interval": iv.rawValue, "default_period": VolumeProfile.defaultPeriod(for: iv).rawValue, "span": Self.f(VolumeProfile.span(iv)),
                         "sources": VolumeProfile.periods.map { p in VolumeProfile.source(period: p, chart: iv)?.rawValue ?? "" }])
        }
        try write("calendar.json", ["series": series.mapValues { Self.j($0) }, "starts": starts, "vwap": vwaps, "builds": builds,
                                    "fixed": fixed, "meta": meta])
    }
}
