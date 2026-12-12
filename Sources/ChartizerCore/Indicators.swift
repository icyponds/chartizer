import SwiftUI

// Indicator library: overlays drawn on the price chart and oscillators drawn in panes below it.
// All computed locally from the chart's bars; NaN where there isn't enough history yet.

enum StudyKind: String, Codable, CaseIterable, Identifiable {
    // Overlays
    case bb = "Bollinger Bands", keltner = "Keltner Channels", donchian = "Donchian Channels", envelope = "Envelope"
    case vwap = "VWAP", supertrend = "SuperTrend", psar = "Parabolic SAR", ichimoku = "Ichimoku Cloud"
    case wma = "Weighted MA", hma = "Hull MA", vwma = "Volume-weighted MA", dema = "Double EMA", tema = "Triple EMA"
    case linreg = "Linear Regression"
    case vpVisible = "Volume Profile (Visible Range)", vpFixed = "Volume Profile (Fixed Period)"
    // Panes
    case rsi = "RSI", macd = "MACD", stoch = "Stochastic", stochRSI = "Stochastic RSI", atr = "ATR", adx = "ADX / DMI"
    case cci = "CCI", willr = "Williams %R", mfi = "Money Flow Index", obv = "On-Balance Volume", cmf = "Chaikin Money Flow"
    case roc = "Rate of Change", mom = "Momentum", ao = "Awesome Oscillator", trix = "TRIX", aroon = "Aroon"
    case hv = "Historical Volatility", bbPct = "Bollinger %B", bbWidth = "Bollinger BandWidth", relVol = "Relative Volume"
    case ultimate = "Ultimate Oscillator", chaikinOsc = "Chaikin Oscillator"

    var id: String { rawValue }

    var overlay: Bool {
        switch self {
        case .bb, .keltner, .donchian, .envelope, .vwap, .supertrend, .psar, .ichimoku, .wma, .hma, .vwma, .dema, .tema, .linreg,
             .vpVisible, .vpFixed: true
        default: false
        }
    }

    /// Short name for the legend ("BB", "RSI").
    var short: String {
        switch self {
        case .bb: "BB"; case .keltner: "KC"; case .donchian: "DC"; case .envelope: "Env"; case .vwap: "VWAP"
        case .supertrend: "SuperTrend"; case .psar: "SAR"; case .ichimoku: "Ichimoku"; case .wma: "WMA"; case .hma: "HMA"
        case .vwma: "VWMA"; case .dema: "DEMA"; case .tema: "TEMA"; case .linreg: "LinReg"
        case .vpVisible: "VPVR"; case .vpFixed: "VP"
        case .rsi: "RSI"; case .macd: "MACD"; case .stoch: "Stoch"; case .stochRSI: "Stoch RSI"; case .atr: "ATR"
        case .adx: "ADX"; case .cci: "CCI"; case .willr: "%R"; case .mfi: "MFI"; case .obv: "OBV"; case .cmf: "CMF"
        case .roc: "ROC"; case .mom: "Mom"; case .ao: "AO"; case .trix: "TRIX"; case .aroon: "Aroon"; case .hv: "HV"
        case .bbPct: "%B"; case .bbWidth: "BBW"; case .relVol: "RVol"; case .ultimate: "UO"; case .chaikinOsc: "Chaikin Osc"
        }
    }

    var keywords: String {
        switch self {
        case .bb: "bollinger bands volatility"; case .vwap: "volume weighted average price"; case .psar: "parabolic stop and reverse"
        case .rsi: "relative strength index"; case .macd: "moving average convergence divergence"; case .atr: "average true range"
        case .adx: "average directional index dmi di"; case .cci: "commodity channel index"; case .willr: "williams percent r"
        case .obv: "on balance volume"; case .ao: "awesome oscillator bill williams"; case .hv: "historical volatility"
        case .relVol: "relative volume rvol"; case .ichimoku: "ichimoku kinko hyo cloud"; case .hma: "hull"
        case .vpVisible: "volume profile vpvr visible range poc value area"
        case .vpFixed: "volume profile session daily weekly fixed period anchored poc value area market profile"
        default: ""
        }
    }

    /// Parameter names and defaults.
    var params: [(String, Double)] {
        switch self {
        case .bb, .bbPct, .bbWidth: [("Length", 20), ("StdDev", 2)]
        case .keltner: [("Length", 20), ("ATR mult", 2), ("ATR length", 10)]
        case .donchian: [("Length", 20)]
        case .envelope: [("Length", 20), ("Percent", 2.5)]
        case .vwap: [("Band 1 ×", 1), ("Band 2 ×", 2), ("Band 3 ×", 3), ("Line width", 1.5)]
        case .supertrend: [("ATR length", 10), ("Factor", 3)]
        case .psar: [("Start", 0.02), ("Increment", 0.02), ("Max", 0.2)]
        case .ichimoku: [("Conversion", 9), ("Base", 26), ("Span B", 52)]
        case .wma, .hma, .vwma, .dema, .tema: [("Length", 20)]
        case .linreg: [("Length", 100), ("Deviations", 2)]
        case .vpVisible: [("Rows", 24), ("Value area %", 70), ("Width %", 30), ("Opacity %", 80)]
        case .vpFixed: [("Rows", 24), ("Value area %", 70), ("Width %", 80), ("Opacity %", 80)]
        case .rsi: [("Length", 14)]
        case .macd: [("Fast", 12), ("Slow", 26), ("Signal", 9)]
        case .stoch: [("%K length", 14), ("%K smoothing", 3), ("%D smoothing", 3)]
        case .stochRSI: [("RSI length", 14), ("Stoch length", 14), ("%K", 3), ("%D", 3)]
        case .atr: [("Length", 14)]
        case .adx: [("Length", 14)]
        case .cci: [("Length", 20)]
        case .willr: [("Length", 14)]
        case .mfi: [("Length", 14)]
        case .obv: []
        case .cmf: [("Length", 20)]
        case .roc: [("Length", 12)]
        case .mom: [("Length", 10)]
        case .ao: []
        case .trix: [("Length", 15)]
        case .aroon: [("Length", 25)]
        case .hv: [("Length", 20)]
        case .relVol: [("Length", 20)]
        case .ultimate: [("Fast", 7), ("Middle", 14), ("Slow", 28)]
        case .chaikinOsc: [("Fast", 3), ("Slow", 10)]
        }
    }

