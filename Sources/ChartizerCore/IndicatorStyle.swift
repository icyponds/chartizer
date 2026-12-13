import SwiftUI

// Customizable inputs and styles for every indicator and for the moving-average set:
// price source, moving-average type, offset, per-line color / width / dash / visibility, guide levels and their
// fill, value precision; plus the person's own defaults for new indicators ("Save as my default").

/// The price an indicator reads from each bar.
enum PriceSource: String, Codable, CaseIterable, Identifiable {
    case close, open, high, low, hl2, hlc3, ohlc4
    var id: String { rawValue }
    var title: String {
        switch self {
        case .close: "Close"; case .open: "Open"; case .high: "High"; case .low: "Low"
        case .hl2: "(H+L)/2"; case .hlc3: "(H+L+C)/3"; case .ohlc4: "(O+H+L+C)/4"
        }
    }
    func values(_ bars: [Bar]) -> [Double] {
        switch self {
        case .close: bars.map(\.close)
        case .open: bars.map(\.open)
        case .high: bars.map(\.high)
        case .low: bars.map(\.low)
        case .hl2: bars.map { ($0.high + $0.low) / 2 }
        case .hlc3: bars.map { ($0.high + $0.low + $0.close) / 3 }
        case .ohlc4: bars.map { ($0.open + $0.high + $0.low + $0.close) / 4 }
        }
    }
}

extension MovingAverage.Kind {
    var title: String {
        switch self {
        case .sma: "Simple (SMA)"; case .ema: "Exponential (EMA)"; case .wma: "Weighted (WMA)"; case .hma: "Hull (HMA)"
        case .vwma: "Volume-weighted (VWMA)"; case .smma: "Smoothed / RMA (SMMA)"; case .dema: "Double EMA (DEMA)"; case .tema: "Triple EMA (TEMA)"
        }
    }

    /// The average of `x` over `n` bars (`volume` only for VWMA). SMA and EMA are the chart's long-standing ones.
    func compute(_ x: [Double], _ n: Int, volume: [Double] = []) -> [Double] {
        let n = max(1, n)
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.movingAverage(self, x, n, volume: volume) { return r }
        #endif
        switch self {
        case .sma: return TA.sma(x, n)
        case .ema: return TA.ema(x, n)
        case .wma: return TA.wma(x, n)
        case .hma:
            let raw = TA.zip2(TA.wma(x, max(1, n / 2)), TA.wma(x, n)) { 2 * $0 - $1 }
            return TA.wma(raw, max(1, Int(Double(n).squareRoot().rounded())))
        case .vwma:
            guard volume.count == x.count else { return TA.sma(x, n) }
            let pv = TA.sma(x.indices.map { x[$0] * volume[$0] }, n), vv = TA.sma(volume, n)
            return TA.zip2(pv, vv) { $1 == 0 ? .nan : $0 / $1 }
        case .smma: return TA.rma(x, n)
        case .dema:
            let e1 = TA.ema(x, n), e2 = TA.ema(e1, n)
            return TA.zip2(e1, e2) { 2 * $0 - $1 }
        case .tema:
            let e1 = TA.ema(x, n), e2 = TA.ema(e1, n), e3 = TA.ema(e2, n)
            return e1.indices.map { i in e3[i].isNaN ? .nan : 3 * e1[i] - 3 * e2[i] + e3[i] }
        }
    }
}

/// Values moved `by` bars: positive later (to the right), negative earlier.
func shifted(_ v: [Double], by k: Int) -> [Double] {
    guard k != 0 else { return v }
    return v.indices.map { i in let j = i - k; return j >= 0 && j < v.count ? v[j] : .nan }
}

extension MovingAverage {
    func values(_ bars: [Bar]) -> [Double] {
        shifted(kind.compute((source ?? .close).values(bars), length, volume: bars.map(\.volume)), by: offset ?? 0)
    }
    /// Length 1…2000, offset ±500, width 0.5…6.
    var validated: MovingAverage {
        var m = self
        m.length = min(max(length, 1), 2000)
        if let o = offset { m.offset = o == 0 ? nil : min(max(o, -500), 500) }
        if let w = width { m.width = min(max(w, 0.5), 6) }
        return m
    }

    /// "8 EMAs & MAs", "4 EMAs", "3 MAs".
    static func title(_ list: [MovingAverage], narrow: Bool = false) -> String {
        let kinds = Set(list.map(\.kind)), n = list.count
        if narrow { return "\(n) MA\(n == 1 ? "" : "s")" }
        if kinds == [.ema] { return "\(n) EMA\(n == 1 ? "" : "s")" }
        if kinds == [.sma] { return "\(n) SMA\(n == 1 ? "" : "s")" }
        if kinds == [.ema, .sma] { return "\(n) EMAs & MAs" }
        return "\(n) MA\(n == 1 ? "" : "s")"
    }
}

/// One output line's look, by line name ("Upper", "Signal"…).
struct LineStyle: Codable, Hashable {
    var color: String? = nil
    var width: Double? = nil
    var dashed: Bool? = nil
    var hidden: Bool? = nil
}

/// What a person changed on an indicator beyond its numeric inputs. Every field optional: nil is the indicator's own.
struct StudyStyle: Codable, Hashable {
    var source: PriceSource? = nil
    var maType: MovingAverage.Kind? = nil
    var offset: Int? = nil
    var precision: Int? = nil
    var lines: [String: LineStyle]? = nil
    var levels: [Double]? = nil
    var showLevels: Bool? = nil
    var levelFill: Bool? = nil
    var isEmpty: Bool { self == StudyStyle() }
}

