import Foundation
import CoreGraphics
import ChartizerFFI
@testable import Chartizer

// The chart's per-frame calls the old ChartView drawing made (the core's draw list does this work now): kept here so
// RustCoreTests still checks the core's axes, pane scales and drawing outlines against the recorded Swift answers.

extension ChartAxes {
    /// The crosshair: its bar and x, whether it is over the price plot (the horizontal line), the price for its tag.
    struct Cross: Equatable {
        let index: Int
        let x: CGFloat
        let inPlot: Bool
        let price: Double?
    }

    struct Axes {
        /// Price-axis labels: the value (a price, or a percent in percent mode) and its y.
        var ticks: [(value: Double, y: CGFloat)] = []
        var labels: [TimeLabel] = []
        var cross: Cross?
        /// The bar another chart's crosshair time falls on, when it is in view.
        var synced: Int?
    }

    private typealias Extra6 = (Double, Double, Double, Double, Double, Double)
    private typealias Cross5 = (Double, Double, Double, Double, Double)

    /// `fullHeight`: the plot with its indicator panes; `bottomZone`: the strip at the bottom of the plot with no
    /// price tag (volume bars, event bubbles). Nil when the Rust call fails.
    static func compute(bars: [Bar], view v: View, fullHeight: CGFloat, hover: CGPoint?, sync: Date?, bottomZone: CGFloat,
                        zone: TimeZone) -> Axes? {
        var flags: Int32 = 0
        if v.log { flags |= 1 }
        if v.percent { flags |= 2 }
        if v.inverted { flags |= 4 }
        var view: View11 = (Double(v.start), Double(v.end), v.lastIndexF, Double(v.perBar), v.lo, v.hi,
                    Double(v.plot.minX), Double(v.plot.minY), Double(v.plot.width), Double(v.plot.height), v.base)
        var extra: Extra6 = (Double(fullHeight), hover.map { Double($0.x) } ?? .nan, hover.map { Double($0.y) } ?? .nan,
                     sync?.timeIntervalSinceReferenceDate ?? .nan, Double(bottomZone), RustCore.refOffset)
        // Labels are at least 16 points (price) and 60 points (time) apart.
        let tickCap = max(0, Int(min(v.plot.height, 100_000) / 16)) + 2
        let labelCap = max(0, Int(min(v.plot.width, 100_000) / 60)) + 2
        var ticks = [Double](repeating: 0, count: tickCap * 2)
        var labels = [Double](repeating: 0, count: labelCap * 3)
        var cross: Cross5 = (0, 0, 0, 0, 0)
        var nt = 0, nl = 0
        let n = bars.count
        let rc: Int32 = RustCore.withBars(bars) { (b: UnsafePointer<Double>?) -> Int32 in
            withUnsafePointer(to: &view) { (vt: UnsafePointer<View11>) -> Int32 in
                withUnsafePointer(to: &extra) { (et: UnsafePointer<Extra6>) -> Int32 in
                    withUnsafeMutablePointer(to: &cross) { (ct: UnsafeMutablePointer<Cross5>) -> Int32 in
                        let vp = UnsafeRawPointer(vt), ep = UnsafeRawPointer(et), cp = UnsafeMutableRawPointer(ct)
                        return ticks.withUnsafeMutableBufferPointer { (t: inout UnsafeMutableBufferPointer<Double>) -> Int32 in
                            labels.withUnsafeMutableBufferPointer { (l: inout UnsafeMutableBufferPointer<Double>) -> Int32 in
                                cz_chart_axes(b, n, vp.assumingMemoryBound(to: Double.self), flags, ep.assumingMemoryBound(to: Double.self),
                                              zone.identifier, t.baseAddress, tickCap, &nt, l.baseAddress, labelCap, &nl,
                                              cp.assumingMemoryBound(to: Double.self))
                            }
                        }
                    }
                }
            }
        }
        guard rc == 1 else { return nil }
        var out = Axes()
        out.ticks.reserveCapacity(nt)
        for k in 0..<nt { out.ticks.append((ticks[k * 2], CGFloat(ticks[k * 2 + 1]))) }
        out.labels.reserveCapacity(nl)
        for k in 0..<nl { out.labels.append(TimeLabel(index: Int(labels[k * 3]), level: Int(labels[k * 3 + 1]), x: CGFloat(labels[k * 3 + 2]))) }
        if cross.0 >= 0 {
            out.cross = Cross(index: Int(cross.0), x: CGFloat(cross.1), inPlot: cross.2 != 0, price: cross.3.isNaN ? nil : cross.3)
        }
        out.synced = cross.4 >= 0 ? Int(cross.4) : nil
        return out
    }

}

extension ChartDrawings {
    /// A drawing's outline: a rectangle (the area tools) or line segments (each its own subpath).
    enum Shape: Equatable {
        case rect(CGRect)
        case lines([CGPoint])   // pairs: start, end
    }


    /// A drawing's outline from its points on screen (`c`: the channel's width point or a position's stop).
    static func outline(_ tool: DrawingTool, a: CGPoint, b: CGPoint, c: CGPoint?, plot: CGRect) -> Shape {
        let (rc, o) = call(3, [], shapeArgs(tool, a, b, c, plot))
        guard rc == 1 else { return .lines([]) }
        if o[0] == 1 { return .rect(CGRect(x: o[1], y: o[2], width: o[3], height: o[4])) }
        var pts: [CGPoint] = []
        for k in 0..<Int(o[1]) {
            pts.append(CGPoint(x: o[2 + k * 4], y: o[3 + k * 4]))
            pts.append(CGPoint(x: o[4 + k * 4], y: o[5 + k * 4]))
        }
        return .lines(pts)
    }

}

