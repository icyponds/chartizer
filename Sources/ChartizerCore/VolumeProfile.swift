import Foundation

// Volume profiles: volume traded at each price over a stretch of time.
//
// Two indicators: Visible Range (one profile for the bars in view, redrawn as you scroll and zoom) and Fixed Period
// (one profile per day / week / month… on any chart timeframe: a daily profile on an hourly chart spans that day's
// hourly candles). Each bar's volume is spread evenly over its high–low range, split up / down by its candle. Profiles
// are built from finer bars than the chart when those can be loaded (Yahoo keeps 1 minute bars for a week, 5 and 15
// minute bars for 60 days, hourly bars for two years) and from the chart's own bars otherwise.

struct VPOptions: Codable, Hashable {
    /// Profile on the left of its range (else the right).
    var left = false
    /// Up and down volume in two colors.
    var split = true
    var poc = true
    /// Value area high / low lines.
    var valueArea = true
    /// Point of control lines extend right until price comes back to them.
    var extendPOC = false
    /// Outline around the profile's shape.
    var outline = false
    /// Price labels on the POC (and VAH / VAL) lines.
    var labels = true
    // Added later; optional so settings saved before them still load (nil = off).
    /// Fixed period: VAH / VAL lines extend right until price comes back to them.
    var extendVA: Bool?
    /// Fixed period: the previous period's high and low across each period, labelled on the price axis (pDH, pDL).
    var priorLevels: Bool?
    /// Fixed period: a dotted line where each period opens.
    var openLines: Bool?
    /// Fixed period: each profile's volume and high–low range under it.
    var stats: Bool?

    var extendsVA: Bool { extendVA ?? false }
    var showsPriorLevels: Bool { priorLevels ?? false }
    var showsOpenLines: Bool { openLines ?? false }
    var showsStats: Bool { stats ?? false }

    /// How the rows are drawn: filled bars, only the histogram's stepped outline, or both. nil: from `outline`
    /// (settings saved before the style existed).
    var style: VPStyle?
    /// Width of the outline, in points.
    var outlineWidth: Double?
    var drawStyle: VPStyle { style ?? (outline ? .both : .filled) }
    var lineWidth: Double { min(max(outlineWidth ?? 1, 0.5), 4) }
}

enum VPStyle: String, Codable, CaseIterable, Identifiable {
    case filled, outline, both
    var id: String { rawValue }
    var label: String {
        switch self { case .filled: "Filled"; case .outline: "Outline only"; case .both: "Outline and fill" }
    }
}

struct VPRow: Hashable { var up: Double; var down: Double; var total: Double { up + down } }

struct VPProfile: Hashable {
    let start: Date, end: Date          // [start, end)
    let lo: Double, step: Double        // row k covers lo + k·step ..< lo + (k+1)·step
    let rows: [VPRow]
    let poc: Int
    let vaLow: Int, vaHigh: Int         // value area row range (inclusive)
    var maxRow: Double { rows.map(\.total).max() ?? 0 }
    func price(row k: Double) -> Double { lo + k * step }
    var pocPrice: Double { price(row: Double(poc) + 0.5) }
    var vah: Double { price(row: Double(vaHigh + 1)) }
    var val: Double { price(row: Double(vaLow)) }
    var total: Double { rows.reduce(0) { $0 + $1.total } }
    /// The period's high and low (the profile spans exactly that range).
    var high: Double { lo + Double(rows.count) * step }
    var low: Double { lo }
}

enum VolumeProfile {
    /// "D", "W", "M", "Q", "H", "Y", or the timeframe ("4h"): pDH is the previous day's high.
    static func levelName(_ iv: Interval) -> String {
        switch iv { case .d1: "D"; case .w1: "W"; case .mo1: "M"; case .mo3: "Q"; case .mo6: "H"; case .mo12: "Y"; default: iv.rawValue }
    }