    var defaultColor: String {
        switch self {
        case .bb, .bbPct, .bbWidth: Palette.blue; case .keltner: Palette.teal; case .donchian: Palette.sky; case .envelope: Palette.orange
        case .vwap: Palette.magenta; case .supertrend: Palette.up; case .psar: Palette.blue; case .ichimoku: Palette.blue
        case .rsi: Palette.purple; case .macd: Palette.blue; case .stoch, .stochRSI: Palette.blue; case .atr: Palette.darkRed
        case .adx: Palette.coral; case .cci: Palette.sky; case .willr: Palette.purple; case .mfi: Palette.purple; case .obv: Palette.blue
        case .cmf: Palette.green; case .roc: Palette.blue; case .mom: Palette.blue; case .ao: Palette.up; case .trix: Palette.down
        case .aroon: Palette.orange; case .hv: Palette.blue; case .relVol: Palette.blue; case .ultimate: Palette.down
        case .chaikinOsc: Palette.pink
        case .vpVisible, .vpFixed: Palette.gray
        default: Palette.orange
        }
    }
}

struct Study: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: StudyKind
    var params: [Double]
    var colorHex: String
    /// Height of its pane below the chart, once the user has resized it.
    var paneHeight: Double? = nil
    /// Its pane sits above the price chart (the price chart is a pane like the others and can move).
    var abovePrice: Bool? = nil
    /// Its pane's price scale stretched on the axis (1 = fitted; 2 = twice the span, so flatter).
    var paneScale: Double? = nil
    /// Volume profiles: the period of a fixed profile (an Interval; nil = the next timeframe up from the chart's),
    /// and the drawing options.
    var period: String? = nil
    var vp: VPOptions? = nil
    var vpOptions: VPOptions { vp ?? VPOptions() }
    /// VWAP: anchor, bands (nil on VWAPs saved before anchors: no bands, session / year anchor).
    var vw: VWAPOptions? = nil
    var vwapOptions: VWAPOptions { vw ?? VWAPOptions(bands: [false, false, false]) }
    func profilePeriod(chart: Interval) -> Interval { period.flatMap(Interval.init(rawValue:)) ?? VolumeProfile.defaultPeriod(for: chart) }

    init(_ kind: StudyKind) {
        self.kind = kind; params = kind.params.map(\.1); colorHex = kind.defaultColor
        if kind == .vwap { vw = VWAPOptions() }
    }

    func p(_ i: Int) -> Double { i < params.count ? params[i] : (i < kind.params.count ? kind.params[i].1 : 0) }
    func n(_ i: Int) -> Int { max(1, Int(p(i).rounded())) }
    var title: String {
        if kind == .vpVisible { return "VPVR \(n(0))" }
        if kind == .vwap { return vwapOptions.anchor.map { "VWAP " + VWAPAnchor($0, intraday: false).label } ?? "VWAP" }
        if kind == .vpFixed { return "VP \(period ?? "auto") \(n(0))" }
        let ps = params.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%g", $0) }
        return ps.isEmpty ? kind.short : "\(kind.short) \(ps.joined(separator: " "))"
    }
}

struct StudyLine {
    enum Style { case line, histogram, dots, dashed, stepped }
    var name: String
    var values: [Double]
    var colorHex: String
    var style: Style = .line
    var width: CGFloat = 1.3
    /// Per-bar colors for histograms (e.g. MACD rising/falling); nil = colorHex.
    var colors: [String]? = nil
}

struct StudyOutput {
    var lines: [StudyLine] = []
    var levels: [Double] = []                    // dashed horizontal guides (30/70…)
    var range: (Double, Double)? = nil            // fixed pane scale (0…100)
    var fills: [(Int, Int, String)] = []          // shade between two lines (indices) with a color
}

// MARK: - Math

enum TA {
    static func sma(_ x: [Double], _ n: Int) -> [Double] {
        var out = [Double](repeating: .nan, count: x.count)
        var sum = 0.0, cnt = 0
        var window: [Double] = []
        window.reserveCapacity(n)
        for i in x.indices {
            let v = x[i]
            if v.isNaN { sum = 0; cnt = 0; window.removeAll(keepingCapacity: true); continue }
            window.append(v); sum += v; cnt += 1
            if window.count > n { sum -= window.removeFirst(); cnt -= 1 }
            if window.count == n { out[i] = sum / Double(n) }
        }
        return out
    }