extension ChartPanes {
    /// A pane's value scale and where its labels go.
    struct Scale {
        let lo: Double, hi: Double
        /// The last-value tag's y (nil: no value to tag).
        let tagY: CGFloat?
        /// The axis labels' values (guide levels, or near the scale's ends) clear of the pane's edges.
        let marks: [Double]
        let rect: CGRect
        func y(_ v: Double) -> CGFloat {
            let top = rect.minY + 6, bot = rect.maxY - 4
            return bot - CGFloat((v - lo) / (hi - lo)) * (bot - top)
        }
    }

    /// The scale of a study's pane `rect` over bars start..<end (nil: nothing in view): its fixed range, or fitted to its
    /// shown lines; stretched by `stretch`. `last`: the tagged line's last value.
    static func scale(_ out: StudyOutput, start: Int, end: Int, stretch: Double, rect: CGRect, last: Double?) -> Scale? {
        let lines = out.lines, n = lines.count, levels = out.levels
        let nres = 4 + max(levels.count, 2)
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: n + 1) { (ib: UnsafeMutableBufferPointer<Int>) -> Scale? in
          withUnsafeTemporaryAllocation(of: Int32.self, capacity: n + 1) { (fb: UnsafeMutableBufferPointer<Int32>) -> Scale? in
            withUnsafeTemporaryAllocation(of: Double.self, capacity: 6 + nres) { (db: UnsafeMutableBufferPointer<Double>) -> Scale? in
                withUnsafeTemporaryAllocation(of: UnsafePointer<Double>?.self, capacity: n + 1) { (pb: UnsafeMutableBufferPointer<UnsafePointer<Double>?>) -> Scale? in
                    let lens = ib.baseAddress!, flags = fb.baseAddress!
                    let d = db.baseAddress!, res = d + 6
                    for (k, l) in lines.enumerated() {
                        lens[k] = l.values.count
                        flags[k] = (l.hidden ? 1 : 0) | (l.style == .histogram ? 2 : 0)
                    }
                    d[0] = out.range?.0 ?? .nan; d[1] = out.range?.1 ?? .nan
                    d[2] = Double(rect.minX); d[3] = Double(rect.minY); d[4] = Double(rect.width); d[5] = Double(rect.height)
                    let rc: Int32 = withStorage(lines, 0, pb.baseAddress!) { () -> Int32 in
                        levels.withUnsafeBufferPointer { (lv: UnsafeBufferPointer<Double>) -> Int32 in
                            cz_pane_scale(pb.baseAddress, lens, flags, n, max(start, 0), max(end, 0), d, lv.baseAddress, levels.count, stretch, d + 2,
                                          last ?? .nan, res)
                        }
                    }
                    guard rc == 1 else { return nil }
                    let m = Int(res[3])
                    return Scale(lo: res[0], hi: res[1], tagY: res[2].isNaN ? nil : CGFloat(res[2]),
                                 marks: (0..<m).map { (k: Int) -> Double in res[4 + k] }, rect: rect)
                }
            }
          }
        }
    }

    /// Puts each line's storage, as is, in `ptrs` for the length of `body`.
    private static func withStorage(_ lines: [StudyLine], _ k: Int, _ ptrs: UnsafeMutablePointer<UnsafePointer<Double>?>, _ body: () -> Int32) -> Int32 {
        guard k < lines.count else { return body() }
        return lines[k].values.withUnsafeBufferPointer { (p: UnsafeBufferPointer<Double>) -> Int32 in
            ptrs[k] = p.baseAddress
            return withStorage(lines, k + 1, ptrs, body)
        }
    }
}

extension ChartSeries {
    /// The bar each event marks (the last bar at or before it; events before the first bar or after `now` have none),
    /// one per kind per bar (the latest).
    static func eventIndex(_ events: [ChartEvent], bars: [Bar], now: Date) -> [Int: [ChartEvent]] {
        guard !bars.isEmpty, !events.isEmpty else { return [:] }
        var ev: [Double] = []
        ev.reserveCapacity(events.count * 4)
        for e in events {
            ev += [e.kind == .dividend ? 0 : 1, e.time.timeIntervalSinceReferenceDate, e.value ?? .nan, e.estimate ?? .nan]
        }
        var out = [Double](repeating: 0, count: 2 * events.count)
        var count = 0
        let rc: Int32 = RustCore.withBars(bars) { (b: UnsafePointer<Double>?) -> Int32 in
            ev.withUnsafeBufferPointer { (e: UnsafeBufferPointer<Double>) -> Int32 in
                out.withUnsafeMutableBufferPointer { (o: inout UnsafeMutableBufferPointer<Double>) -> Int32 in
                    cz_event_index(b, bars.count, e.baseAddress, events.count, now.timeIntervalSinceReferenceDate, o.baseAddress, &count)
                }
            }
        }
        guard rc == 1 else { return [:] }
        var idx: [Int: [ChartEvent]] = [:]
        for p in 0..<count { idx[Int(out[p * 2]), default: []].append(events[Int(out[p * 2 + 1])]) }
        return idx
    }
}

extension ChartViewport {
    /// Sideways scroll of `dx` points (the app scrolls through the session's `cz_view`).
    static func scrollPan(_ offset: Double, dx: Double, plotWidth: CGFloat, count: Double, n: Int) -> Double {
        one(3, 5, offset, dx, Double(plotWidth), count, Double(n)) ?? offset
    }
}
