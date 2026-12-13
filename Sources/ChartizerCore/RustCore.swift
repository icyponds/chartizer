#if RUST_CORE
import Foundation
import ChartizerFFI

/// The Rust core (core/: chartizer-core, chartizer-data, through chartizer-ffi's C ABI) standing in for the Swift
/// copies of the platform-neutral logic. Compiled only with `CHARTIZER_RUST_CORE=1` (see Package.swift, build.sh,
/// build-ios.sh); the Swift functions that can run here check `RustCore.enabled` first and keep their own code as the
/// fallback, used whenever the Rust side can't answer (an unknown time zone, a malformed request).
///
/// Requests are JSON (`cz_call`, `{"fn":"swift.<name>"}`, core/chartizer-ffi/src/swift_call.rs). Numbers never go
/// through decimal text: scalars cross as their bit pattern (16 hex digits), arrays as base64 of their bytes, bars as
/// six numbers each. Option math uses `cz_option_math` directly.
enum RustCore {
    /// On in a RUST_CORE build unless `CHARTIZER_RUST_CORE_OFF=1`; the Swift-against-Rust tests switch it.
    nonisolated(unsafe) static var enabled = ProcessInfo.processInfo.environment["CHARTIZER_RUST_CORE_OFF"] != "1"

    /// Yahoo's chart responses read by chartizer-data too, with `CHARTIZER_RUST_DATA=1`. Not by default: Foundation's JSON
    /// reader rounds some 17-digit numbers (often prices below 1) one bit off the nearest double, which the Rust reader
    /// returns, so those bars would differ from the Swift app's in the last bit (RustCoreTests.testYahooParse).
    nonisolated(unsafe) static var dataFeeds = ProcessInfo.processInfo.environment["CHARTIZER_RUST_DATA"] == "1"

    /// The device's zone (what ExpressionProvider.bucket and a default Calendar use), for the functions that read one.
    static var deviceZone: String { TimeZone.current.identifier }

    // MARK: Transport