    static func ema(_ x: [Double], _ n: Int) -> [Double] { smooth(x, alpha: 2 / Double(n + 1), seed: n) }
    /// Wilder's smoothing (RMA), used by RSI/ATR/ADX.
    static func rma(_ x: [Double], _ n: Int) -> [Double] { smooth(x, alpha: 1 / Double(n), seed: n) }

    private static func smooth(_ x: [Double], alpha: Double, seed n: Int) -> [Double] {
        var out = [Double](repeating: .nan, count: x.count)
        var prev = Double.nan, seedSum = 0.0, seedCnt = 0
        for i in x.indices {
            let v = x[i]
            guard !v.isNaN else { continue }
            if prev.isNaN {
                seedSum += v; seedCnt += 1
                if seedCnt == n { prev = seedSum / Double(n); out[i] = prev }
            } else {
                prev = alpha * v + (1 - alpha) * prev; out[i] = prev
            }
        }
        return out
    }

    static func wma(_ x: [Double], _ n: Int) -> [Double] {
        var out = [Double](repeating: .nan, count: x.count)
        let denom = Double(n * (n + 1) / 2)
        guard n > 0, x.count >= n else { return out }
        for i in (n - 1)..<x.count {
            var s = 0.0, bad = false
            for k in 0..<n { let v = x[i - n + 1 + k]; if v.isNaN { bad = true; break }; s += v * Double(k + 1) }
            if !bad { out[i] = s / denom }
        }
        return out
    }

    static func stdev(_ x: [Double], _ n: Int) -> [Double] {
        var out = [Double](repeating: .nan, count: x.count)
        guard n > 1, x.count >= n else { return out }
        for i in (n - 1)..<x.count {
            let w = x[(i - n + 1)...i]
            if w.contains(where: \.isNaN) { continue }
            let m = w.reduce(0, +) / Double(n)
            out[i] = sqrt(w.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(n))     // population, like most charting tools
        }
        return out
    }

    static func highest(_ x: [Double], _ n: Int) -> [Double] { rolling(x, n) { $0.max()! } }
    static func lowest(_ x: [Double], _ n: Int) -> [Double] { rolling(x, n) { $0.min()! } }

    private static func rolling(_ x: [Double], _ n: Int, _ f: (ArraySlice<Double>) -> Double) -> [Double] {
        var out = [Double](repeating: .nan, count: x.count)
        guard n > 0, x.count >= n else { return out }
        for i in (n - 1)..<x.count { out[i] = f(x[(i - n + 1)...i]) }
        return out
    }

    static func trueRange(_ b: [Bar]) -> [Double] {
        b.indices.map { i in
            i == 0 ? b[i].high - b[i].low
                : max(b[i].high - b[i].low, abs(b[i].high - b[i - 1].close), abs(b[i].low - b[i - 1].close))
        }
    }

    static func atr(_ b: [Bar], _ n: Int) -> [Double] { rma(trueRange(b), n) }

    static func rsi(_ x: [Double], _ n: Int) -> [Double] {
        var up = [Double](repeating: .nan, count: x.count), dn = up
        for i in 1..<max(1, x.count) {
            let d = x[i] - x[i - 1]
            up[i] = max(d, 0); dn[i] = max(-d, 0)
        }
        let au = rma(up, n), ad = rma(dn, n)
        return x.indices.map { i in
            guard !au[i].isNaN, !ad[i].isNaN else { return .nan }
            return ad[i] == 0 ? 100 : (au[i] == 0 ? 0 : 100 - 100 / (1 + au[i] / ad[i]))
        }
    }

    static func zip2(_ a: [Double], _ b: [Double], _ f: (Double, Double) -> Double) -> [Double] {
        a.indices.map { i in a[i].isNaN || b[i].isNaN ? .nan : f(a[i], b[i]) }
    }

    static func change(_ x: [Double], _ n: Int) -> [Double] {
        x.indices.map { i in i >= n && !x[i].isNaN && !x[i - n].isNaN ? x[i] - x[i - n] : .nan }
    }
}

