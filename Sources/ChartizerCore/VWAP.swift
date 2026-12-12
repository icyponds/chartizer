import Foundation

// VWAP with an anchor: each session / week / month / quarter / year (resets at the period's start, as the volume
// profiles do), the bars in view, or a date. Bands at ±k volume-weighted standard deviations. Several can sit on one
// chart, each with its own anchor and color.

struct VWAPOptions: Codable, Hashable {
    /// "D", "W", "M", "3M", "12M" (an Interval), "visible", or "t:<seconds since 1970>"; nil = session on intraday
    /// charts, year on daily and longer.
    var anchor: String? = nil
    /// ±1σ, ±2σ, ±3σ bands shown.
    var bands = [true, true, false]
    /// Shade inside the innermost band shown.
    var fill = true
}

enum VWAPAnchor: Equatable {
    case period(Interval), visible, date(Date)

    init(_ raw: String?, intraday: Bool) {
        if raw == "visible" { self = .visible }
        else if let r = raw, r.hasPrefix("t:"), let t = Double(r.dropFirst(2)) { self = .date(Date(timeIntervalSince1970: t)) }
        else if let r = raw, let iv = Interval(rawValue: r) { self = .period(iv) }
        else { self = .period(intraday ? .d1 : .mo12) }
    }

    var raw: String {
        switch self {
        case .period(let iv): iv.rawValue
        case .visible: "visible"
        case .date(let d): "t:\(Int(d.timeIntervalSince1970))"
        }
    }

    /// For the legend: "D", "Q", "Y", "visible", "⚓ Mar 3 '26".
    var label: String {
        switch self {
        case .period(let iv):
            switch iv { case .d1: "D"; case .w1: "W"; case .mo1: "M"; case .mo3: "Q"; case .mo6: "H"; case .mo12: "Y"; default: iv.rawValue }
        case .visible: "visible"
        case .date(let d):
            "⚓ " + d.formatted(.dateTime.month(.abbreviated).day()) + " '" + String(Calendar.current.component(.year, from: d) % 100)
        }
    }

    static let periods: [(Interval, String)] = [(.d1, "Session (day)"), (.w1, "Week"), (.mo1, "Month"), (.mo3, "Quarter"),
                                                (.mo6, "Half year"), (.mo12, "Year")]
}

enum VWAPCalc {
    /// VWAP and its volume-weighted standard deviation over typical price (H+L+C)/3, from bar `start`, starting
    /// again wherever `reset(i)` is true (that bar is left empty so the line doesn't jump across).
    static func run(_ bars: [Bar], from start: Int = 0, reset: (Int) -> Bool = { _ in false }) -> (vwap: [Double], sd: [Double]) {
        var vw = [Double](repeating: .nan, count: bars.count), sd = vw
        var pv = 0.0, pv2 = 0.0, vol = 0.0
        guard start < bars.count else { return (vw, sd) }
        for i in max(0, start)..<bars.count {
            let b = bars[i]
            let newPeriod = i > start && reset(i)
            if newPeriod { pv = 0; pv2 = 0; vol = 0 }
            let w = b.volume > 0 ? b.volume : 1, tp = (b.high + b.low + b.close) / 3
            pv += tp * w; pv2 += tp * tp * w; vol += w
            let m = pv / vol
            if !newPeriod { vw[i] = m; sd[i] = (max(0, pv2 / vol - m * m)).squareRoot() }
        }
        return (vw, sd)
    }

    /// The VWAP of `bars` for this anchor (a visible-range one from `visibleStart`).
    static func compute(_ bars: [Bar], anchor: VWAPAnchor, utc: Bool, visibleStart: Int = 0) -> (vwap: [Double], sd: [Double]) {
        switch anchor {
        case .visible: return run(bars, from: visibleStart)
        case .date(let d):
            let i = bars.firstIndex { $0.time >= d } ?? bars.count
            return run(bars, from: i)
        case .period(let iv):
            let starts = bars.map { VolumeProfile.periodStart($0.time, iv, utc: utc) }
            return run(bars) { starts[$0] != starts[$0 - 1] }
        }
    }

    /// Lines (VWAP, then +1σ / −1σ, +2σ / −2σ, +3σ / −3σ for the bands shown) and the band fill.
    static func output(_ r: (vwap: [Double], sd: [Double]), study s: Study) -> StudyOutput {
        let o = s.vwapOptions
        var out = StudyOutput(lines: [StudyLine(name: "VWAP", values: r.vwap, colorHex: s.colorHex, width: CGFloat(max(0.5, s.p(3))))])
        for k in 0..<3 where k < o.bands.count && o.bands[k] {
            let m = s.p(k)
            let up = zip(r.vwap, r.sd).map { $0 + m * $1 }, dn = zip(r.vwap, r.sd).map { $0 - m * $1 }
            let lbl = String(format: "%g", m)
            out.lines.append(StudyLine(name: "+\(lbl)σ", values: up, colorHex: s.colorHex, style: .dashed, width: 0.8))
            out.lines.append(StudyLine(name: "−\(lbl)σ", values: dn, colorHex: s.colorHex, style: .dashed, width: 0.8))
            if o.fill && out.fills.isEmpty { out.fills.append((out.lines.count - 2, out.lines.count - 1, s.colorHex)) }
        }
        return out
    }
}
