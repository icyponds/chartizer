import XCTest
@testable import Chartizer

/// Writes the golden files the Rust core is tested against (core/golden/*.json): fixed inputs and what today's Swift
/// code returns for them. Runs only when asked: `GOLDEN_OUT=core/golden swift test --filter GoldenExportTests`.
/// Numbers are written as their exact bit pattern (16 hex digits), so nothing is lost to decimal formatting.
final class GoldenExportTests: XCTestCase {
    var out: URL? { ProcessInfo.processInfo.environment["GOLDEN_OUT"].map { URL(fileURLWithPath: $0) } }

    /// A deterministic random walk (64-bit LCG), with a few gaps and flat and outsized bars.
    static func bars(_ n: Int, seed: UInt64 = 42, start: Double = 100) -> [Bar] {
        var s = seed
        func r() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
        var out: [Bar] = [], c = start
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 0..<n {
            let o = c * (1 + (r() - 0.5) * 0.004)
            c = max(1, o * (1 + (r() - 0.5) * (i % 97 == 50 ? 0.12 : 0.03)))
            let h = max(o, c) * (1 + r() * 0.01), l = min(o, c) * (1 - r() * 0.01)
            let v = (i % 53 == 7) ? 0 : (1_000_000 * (0.5 + r()) * (i % 89 == 3 ? 6 : 1)).rounded()
            out.append(Bar(time: t0.addingTimeInterval(Double(i) * 86_400), open: o, high: h, low: l, close: c, volume: v))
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
}