extension Study {
    /// `utcSessions`: 24-hour markets (crypto) start a new VWAP session at 00:00 UTC instead of New York midnight.
    func compute(_ bars: [Bar], intraday: Bool, utcSessions: Bool = false) -> StudyOutput {
        let c = bars.map(\.close), h = bars.map(\.high), l = bars.map(\.low), v = bars.map(\.volume)
        let hl2 = bars.map { ($0.high + $0.low) / 2 }, hlc3 = bars.map { ($0.high + $0.low + $0.close) / 3 }
        let col = colorHex
        let N = bars.count
        func line(_ name: String, _ x: [Double], _ hex: String? = nil, _ style: StudyLine.Style = .line) -> StudyLine {
            StudyLine(name: name, values: x, colorHex: hex ?? col, style: style)
        }
        switch kind {
        case .vpVisible, .vpFixed:
            return StudyOutput()        // VolumeProfile.swift; ChartView builds and draws them
        case .bb, .bbPct, .bbWidth:
            let m = TA.sma(c, n(0)), sd = TA.stdev(c, n(0)), k = p(1)
            let up = TA.zip2(m, sd) { $0 + k * $1 }, lo = TA.zip2(m, sd) { $0 - k * $1 }
            if kind == .bbPct {
                let pb = c.indices.map { i in up[i].isNaN || up[i] == lo[i] ? Double.nan : (c[i] - lo[i]) / (up[i] - lo[i]) }
                return StudyOutput(lines: [line("%B", pb)], levels: [0, 1])
            }
            if kind == .bbWidth {
                return StudyOutput(lines: [line("BBW", c.indices.map { i in m[i].isNaN || m[i] == 0 ? .nan : (up[i] - lo[i]) / m[i] })])
            }
            return StudyOutput(lines: [line("Basis", m, Palette.orange), line("Upper", up), line("Lower", lo)], fills: [(1, 2, col)])
        case .keltner:
            let m = TA.ema(c, n(0)), a = TA.atr(bars, n(2)), k = p(1)
            return StudyOutput(lines: [line("Basis", m), line("Upper", TA.zip2(m, a) { $0 + k * $1 }), line("Lower", TA.zip2(m, a) { $0 - k * $1 })],
                               fills: [(1, 2, col)])
        case .donchian:
            let up = TA.highest(h, n(0)), lo = TA.lowest(l, n(0))
            return StudyOutput(lines: [line("Upper", up), line("Lower", lo), line("Basis", TA.zip2(up, lo) { ($0 + $1) / 2 }, Palette.orange)],
                               fills: [(0, 1, col)])
        case .envelope:
            let m = TA.sma(c, n(0)), k = p(1) / 100
            return StudyOutput(lines: [line("Basis", m, Palette.orange), line("Upper", m.map { $0 * (1 + k) }), line("Lower", m.map { $0 * (1 - k) })],
                               fills: [(1, 2, col)])
        case .vwap:
            // Anchored to a period (session on intraday charts, year on daily and longer by default), a date, or the
            // bars in view (ChartView recomputes that one from the first visible bar).
            _ = (v, hlc3)
            let anchor = VWAPAnchor(vwapOptions.anchor, intraday: intraday)
            return VWAPCalc.output(VWAPCalc.compute(bars, anchor: anchor, utc: utcSessions), study: self)
        case .supertrend:
            let a = TA.atr(bars, n(0)), f = p(1)
            var upL = [Double](repeating: .nan, count: N), dnL = upL
            var finalUp = Double.nan, finalDn = Double.nan, trendUp = true
            for i in 0..<N where !a[i].isNaN {
                let bu = hl2[i] + f * a[i], bl = hl2[i] - f * a[i]
                let pc = i > 0 ? c[i - 1] : c[i]
                finalUp = finalUp.isNaN || bu < finalUp || pc > finalUp ? bu : finalUp
                finalDn = finalDn.isNaN || bl > finalDn || pc < finalDn ? bl : finalDn
                if trendUp, c[i] < finalDn { trendUp = false } else if !trendUp, c[i] > finalUp { trendUp = true }
                if trendUp { dnL[i] = finalDn } else { upL[i] = finalUp }
            }
            return StudyOutput(lines: [StudyLine(name: "Up trend", values: dnL, colorHex: Palette.up, style: .stepped, width: 1.6),
                                       StudyLine(name: "Down trend", values: upL, colorHex: Palette.down, style: .stepped, width: 1.6)])
        case .psar:
            var out = [Double](repeating: .nan, count: N)
            guard N > 2 else { return StudyOutput(lines: [line("SAR", out, nil, .dots)]) }
            var up = c[1] >= c[0], sar = up ? l[0] : h[0], ep = up ? h[1] : l[1], af = p(0)
            for i in 1..<N {
                sar += af * (ep - sar)
                if up {
                    sar = min(sar, l[i - 1], i > 1 ? l[i - 2] : l[i - 1])
                    if l[i] < sar { up = false; sar = ep; ep = l[i]; af = p(0) }
                    else if h[i] > ep { ep = h[i]; af = min(af + p(1), p(2)) }
                } else {
                    sar = max(sar, h[i - 1], i > 1 ? h[i - 2] : h[i - 1])
                    if h[i] > sar { up = true; sar = ep; ep = h[i]; af = p(0) }
                    else if l[i] < ep { ep = l[i]; af = min(af + p(1), p(2)) }
                }
                out[i] = sar
            }
            return StudyOutput(lines: [line("SAR", out, nil, .dots)])
        case .ichimoku:
            func mid(_ k: Int) -> [Double] { TA.zip2(TA.highest(h, k), TA.lowest(l, k)) { ($0 + $1) / 2 } }
            let conv = mid(n(0)), base = mid(n(1)), spanB0 = mid(n(2)), shift = n(1) - 1
            let spanA0 = TA.zip2(conv, base) { ($0 + $1) / 2 }
            // Spans are plotted `shift` bars ahead; values past the last bar are dropped.
            func fwd(_ x: [Double]) -> [Double] { (0..<N).map { $0 - shift >= 0 ? x[$0 - shift] : .nan } }
            return StudyOutput(lines: [line("Conversion", conv, Palette.blue), line("Base", base, Palette.darkRed),
                                       line("Span A", fwd(spanA0), Palette.green), line("Span B", fwd(spanB0), Palette.down)],
                               fills: [(2, 3, Palette.green)])
        case .wma: return StudyOutput(lines: [line("WMA", TA.wma(c, n(0)))])
        case .hma:
            let k = n(0)
            let raw = TA.zip2(TA.wma(c, max(1, k / 2)), TA.wma(c, k)) { 2 * $0 - $1 }
            return StudyOutput(lines: [line("HMA", TA.wma(raw, max(1, Int(Double(k).squareRoot().rounded()))))])
        case .vwma:
            let pv = TA.sma(c.indices.map { c[$0] * v[$0] }, n(0)), vv = TA.sma(v, n(0))
            return StudyOutput(lines: [line("VWMA", TA.zip2(pv, vv) { $1 == 0 ? .nan : $0 / $1 })])
        case .dema:
            let e1 = TA.ema(c, n(0)), e2 = TA.ema(e1, n(0))
            return StudyOutput(lines: [line("DEMA", TA.zip2(e1, e2) { 2 * $0 - $1 })])
        case .tema:
            let e1 = TA.ema(c, n(0)), e2 = TA.ema(e1, n(0)), e3 = TA.ema(e2, n(0))
            return StudyOutput(lines: [line("TEMA", e1.indices.map { i in e3[i].isNaN ? .nan : 3 * e1[i] - 3 * e2[i] + e3[i] })])
        case .linreg:
            // Least-squares line over the last `Length` bars, with ±deviation channel.
            var mid = [Double](repeating: .nan, count: N), up = mid, lo = mid
            let k = min(n(0), N)
            if k >= 2 {
                let xs = (0..<k).map(Double.init), ys = Array(c.suffix(k))
                let mx = xs.reduce(0, +) / Double(k), my = ys.reduce(0, +) / Double(k)
                let sxy = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }, sxx = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
                let slope = sxx == 0 ? 0 : sxy / sxx, icpt = my - slope * mx
                let dev = sqrt(zip(xs, ys).reduce(0) { $0 + pow($1.1 - (icpt + slope * $1.0), 2) } / Double(k))
                for j in 0..<k {
                    let y = icpt + slope * Double(j), i = N - k + j
                    mid[i] = y; up[i] = y + p(1) * dev; lo[i] = y - p(1) * dev
                }
            }
            return StudyOutput(lines: [line("LinReg", mid), line("Upper", up, nil, .dashed), line("Lower", lo, nil, .dashed)])

        case .rsi:
            return StudyOutput(lines: [line("RSI", TA.rsi(c, n(0)))], levels: [30, 50, 70], range: (0, 100), fills: [])
        case .macd:
            let m = TA.zip2(TA.ema(c, n(0)), TA.ema(c, n(1))) { $0 - $1 }
            let sig = TA.ema(m, n(2)), hist = TA.zip2(m, sig) { $0 - $1 }
            let colors = hist.indices.map { i -> String in
                let x = hist[i], prev = i > 0 ? hist[i - 1] : .nan
                if x >= 0 { return prev.isNaN || x >= prev ? Palette.histUp : Palette.histUpSoft }
                return prev.isNaN || x <= prev ? Palette.coral : Palette.histDownSoft
            }
            return StudyOutput(lines: [StudyLine(name: "Histogram", values: hist, colorHex: Palette.histUp, style: .histogram, colors: colors),
                                       line("MACD", m, col), line("Signal", sig, Palette.orange)], levels: [0])
        case .stoch:
            let hh = TA.highest(h, n(0)), ll = TA.lowest(l, n(0))
            let raw = c.indices.map { i in hh[i].isNaN || hh[i] == ll[i] ? Double.nan : 100 * (c[i] - ll[i]) / (hh[i] - ll[i]) }
            let k = TA.sma(raw, n(1)), d = TA.sma(k, n(2))
            return StudyOutput(lines: [line("%K", k), line("%D", d, Palette.orange)], levels: [20, 50, 80], range: (0, 100))
        case .stochRSI:
            let r = TA.rsi(c, n(0)), hh = TA.highest(r, n(1)), ll = TA.lowest(r, n(1))
            let raw = r.indices.map { i in hh[i].isNaN || hh[i] == ll[i] ? Double.nan : 100 * (r[i] - ll[i]) / (hh[i] - ll[i]) }
            let k = TA.sma(raw, n(2)), d = TA.sma(k, n(3))
            return StudyOutput(lines: [line("%K", k), line("%D", d, Palette.orange)], levels: [20, 50, 80], range: (0, 100))
        case .atr:
            return StudyOutput(lines: [line("ATR", TA.atr(bars, n(0)))])
        case .adx:
            var pdm = [Double](repeating: 0, count: N), mdm = pdm
            for i in 1..<max(1, N) {
                let upMove = h[i] - h[i - 1], dnMove = l[i - 1] - l[i]
                pdm[i] = upMove > dnMove && upMove > 0 ? upMove : 0
                mdm[i] = dnMove > upMove && dnMove > 0 ? dnMove : 0
            }
            let tr = TA.rma(TA.trueRange(bars), n(0))
            let pdi = TA.zip2(TA.rma(pdm, n(0)), tr) { $1 == 0 ? 0 : 100 * $0 / $1 }
            let mdi = TA.zip2(TA.rma(mdm, n(0)), tr) { $1 == 0 ? 0 : 100 * $0 / $1 }
            let dx = TA.zip2(pdi, mdi) { $0 + $1 == 0 ? 0 : 100 * abs($0 - $1) / ($0 + $1) }
            return StudyOutput(lines: [line("ADX", TA.rma(dx, n(0)), Palette.coral), line("+DI", pdi, Palette.blue), line("−DI", mdi, Palette.orange)],
                               levels: [20], range: (0, 100))
        case .cci:
            let m = TA.sma(hlc3, n(0))
            var out = [Double](repeating: .nan, count: N)
            for i in 0..<N where !m[i].isNaN && i >= n(0) - 1 {
                let md = hlc3[(i - n(0) + 1)...i].reduce(0) { $0 + abs($1 - m[i]) } / Double(n(0))
                out[i] = md == 0 ? 0 : (hlc3[i] - m[i]) / (0.015 * md)
            }
            return StudyOutput(lines: [line("CCI", out)], levels: [-100, 0, 100])
        case .willr:
            let hh = TA.highest(h, n(0)), ll = TA.lowest(l, n(0))
            return StudyOutput(lines: [line("%R", c.indices.map { i in hh[i].isNaN || hh[i] == ll[i] ? .nan : -100 * (hh[i] - c[i]) / (hh[i] - ll[i]) })],
                               levels: [-80, -50, -20], range: (-100, 0))
        case .mfi:
            var pos = [Double](repeating: .nan, count: N), neg = pos
            for i in 1..<max(1, N) {
                let flow = hlc3[i] * v[i]
                pos[i] = hlc3[i] > hlc3[i - 1] ? flow : 0; neg[i] = hlc3[i] < hlc3[i - 1] ? flow : 0
            }
            let ps = TA.sma(pos, n(0)), ns = TA.sma(neg, n(0))
            return StudyOutput(lines: [line("MFI", TA.zip2(ps, ns) { $1 == 0 ? 100 : 100 - 100 / (1 + $0 / $1) })], levels: [20, 50, 80], range: (0, 100))
        case .obv:
            var out = [Double](repeating: 0, count: N)
            for i in 1..<max(1, N) { out[i] = out[i - 1] + (c[i] > c[i - 1] ? v[i] : c[i] < c[i - 1] ? -v[i] : 0) }
            return StudyOutput(lines: [line("OBV", out)])
        case .cmf, .chaikinOsc:
            let mfv = bars.indices.map { i in h[i] == l[i] ? 0 : ((c[i] - l[i]) - (h[i] - c[i])) / (h[i] - l[i]) * v[i] }
            if kind == .chaikinOsc {
                var adl = [Double](repeating: 0, count: N)
                for i in 0..<N { adl[i] = (i > 0 ? adl[i - 1] : 0) + mfv[i] }
                return StudyOutput(lines: [line("Chaikin Osc", TA.zip2(TA.ema(adl, n(0)), TA.ema(adl, n(1))) { $0 - $1 })], levels: [0])
            }
            return StudyOutput(lines: [line("CMF", TA.zip2(TA.sma(mfv, n(0)), TA.sma(v, n(0))) { $1 == 0 ? 0 : $0 / $1 })], levels: [0])
        case .roc:
            return StudyOutput(lines: [line("ROC", c.indices.map { i in i >= n(0) && c[i - n(0)] != 0 ? 100 * (c[i] / c[i - n(0)] - 1) : .nan })], levels: [0])
        case .mom:
            return StudyOutput(lines: [line("Mom", TA.change(c, n(0)))], levels: [0])
        case .ao:
            let ao = TA.zip2(TA.sma(hl2, 5), TA.sma(hl2, 34)) { $0 - $1 }
            let colors = ao.indices.map { i in i > 0 && !ao[i - 1].isNaN && ao[i] < ao[i - 1] ? Palette.down : Palette.up }
            return StudyOutput(lines: [StudyLine(name: "AO", values: ao, colorHex: Palette.up, style: .histogram, colors: colors)], levels: [0])
        case .trix:
            let e3 = TA.ema(TA.ema(TA.ema(c.map { log(max($0, 1e-12)) }, n(0)), n(0)), n(0))
            return StudyOutput(lines: [line("TRIX", e3.indices.map { i in i > 0 && !e3[i].isNaN && !e3[i - 1].isNaN ? 10000 * (e3[i] - e3[i - 1]) : .nan })],
                               levels: [0])
        case .aroon:
            let k = n(0)
            var up = [Double](repeating: .nan, count: N), dn = up
            if N > k {
                for i in k..<N {
                    let w = (i - k)...i
                    let hi = w.max { h[$0] < h[$1] }!, lo = w.min { l[$0] < l[$1] }!     // last occurrence wins ties
                    up[i] = 100 * Double(k - (i - hi)) / Double(k); dn[i] = 100 * Double(k - (i - lo)) / Double(k)
                }
            }
            return StudyOutput(lines: [line("Up", up, Palette.orange), line("Down", dn, Palette.blue)], range: (0, 100))
        case .hv:
            let r = c.indices.map { i in i > 0 && c[i - 1] > 0 && c[i] > 0 ? log(c[i] / c[i - 1]) : Double.nan }
            let periods: Double = intraday ? 252 * 6.5 * 60 / 60 : 252      // intraday treated per hour-ish; daily → annual
            return StudyOutput(lines: [line("HV %", TA.stdev(r, n(0)).map { $0 * sqrt(periods) * 100 })])
        case .relVol:
            let avg = TA.sma(v, n(0))
            let rv = v.indices.map { i in i > 0 && !avg[i - 1].isNaN && avg[i - 1] > 0 ? v[i] / avg[i - 1] : Double.nan }
            let colors = bars.map { $0.close >= $0.open ? Palette.histUp : Palette.histDown }
            return StudyOutput(lines: [StudyLine(name: "RVol", values: rv, colorHex: col, style: .histogram, colors: colors)], levels: [1])
        case .ultimate:
            var bp = [Double](repeating: .nan, count: N), tr = bp
            for i in 1..<max(1, N) {
                let lowv = min(l[i], c[i - 1]), highv = max(h[i], c[i - 1])
                bp[i] = c[i] - lowv; tr[i] = highv - lowv
            }
            func avg(_ k: Int) -> [Double] { TA.zip2(TA.sma(bp, k), TA.sma(tr, k)) { $1 == 0 ? .nan : $0 / $1 } }
            let a1 = avg(n(0)), a2 = avg(n(1)), a3 = avg(n(2))
            let uo = a1.indices.map { i in a3[i].isNaN || a2[i].isNaN || a1[i].isNaN ? Double.nan : 100 * (4 * a1[i] + 2 * a2[i] + a3[i]) / 7 }
            return StudyOutput(lines: [line("UO", uo)], levels: [30, 50, 70], range: (0, 100))
        }
    }
}