    /// One profile from the bars between `from` and `to` (nil: every bar).
    static func build(_ bars: ArraySlice<Bar>, rows n: Int, valueArea: Double, from: Date? = nil, to: Date? = nil) -> VPProfile? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.profile(bars, rows: n, valueArea: valueArea, from: from, to: to) { return r }
        #endif
        let bs = bars.filter { b in (from.map { b.time >= $0 } ?? true) && (to.map { b.time < $0 } ?? true) && b.volume > 0 }
        guard let lo = bs.map(\.low).min(), let hi = bs.map(\.high).max(), hi > lo, n > 0 else { return nil }
        let step = (hi - lo) / Double(n)
        var rows = [VPRow](repeating: VPRow(up: 0, down: 0), count: n)
        for b in bs {
            let up = b.close >= b.open
            let r0 = min(n - 1, max(0, Int((b.low - lo) / step))), r1 = min(n - 1, max(0, Int((b.high - lo) / step)))
            let span = max(b.high - b.low, step * 1e-9)
            for k in r0...r1 {
                // Share of the bar's range inside this row.
                let a = max(b.low, lo + Double(k) * step), z = min(b.high, lo + Double(k + 1) * step)
                let part = r0 == r1 ? 1 : max(0, z - a) / span
                if up { rows[k].up += b.volume * part } else { rows[k].down += b.volume * part }
            }
        }
        let poc = rows.indices.max { rows[$0].total < rows[$1].total } ?? 0
        // Value area: grow from the POC towards the heavier neighbour until it holds `valueArea` of the volume.
        let total = rows.reduce(0) { $0 + $1.total }, target = total * min(max(valueArea, 1), 100) / 100
        var a = poc, z = poc, sum = rows[poc].total
        while sum < target && (a > 0 || z < n - 1) {
            let below = a > 0 ? rows[a - 1].total : -1, above = z < n - 1 ? rows[z + 1].total : -1
            if above >= below { z += 1; sum += rows[z].total } else { a -= 1; sum += rows[a].total }
        }
        let start = bs.first!.time, end = to ?? bs.last!.time.addingTimeInterval(1)
        return VPProfile(start: from ?? start, end: end, lo: lo, step: step, rows: rows, poc: poc, vaLow: a, vaHigh: z)
    }

    /// The period a profile covers by default on a chart of `iv`: the next timeframe up.
    static func defaultPeriod(for iv: Interval) -> Interval {
        if iv.isIntraday { return .d1 }
        if iv.days != nil { return .w1 }
        if iv.weeks != nil { return .mo1 }
        if iv == .mo1 { return .mo3 }
        return .mo12
    }

    /// Timeframes a fixed profile can use.
    static let periods: [Interval] = [.m15, .m30, .h1, .h4, .d1, .w1, .mo1, .mo3, .mo6, .mo12]

    /// Start of the period holding `t`. Days start at midnight New York time (00:00 UTC for 24-hour markets),
    /// weeks on Monday, quarters in Jan / Apr / Jul / Oct.
    static func periodStart(_ t: Date, _ p: Interval, utc: Bool) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc ? TimeZone(identifier: "UTC")! : TimeZone(identifier: "America/New_York")!
        cal.firstWeekday = 2
        if let m = p.minutes {
            let day = cal.startOfDay(for: t)
            let mins = Int(t.timeIntervalSince(day) / 60)
            return day.addingTimeInterval(Double(mins / m * m) * 60)
        }
        if p.days != nil { return cal.startOfDay(for: t) }
        if let w = p.weeks {
            let s = cal.dateInterval(of: .weekOfYear, for: t)?.start ?? cal.startOfDay(for: t)
            if w == 1 { return s }
            let wk = Int(s.timeIntervalSince1970 / (7 * 86400))
            return wk % w == 0 ? s : s.addingTimeInterval(-7 * 86400)
        }
        let m = p.months ?? 1
        let c = cal.dateComponents([.year, .month], from: t)
        let month = ((c.month ?? 1) - 1) / m * m + 1
        return cal.date(from: DateComponents(year: c.year, month: month, day: 1)) ?? t
    }

    /// Approximate length of a timeframe, in minutes of trading (for picking a source resolution).
    static func span(_ p: Interval) -> Double {
        if let m = p.minutes { return Double(m) }
        if let d = p.days { return Double(d) * 390 }
        if let w = p.weeks { return Double(w) * 5 * 390 }
        return Double(p.months ?? 1) * 21 * 390
    }

    /// The resolution to load for profiles of `period` on a chart of `chart` (nil: the chart's bars are fine enough).
    /// Aims for about 25 bars per profile, finer than the chart.
    static func source(period: Interval, chart: Interval) -> Interval? {
        // A period shorter than the chart's timeframe gives one profile per chart bar.
        let want = max(span(period), span(chart)) / 25
        let ladder: [Interval] = [.m1, .m5, .m15, .h1, .d1]
        guard let pick = ladder.last(where: { span($0) <= max(want, 1) }) ?? ladder.first,
              span(pick) < span(chart) else { return nil }
        return pick
    }

    /// One profile per period across the chart's bars. `fine`: finer bars, used for every period they fully cover.
    /// A period shorter than the chart's timeframe gives one profile per chart bar.
    static func fixed(chart: [Bar], fine: [Bar]?, chartInterval: Interval, period: Interval, rows: Int, valueArea: Double,
                      utc: Bool) -> [VPProfile] {
        guard !chart.isEmpty else { return [] }
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.profiles(chart: chart, fine: fine, chartInterval: chartInterval, period: period, rows: rows,
                                                       valueArea: valueArea, utc: utc) { return r }
        #endif
        let p = span(period) < span(chartInterval) ? chartInterval : period
        let fineStart = fine?.first?.time ?? .distantFuture
        var out: [VPProfile] = []
        var i = 0
        let fineSlice = fine.map { ArraySlice($0) }
        while i < chart.count {
            let s = periodStart(chart[i].time, p, utc: utc)
            var j = i
            while j + 1 < chart.count, periodStart(chart[j + 1].time, p, utc: utc) == s { j += 1 }
            let end = j + 1 < chart.count ? chart[j + 1].time : chart[j].time.addingTimeInterval(span(chartInterval) * 60)
            var prof: VPProfile?
            if let f = fineSlice, chart[i].time >= fineStart {
                prof = build(f[lowerBound(f, chart[i].time)..<lowerBound(f, end)], rows: rows, valueArea: valueArea, from: chart[i].time, to: end)
            }
            if prof == nil && span(chartInterval) < span(p) {
                prof = build(chart[i...j], rows: rows, valueArea: valueArea, from: chart[i].time, to: end)
            }
            if let pr = prof { out.append(pr) }
            i = j + 1
        }
        return out
    }

    /// First index with time ≥ t.
    static func lowerBound(_ b: ArraySlice<Bar>, _ t: Date) -> Int {
        var lo = b.startIndex, hi = b.endIndex
        while lo < hi { let m = (lo + hi) / 2; if b[m].time < t { lo = m + 1 } else { hi = m } }
        return lo
    }
}