extension StudyKind {
    /// The price it reads, for indicators that take one (nil: fixed inputs such as high/low/volume).
    var defaultSource: PriceSource? {
        switch self {
        case .bb, .bbPct, .bbWidth, .envelope, .keltner, .wma, .hma, .vwma, .dema, .tema, .linreg,
             .rsi, .macd, .stochRSI, .roc, .mom, .trix, .hv: .close
        case .cci: .hlc3
        default: nil
        }
    }
    /// The moving average it is built on, where that can be changed.
    var defaultMA: MovingAverage.Kind? {
        switch self {
        case .bb, .bbPct, .bbWidth, .envelope: .sma
        case .keltner, .macd: .ema
        default: nil
        }
    }
    /// Takes an offset (overlays drawn on price, and the plain averages).
    var takesOffset: Bool {
        switch self {
        case .bb, .keltner, .donchian, .envelope, .wma, .hma, .vwma, .dema, .tema: true
        default: false
        }
    }
    /// Whole-number inputs (lengths); the rest are multipliers or percentages.
    func isInteger(_ param: Int) -> Bool {
        guard param < params.count else { return true }
        let name = params[param].0.lowercased()
        return !(name.contains("mult") || name.contains("stddev") || name.contains("percent") || name.contains("factor")
                 || name.contains("start") || name.contains("increment") || name == "max" || name.contains("deviations")
                 || name.contains("×") || name.contains("width"))
    }
}

extension Study {
    /// The settings a person can change, applied to an indicator's computed lines.
    func styled(_ out: StudyOutput) -> StudyOutput {
        guard let st = style, !st.isEmpty else { return out }
        var o = out
        if let k = st.offset, k != 0 { for i in o.lines.indices { o.lines[i].values = shifted(o.lines[i].values, by: k) } }
        if let ls = st.lines {
            for i in o.lines.indices {
                guard let l = ls[o.lines[i].name] else { continue }
                if let c = l.color { o.lines[i].colorHex = c; o.lines[i].colors = nil }
                if let w = l.width { o.lines[i].width = CGFloat(w) }
                if let d = l.dashed, o.lines[i].style == .line || o.lines[i].style == .dashed { o.lines[i].style = d ? .dashed : .line }
                if l.hidden == true { o.lines[i].hidden = true }
            }
        }
        if let lv = st.levels { o.levels = lv.sorted() }
        if st.showLevels == false { o.levels = [] }
        if let f = st.levelFill { o.levelFill = f }
        o.precision = st.precision
        return o
    }

    var source: PriceSource? { style?.source ?? kind.defaultSource }
    var maType: MovingAverage.Kind? { style?.maType ?? kind.defaultMA }

    /// Inputs within sense: lengths at least 1 (and whole), other inputs positive.
    var validated: Study {
        var s = self
        for k in s.params.indices {
            var v = s.params[k]
            if !v.isFinite { v = k < kind.params.count ? kind.params[k].1 : 1 }
            v = kind.isInteger(k) ? max(1, min(v.rounded(), 5000)) : max(0.0001, v)
            s.params[k] = v
        }
        if var st = s.style {
            if let o = st.offset { st.offset = o == 0 ? nil : min(max(o, -500), 500) }
            if let p = st.precision { st.precision = min(max(p, 0), 8) }
            if let lv = st.levels { st.levels = lv.filter(\.isFinite).sorted() }
            s.style = st.isEmpty ? nil : st
        }
        return s
    }

    /// The indicator as shipped, ignoring the person's saved default.
    static func shipped(_ kind: StudyKind) -> Study { Study(kind) }
}

/// The person's own defaults: a template per indicator kind and their moving-average set, kept in prefs.json
/// (which syncs between Mac and iPhone). "Reset to defaults" clears them.
enum IndicatorDefaults {
    static let studiesKey = "indicator.defaults", averagesKey = "indicator.movingAverages"

    static func template(_ kind: StudyKind) -> Study? {
        guard let map = LocalPrefs.shared.object(forKey: studiesKey) as? [String: String],
              let json = map[kind.rawValue], let d = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Study.self, from: d)
    }

    static func save(_ s: Study) {
        var t = s; t.id = UUID(); t.paneHeight = nil; t.abovePrice = nil
        // A date anchor belongs to one chart, not to every new VWAP.
        if var v = t.vw, let a = v.anchor, a.hasPrefix("date:") { v.anchor = nil; t.vw = v }
        guard let d = try? JSONEncoder().encode(t), let json = String(data: d, encoding: .utf8) else { return }
        var map = (LocalPrefs.shared.object(forKey: studiesKey) as? [String: String]) ?? [:]
        map[s.kind.rawValue] = json
        LocalPrefs.shared.set(map, forKey: studiesKey)
    }

    static func clear(_ kind: StudyKind) {
        var map = (LocalPrefs.shared.object(forKey: studiesKey) as? [String: String]) ?? [:]
        map[kind.rawValue] = nil
        LocalPrefs.shared.set(map.isEmpty ? nil : map, forKey: studiesKey)
    }

    static var averages: [MovingAverage]? {
        guard let json = LocalPrefs.shared.string(forKey: averagesKey), let d = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([MovingAverage].self, from: d)
    }

    static func saveAverages(_ list: [MovingAverage]) {
        guard let d = try? JSONEncoder().encode(list), let json = String(data: d, encoding: .utf8) else { return }
        LocalPrefs.shared.set(json, forKey: averagesKey)
    }

    /// The person's moving-average set if they saved one, else the shipped one (fresh ids).
    static var startingAverages: [MovingAverage] {
        (averages ?? Defaults.movingAverages).map { var m = $0; m.id = UUID(); return m }
    }

    static func clearAverages() { LocalPrefs.shared.set(nil, forKey: averagesKey) }

    static func clearAll() {
        LocalPrefs.shared.set(nil, forKey: studiesKey)
        LocalPrefs.shared.set(nil, forKey: averagesKey)
    }
}