// MARK: - Picker and settings UI

/// Searchable indicator list (⌘/ or the Indicators button). Click to add.
struct IndicatorPicker: View {
    @Environment(Store.self) private var store
    var onEditMAs: () -> Void = {}
    @StateVar private var query = ""

    private var matches: [StudyKind] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return StudyKind.allCases }
        return StudyKind.allCases.filter { $0.rawValue.lowercased().contains(q) || $0.short.lowercased().contains(q) || $0.keywords.contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search indicators", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    #if os(iOS)
                    // On the phone the legend has no gear: edit each indicator from here.
                    if query.isEmpty, !store.studies.isEmpty {
                        Text("On the chart").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
                        ForEach(store.studies) { st in
                            NavigationLink {
                                ScrollView { StudySettings(id: st.id).frame(maxWidth: .infinity) }
                                    .navigationTitle(st.title).navigationBarTitleDisplayMode(.inline)
                            } label: { row(st.title, detail: "Edit") }
                            .buttonStyle(.plain)
                        }
                    }
                    #endif
                    if query.isEmpty {
                        Button { onEditMAs() } label: {
                            row("Moving averages (SMA / EMA)…", detail: "\(store.movingAverages.count) on chart")
                        }.buttonStyle(.plain)
                    }
                    section("On the price chart", matches.filter(\.overlay))
                    section("Below the chart", matches.filter { !$0.overlay })
                }
            }
            .frame(height: 380)
            if !store.studies.isEmpty {
                Divider()
                Text("On chart: " + store.studies.map(\.title).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(width: 320)
    }

    @ViewBuilder private func section(_ title: String, _ kinds: [StudyKind]) -> some View {
        if !kinds.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
            ForEach(kinds) { k in
                Button { store.addStudy(k) } label: {
                    row(k.rawValue, detail: store.studies.contains { $0.kind == k } ? "added" : k.short == k.rawValue ? "" : k.short)
                }.buttonStyle(.plain)
            }
        }
    }

    private func row(_ title: String, detail: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .contentShape(Rectangle())
        .modifier(HoverHighlight())
    }
}