    static func call(_ fn: String, _ args: [String: Any]) -> [String: Any]? {
        var req = args
        req["fn"] = "swift." + fn
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let text = String(data: data, encoding: .utf8) else { return nil }
        guard let p = text.withCString({ cz_call($0) }) else { return nil }
        defer { cz_free(p) }
        let reply = Data(bytes: p, count: strlen(p))
        guard let obj = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any], obj["error"] == nil else { return nil }
        return obj
    }

    static func hex(_ x: Double) -> String {
        let v = x.bitPattern
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { out[i] = digits[Int((v >> UInt64(60 - i * 4)) & 0xf)] }
        return String(decoding: out, as: UTF8.self)
    }

    static func num(_ v: Any?) -> Double? {
        if let s = v as? String, s.count == 16, let b = UInt64(s, radix: 16) { return Double(bitPattern: b) }
        return (v as? NSNumber)?.doubleValue
    }

    static func opt(_ x: Double?) -> Any { x.map(hex) ?? NSNull() }

    static func enc(_ x: [Double]) -> String {
        x.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
    }

    static func dec(_ v: Any?) -> [Double]? {
        guard let s = v as? String, let d = Data(base64Encoded: s), d.count % 8 == 0 else { return nil }
        return d.withUnsafeBytes { raw in (0..<d.count / 8).map { raw.loadUnaligned(fromByteOffset: $0 * 8, as: Double.self) } }
    }

    static func enc(_ b: [Bar]) -> String {
        var x = [Double]()
        x.reserveCapacity(b.count * 6)
        for bar in b { x += [bar.time.timeIntervalSince1970, bar.open, bar.high, bar.low, bar.close, bar.volume] }
        return enc(x)
    }

    static func bars(_ v: Any?) -> [Bar]? {
        guard let x = dec(v), x.count % 6 == 0 else { return nil }
        return stride(from: 0, to: x.count, by: 6).map {
            Bar(time: Date(timeIntervalSince1970: x[$0]), open: x[$0 + 1], high: x[$0 + 2], low: x[$0 + 3], close: x[$0 + 4], volume: x[$0 + 5])
        }
    }

    static func bars(_ fn: String, _ args: [String: Any]) -> [Bar]? { call(fn, args).flatMap { bars($0["bars"]) } }

    // MARK: Bars

    static func clean(_ b: [Bar], despike: Bool, snapshots: Bool) -> [Bar]? {
        bars("clean", ["bars": enc(b), "despike": despike, "snapshots": snapshots])
    }

    static func resample(_ b: [Bar], to iv: Interval, timeZone: TimeZone) -> [Bar]? {
        bars("resample", ["bars": enc(b), "interval": iv.rawValue, "tz": timeZone.identifier])
    }

    static func aggregate(_ b: [Bar], size: Int) -> [Bar]? { bars("aggregate", ["bars": enc(b), "size": size]) }

    static func candlesFromSamples(_ pts: [(Date, Double)]) -> [Bar]? {
        bars("fromSamples", ["t": enc(pts.map { $0.0.timeIntervalSince1970 }), "v": enc(pts.map(\.1))])
    }

    static func heikinAshi(_ b: [Bar]) -> [Bar]? { bars("heikinAshi", ["bars": enc(b)]) }

    // MARK: Indicators

    static func study(_ s: Study, _ b: [Bar], intraday: Bool, utc: Bool) -> StudyOutput? {
        var st: [String: Any] = ["kind": s.kind.rawValue, "params": enc(s.params), "color": s.colorHex]
        if let x = s.style?.source { st["source"] = x.rawValue }
        if let x = s.style?.maType { st["maType"] = x.rawValue }
        if let v = s.vw { st["vw"] = ["anchor": v.anchor ?? NSNull(), "bands": v.bands, "fill": v.fill] as [String: Any] }
        guard let r = call("study", ["study": st, "bars": enc(b), "intraday": intraday, "utc": utc]) else { return nil }
        return output(r)
    }

    static func output(_ r: [String: Any]) -> StudyOutput? {
        var o = StudyOutput()
        for l in r["lines"] as? [[String: Any]] ?? [] {
            guard let name = l["name"] as? String, let values = dec(l["values"]), let color = l["color"] as? String,
                  let width = num(l["width"]) else { return nil }
            let style: StudyLine.Style
            switch l["style"] as? String {
            case "histogram": style = .histogram
            case "dots": style = .dots
            case "dashed": style = .dashed
            case "stepped": style = .stepped
            case "line": style = .line
            default: return nil
            }
            var line = StudyLine(name: name, values: values, colorHex: color, style: style, width: CGFloat(width))
            line.colors = l["colors"] as? [String]
            line.hidden = l["hidden"] as? Bool ?? false
            o.lines.append(line)
        }
        guard let levels = dec(r["levels"]) else { return nil }
        o.levels = levels
        if let rg = r["range"] as? [Any], rg.count == 2, let a = num(rg[0]), let b = num(rg[1]) { o.range = (a, b) }
        for f in r["fills"] as? [[Any]] ?? [] {
            guard f.count == 3, let i = (f[0] as? NSNumber)?.intValue, let j = (f[1] as? NSNumber)?.intValue, let c = f[2] as? String else { return nil }
            o.fills.append((i, j, c))
        }
        return o
    }

    static func movingAverage(_ kind: MovingAverage.Kind, _ x: [Double], _ n: Int, volume: [Double]) -> [Double]? {
        call("ma", ["kind": kind.rawValue, "x": enc(x), "n": n, "volume": enc(volume)]).flatMap { dec($0["out"]) }
    }

    /// TA's building blocks (for the checks; the app reaches them through Study.compute).
    static func ta(_ f: String, x: [Double] = [], bars b: [Bar] = [], n: Int = 1) -> [Double]? {
        call("ta", ["f": f, "x": enc(x), "bars": enc(b), "n": n]).flatMap { dec($0["out"]) }
    }

    // MARK: Formulas

    static func tree(_ e: Expr) -> [String: Any] {
        switch e {
        case .num(let n): ["n": hex(n)]
        case .sym(let s): ["s": s]
        case .unary(_, let x): ["u": "-", "e": tree(x)]
        case .bin(let c, let a, let b): ["b": String(c), "l": tree(a), "r": tree(b)]
        }
    }

    static func expr(_ v: Any?) -> Expr? {
        guard let d = v as? [String: Any] else { return nil }
        if let s = d["s"] as? String { return .sym(s) }
        if d["n"] != nil { return num(d["n"]).map { .num($0) } }
        if d["u"] != nil { return expr(d["e"]).map { .unary("-", $0) } }
        guard let op = (d["b"] as? String)?.first, let l = expr(d["l"]), let r = expr(d["r"]) else { return nil }
        return .bin(op, l, r)
    }

    /// `.some(nil)`: not a formula.
    static func parse(_ text: String) -> Expr?? {
        guard let r = call("exprParse", ["text": text]) else { return nil }
        if r["tree"] is NSNull || r["tree"] == nil { return .some(nil) }
        return expr(r["tree"]).map { .some($0) }
    }

    static func combine(_ e: Expr, series: [String: [Date: Bar]], times: Set<Date>) -> [Bar]? {
        var s: [String: Any] = [:]
        for (sym, m) in series {
            let kv = Array(m)
            s[sym] = ["keys": enc(kv.map { $0.key.timeIntervalSince1970 }), "bars": enc(kv.map(\.value))]
        }
        return bars("exprCombine", ["tree": tree(e), "series": s, "times": enc(times.map(\.timeIntervalSince1970))])
    }

    // MARK: Options

    private static func math(_ op: Int32, _ right: OptionRight, _ a: [Double]) -> (Int32, [Double]) {
        var out = [Double](repeating: 0, count: 5)
        let rc = out.withUnsafeMutableBufferPointer {
            cz_option_math(op, right == .call ? 1 : 0, a[0], a[1], a[2], a[3], a[4], a[5], $0.baseAddress)
        }
        return (rc, out)
    }

    static func price(_ right: OptionRight, s: Double, k: Double, t: Double, r: Double, q: Double, vol: Double) -> Double? {
        let (rc, o) = math(0, right, [s, k, t, r, q, vol])
        return rc == 1 ? o[0] : nil
    }

    static func greeks(_ right: OptionRight, s: Double, k: Double, t: Double, r: Double, q: Double, vol: Double) -> OptionGreeks? {
        let (rc, o) = math(1, right, [s, k, t, r, q, vol])
        return rc == 1 ? OptionGreeks(delta: o[0], gamma: o[1], theta: o[2], vega: o[3], rho: o[4]) : nil
    }

    /// `.some(nil)`: no volatility gives that price.
    static func impliedVol(_ right: OptionRight, price: Double, s: Double, k: Double, t: Double, r: Double, q: Double) -> Double?? {
        let (rc, o) = math(2, right, [s, k, t, r, q, price])
        return rc == 1 ? .some(o[0]) : rc == 0 ? .some(nil) : nil
    }

    static func scalar(_ op: Int32, _ a: Double, _ b: Double = 0) -> Double? {
        let (rc, o) = math(op, .call, [a, b, 0, 0, 0, 0])
        return rc == 1 ? o[0] : nil
    }

    static func analyze(_ st: OptionStrategy, spot: Double, date: Date, ivShift: Double, range: ClosedRange<Double>?, points: Int) -> StrategyAnalysis? {
        let legs: [[String: Any]] = st.legs.map {
            ["kind": $0.kind.rawValue, "q": $0.quantity, "k": hex($0.strike), "e": hex($0.expiry.timeIntervalSince1970), "p": hex($0.price), "iv": hex($0.iv)]
        }
        let s: [String: Any] = ["legs": legs, "multiplier": hex(st.multiplier), "model": st.model.rawValue, "rate": hex(st.rate), "yield": hex(st.yield)]
        var args: [String: Any] = ["strategy": s, "spot": hex(spot), "date": hex(date.timeIntervalSince1970), "shift": hex(ivShift), "points": points]
        if let range { args["range"] = [hex(range.lowerBound), hex(range.upperBound)] }
        guard let r = call("analyze", args), let cost = num(r["cost"]), let be = dec(r["breakevens"]), let g = r["greeks"] as? [Any], g.count == 5,
              let prices = dec(r["prices"]), let ae = dec(r["atExpiry"]), let ad = dec(r["atDate"]) else { return nil }
        let gv = g.compactMap(num)
        guard gv.count == 5 else { return nil }
        return StrategyAnalysis(cost: cost, maxProfit: num(r["maxProfit"]), maxLoss: num(r["maxLoss"]), breakevens: be, probProfit: num(r["pop"]),
                                greeks: OptionGreeks(delta: gv[0], gamma: gv[1], theta: gv[2], vega: gv[3], rho: gv[4]),
                                expiry: num(r["expiry"]).map { Date(timeIntervalSince1970: $0) }, prices: prices, atExpiry: ae, atDate: ad)
    }

    // MARK: Portfolios

    static func result(_ r: PortfolioResult) -> [String: Any] {
        ["bars": enc(r.bars), "geometric": enc(r.geometric), "weights": r.weights.map { enc($0) }, "pnl": enc(r.pnl), "cash": hex(r.cash),
         "startedAt": opt(r.startedAt?.timeIntervalSince1970), "rebalances": enc(r.rebalances.map(\.timeIntervalSince1970)),
         "interval": r.interval.rawValue, "shares": enc(r.shares), "fxRates": enc(r.fxRates),
         "states": r.states.map { ["shares": enc($0.shares), "cash": hex($0.cash), "paid": enc($0.paid), "geoBase": enc($0.geoBase), "period": $0.period] as [String: Any] }]
    }

    static func result(_ v: [String: Any]) -> PortfolioResult? {
        guard let iv = (v["interval"] as? String).flatMap(Interval.init(rawValue:)), let b = bars(v["bars"]), let g = bars(v["geometric"]),
              let pnl = dec(v["pnl"]), let cash = num(v["cash"]), let reb = dec(v["rebalances"]), let shares = dec(v["shares"]),
              let fx = dec(v["fxRates"]) else { return nil }
        var r = PortfolioResult(interval: iv)
        r.bars = b; r.geometric = g; r.pnl = pnl; r.cash = cash; r.shares = shares; r.fxRates = fx
        r.startedAt = num(v["startedAt"]).map { Date(timeIntervalSince1970: $0) }
        r.rebalances = reb.map { Date(timeIntervalSince1970: $0) }
        let ws = (v["weights"] as? [Any] ?? []).map(dec)
        guard !ws.contains(where: { $0 == nil }) else { return nil }
        r.weights = ws.map { $0! }
        for s in v["states"] as? [[String: Any]] ?? [] {
            guard let sh = dec(s["shares"]), let c = num(s["cash"]), let paid = dec(s["paid"]), let gb = dec(s["geoBase"]),
                  let per = (s["period"] as? NSNumber)?.intValue else { return nil }
            r.states.append(.init(shares: sh, cash: c, paid: paid, geoBase: gb, period: per))
        }
        return r
    }

    /// `daily`: an intraday series continuing the daily one (PortfolioEngine.resumeState).
    static func portfolio(_ p: Portfolio, _ input: PortfolioEngine.Input, interval: Interval, daily: PortfolioResult?) -> PortfolioResult? {
        let pf: [String: Any] = [
            "name": p.name, "start": hex(p.start.timeIntervalSince1970), "startValue": hex(p.startValue), "rebalance": p.rebalance.rawValue,
            "dividends": p.dividends, "base": p.base,
            "holdings": p.holdings.map { ["symbol": $0.symbol, "weight": hex($0.weight), "short": $0.short, "currency": $0.currency ?? NSNull()] as [String: Any] },
        ]
        var args: [String: Any] = [
            "portfolio": pf, "interval": interval.rawValue, "tz": deviceZone,
            "bars": input.bars.map { enc($0) }, "fx": input.fx.map { f -> Any in f.map { enc($0) } ?? NSNull() },
            "dividends": input.dividends.map { $0.filter { $0.kind == .dividend }.map { ["t": hex($0.time.timeIntervalSince1970), "v": opt($0.value)] } },
        ]
        if let daily { args["daily"] = result(daily) }
        return call("portfolioBuild", args).flatMap(result)
    }

    static func longer(_ daily: PortfolioResult, interval: Interval) -> PortfolioResult? {
        call("portfolioLonger", ["daily": result(daily), "interval": interval.rawValue]).flatMap(result)
    }

    // MARK: Volume profiles

    static func profile(_ v: Any?) -> VPProfile?? {
        if v is NSNull { return .some(nil) }
        guard let d = v as? [String: Any], let start = num(d["start"]), let end = num(d["end"]), let lo = num(d["lo"]), let step = num(d["step"]),
              let up = dec(d["up"]), let down = dec(d["down"]), up.count == down.count,
              let poc = (d["poc"] as? NSNumber)?.intValue, let vl = (d["vaLow"] as? NSNumber)?.intValue, let vh = (d["vaHigh"] as? NSNumber)?.intValue else { return nil }
        return .some(VPProfile(start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end), lo: lo, step: step,
                               rows: zip(up, down).map { VPRow(up: $0, down: $1) }, poc: poc, vaLow: vl, vaHigh: vh))
    }

    static func profile(_ b: ArraySlice<Bar>, rows: Int, valueArea: Double, from: Date?, to: Date?) -> VPProfile?? {
        guard let r = call("profile", ["bars": enc(Array(b)), "rows": rows, "valueArea": hex(valueArea),
                                       "from": opt(from?.timeIntervalSince1970), "to": opt(to?.timeIntervalSince1970)]) else { return nil }
        return profile(r["profile"])
    }

    static func profiles(chart: [Bar], fine: [Bar]?, chartInterval: Interval, period: Interval, rows: Int, valueArea: Double, utc: Bool) -> [VPProfile]? {
        guard let r = call("profilesFixed", ["chart": enc(chart), "fine": fine.map { enc($0) } ?? NSNull(), "chartInterval": chartInterval.rawValue,
                                             "period": period.rawValue, "rows": rows, "valueArea": hex(valueArea), "utc": utc]),
              let list = r["profiles"] as? [Any] else { return nil }
        let ps = list.map { profile($0) }
        guard ps.allSatisfy({ ($0 ?? nil) != nil }) else { return nil }
        return ps.map { $0!! }
    }

    // MARK: Symbols, curves, financials

    /// SymbolMap's translations: the answer is a string, a flag, a number (hex) or null.
    static func symbol(_ op: String, _ raw: String, now: Date = Date()) -> Any? {
        call("symbol", ["op": op, "raw": raw, "t": hex(now.timeIntervalSince1970), "tz": deviceZone])?["r"]
    }

    static func string(_ op: String, _ raw: String, now: Date = Date()) -> String? { symbol(op, raw, now: now) as? String }

    /// `.some(nil)` when the translation is none.
    static func optString(_ op: String, _ raw: String, now: Date = Date()) -> String?? {
        guard let r = symbol(op, raw, now: now) else { return nil }
        return r is NSNull ? .some(nil) : (r as? String).map { .some($0) }
    }

    static func flag(_ op: String, _ raw: String) -> Bool? { symbol(op, raw) as? Bool }

    static func curveStructure(_ prices: [Double]) -> (label: String, up: Int, down: Int, flat: Int)? {
        guard let r = call("curveStructure", ["prices": enc(prices)]), let l = r["label"] as? String, let u = (r["up"] as? NSNumber)?.intValue,
              let d = (r["down"] as? NSNumber)?.intValue, let f = (r["flat"] as? NSNumber)?.intValue else { return nil }
        return (l, u, d, f)
    }

    static func finKey(_ d: Date) -> String? { call("finKey", ["t": hex(d.timeIntervalSince1970)])?["r"] as? String }
    static func quarterLabel(_ d: Date) -> String? { call("quarterLabel", ["t": hex(d.timeIntervalSince1970)])?["r"] as? String }

    // MARK: Data

    /// A Yahoo chart response's bars (as it came, `body`), or Yahoo's error. nil: Rust couldn't read the request.
    static func yahooBars(_ body: Data, symbol: String, fxFix: Bool) -> Result<(bars: [Bar], currency: String?), DataError>? {
        let req: [String: Any] = ["fn": "swift.yahooBars", "body": String(decoding: body, as: UTF8.self), "symbol": symbol, "fxFix": fxFix]
        guard let data = try? JSONSerialization.data(withJSONObject: req), let text = String(data: data, encoding: .utf8),
              let p = text.withCString({ cz_call($0) }) else { return nil }
        defer { cz_free(p) }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(bytes: p, count: strlen(p)))) as? [String: Any] else { return nil }
        if let e = obj["error"] as? String { return e == "panic" ? nil : .failure(.badResponse(e)) }
        guard let b = bars(obj["bars"]) else { return nil }
        return .success((b, obj["currency"] as? String))
    }
}
#endif