private struct HoverHighlight: ViewModifier {
    @StateVar private var on = false
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentColor.opacity(0.12) : .clear))
            .onHover { on = $0 }
    }
}

/// Inputs and color for one indicator (legend gear).
struct StudySettings: View {
    @Environment(Store.self) private var store
    let id: UUID

    var body: some View {
        if let i = store.studies.firstIndex(where: { $0.id == id }) {
            let s = store.studies[i]
            VStack(alignment: .leading, spacing: 8) {
                Text(s.kind.rawValue).font(.headline)
                ForEach(Array(s.kind.params.enumerated()), id: \.offset) { k, p in
                    let value = Binding(get: { store.studies[i].p(k) }, set: { (v: Double) in
                        var st = store.studies[i]
                        while st.params.count <= k { st.params.append(st.kind.params[st.params.count].1) }
                        st.params[k] = max(p.1 < 1 ? 0.0001 : 1, p.0.hasSuffix("%") ? min(v, 100) : v)
                        store.studies[i] = st
                    })
                    SettingRow(p.0) {
                        // Percentages: a slider with the number beside it.
                        if p.0.hasSuffix("%") {
                            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0.rounded() }), in: 1...100)
                                .frame(maxWidth: .infinity)
                            TextField("", value: value, format: .number).frame(width: 44).multilineTextAlignment(.trailing)
                        } else {
                            TextField("", value: value, format: .number).frame(width: 70)
                        }
                    }
                }
                if s.kind == .vpFixed || s.kind == .vpVisible { ProfileSettings(index: i) }
                if s.kind == .vwap { VWAPSettings(index: i) }
                if s.kind != .vpFixed && s.kind != .vpVisible {
                SettingRow("Color") {
                    ColorPicker("", selection: Binding(get: { Color(hex: store.studies[i].colorHex) }, set: { c in
                        store.studies[i].colorHex = c.hexString
                    })).labelsHidden()
                }
                }
                HStack {
                    Button("Defaults") { var st = Study(s.kind); st.id = s.id; store.studies[i] = st }
                    Spacer()
                    Button("Remove", role: .destructive) { store.removeStudy(s.id) }
                }
            }
            .padding(16)
            .frame(width: 300)
        }
    }
}


/// A VWAP's anchor (a period, the bars in view, or a date), its ±σ bands and their fill.
struct VWAPSettings: View {
    @Environment(Store.self) private var store
    let index: Int

    private var opts: VWAPOptions { store.studies[index].vwapOptions }
    private func set(_ f: (inout VWAPOptions) -> Void) { var o = opts; f(&o); store.studies[index].vw = o }

    var body: some View {
        let anchor = VWAPAnchor(opts.anchor, intraday: store.interval.isIntraday)
        let isDate: Bool = { if case .date = anchor { return true }; return false }()
        VStack(alignment: .leading, spacing: 6) {
            Picker("Anchor", selection: Binding(get: { isDate ? "date" : (opts.anchor ?? "") }, set: { v in
                set { o in
                    if v == "date" { o.anchor = VWAPAnchor.date(store.bars.last.map { Calendar.current.startOfDay(for: $0.time) } ?? Date()).raw }
                    else { o.anchor = v.isEmpty ? nil : v }
                }
            })) {
                Text("Auto (\(store.interval.isIntraday ? "session" : "year"))").tag("")
                ForEach(VWAPAnchor.periods, id: \.0) { Text($0.1).tag($0.0.rawValue) }
                Text("Bars in view").tag("visible")
                Text("From a date…").tag("date")
            }
            .frame(width: 216)
            if case .date(let d) = anchor {
                DatePicker("From", selection: Binding(get: { d }, set: { v in set { $0.anchor = VWAPAnchor.date(v).raw } }),
                           displayedComponents: store.interval.isIntraday ? [.date, .hourAndMinute] : [.date])
                    .frame(width: 216)
            }
            HStack(spacing: 10) {
                Text("Bands")
                ForEach(0..<3, id: \.self) { k in
                    Toggle("±\(String(format: "%g", store.studies[index].p(k)))σ", isOn: Binding(
                        get: { k < opts.bands.count && opts.bands[k] },
                        set: { v in set { o in while o.bands.count < 3 { o.bands.append(false) }; o.bands[k] = v } }))
                }
            }
            Toggle("Shade the inner band", isOn: Binding(get: { opts.fill }, set: { v in set { $0.fill = v } }))
            if Platform.isMac { Text("Right-click the chart for a VWAP anchored at that bar.").font(.caption).foregroundStyle(.secondary) }
        }
        #if os(macOS)
        .toggleStyle(.checkbox)
        #endif
    }
}

/// Period, placement and on / off options of a volume profile. Its colors come from the chart theme.
struct ProfileSettings: View {
    @Environment(Store.self) private var store
    let index: Int

    private func opt(_ kp: WritableKeyPath<VPOptions, Bool>) -> Binding<Bool> {
        Binding(get: { store.studies[index].vpOptions[keyPath: kp] },
                set: { v in var o = store.studies[index].vpOptions; o[keyPath: kp] = v; store.studies[index].vp = o })
    }

    private func flag(_ kp: WritableKeyPath<VPOptions, Bool?>) -> Binding<Bool> {
        Binding(get: { store.studies[index].vpOptions[keyPath: kp] ?? false },
                set: { v in var o = store.studies[index].vpOptions; o[keyPath: kp] = v; store.studies[index].vp = o })
    }

    var body: some View {
        let st = store.studies[index]
        VStack(alignment: .leading, spacing: 6) {
            if st.kind == .vpFixed {
                SettingRow("Period") {
                    Picker("", selection: Binding(get: { st.period ?? "" }, set: { store.studies[index].period = $0.isEmpty ? nil : $0 })) {
                        Text("Auto (\(VolumeProfile.defaultPeriod(for: store.interval).longName))").tag("")
                        ForEach(VolumeProfile.periods) { Text($0.longName).tag($0.rawValue) }
                    }
                    .labelsHidden()
                }
            }
            SettingRow("Placement") {
                Picker("", selection: opt(\.left)) { Text("Left").tag(true); Text("Right").tag(false) }
                    .pickerStyle(.segmented).labelsHidden()
            }
            SettingRow("Style") {
                Picker("", selection: Binding(get: { st.vpOptions.drawStyle }, set: { v in
                    var o = store.studies[index].vpOptions; o.style = v; o.outline = v != .filled; store.studies[index].vp = o
                })) { ForEach(VPStyle.allCases) { Text($0.label).tag($0) } }
                    .labelsHidden()
            }
            if st.vpOptions.drawStyle != .filled {
                SettingRow("Outline width") {
                    Stepper(String(format: "%g pt", st.vpOptions.lineWidth), value: Binding(get: { st.vpOptions.lineWidth }, set: { v in
                        var o = store.studies[index].vpOptions; o.outlineWidth = v; store.studies[index].vp = o
                    }), in: 0.5...4, step: 0.5)
                }
            }
            Toggle("Up / down colors", isOn: opt(\.split))
            Toggle("Point of control", isOn: opt(\.poc))
            Toggle("Value area lines", isOn: opt(\.valueArea))
            if st.kind == .vpFixed {
                Toggle("Extend POC until revisited", isOn: opt(\.extendPOC))
                Toggle("Extend value area until revisited", isOn: flag(\.extendVA))
                Toggle("Previous period high / low", isOn: flag(\.priorLevels))
                Toggle("Period open lines", isOn: flag(\.openLines))
                Toggle("Volume and range under each", isOn: flag(\.stats))
            }
            Toggle("Price labels", isOn: opt(\.labels))
            Text("Colors follow the chart theme.").font(.caption).foregroundStyle(.secondary)
        }
        #if os(macOS)
        .toggleStyle(.checkbox)
        #endif
    }
}

/// One row of an indicator's settings: the name in a fixed-width column, then its control, so every row lines up.
struct SettingRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 100, alignment: .leading)
            content
        }
    }
}
