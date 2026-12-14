import Foundation
import CoreGraphics
import ChartizerFFI

/// Compare lines and event markers on the chart's bars (ChartView): a compare series lined up with the main bars, a
/// compare line's scaling in a frame (its percent-mode base, its last-value tag), and which bar each event marks. The
/// rules are the Rust core's (core/chartizer-core/src/chart.rs, events.rs, which the other platforms use too), called
/// directly (`cz_compare_align`, `cz_compare_scaling`, `cz_event_index`).
enum ChartSeries {
    /// The last close of `other` at or before each of `bars` (12 hours of slack on daily bars), NaN before its first.
    static func align(_ other: [Bar], to bars: [Bar], intraday: Bool) -> [Double] {
        var out = [Double](repeating: .nan, count: bars.count)
        let rc: Int32 = RustCore.withBars(bars) { (b: UnsafePointer<Double>?) -> Int32 in
            RustCore.withBars(other) { (o: UnsafePointer<Double>?) -> Int32 in
                out.withUnsafeMutableBufferPointer { (p: inout UnsafeMutableBufferPointer<Double>) -> Int32 in
                    cz_compare_align(b, bars.count, o, other.count, intraday ? 1 : 0, p.baseAddress)
                }
            }
        }
        return rc == 1 ? out : [Double](repeating: .nan, count: bars.count)
    }

    /// A compare line in a frame: its first value in view (percent mode's base), and its last-value tag (y and the value
    /// shown: the value, or in percent mode the percent from its base) when inside the plot.
    struct Scaling {
        let base: Double?
        let tag: (y: CGFloat, value: Double)?
    }

    static func scaling(_ lines: [[Double]], view v: ChartAxes.View) -> [Scaling] {
        guard !lines.isEmpty else { return [] }
        var flags: Int32 = 0
        if v.log { flags |= 1 }
        if v.percent { flags |= 2 }
        if v.inverted { flags |= 4 }
        let view: [Double] = [Double(v.start), Double(v.end), v.lastIndexF, Double(v.perBar), v.lo, v.hi,
                              Double(v.plot.minX), Double(v.plot.minY), Double(v.plot.width), Double(v.plot.height), v.base]
        // One call per line: its storage crosses as is (no copy into one buffer).
        return lines.map { (l: [Double]) -> Scaling in
            var out: [Double] = [.nan, .nan, .nan]
            var len = l.count
            let rc: Int32 = view.withUnsafeBufferPointer { (vp: UnsafeBufferPointer<Double>) -> Int32 in
                l.withUnsafeBufferPointer { (c: UnsafeBufferPointer<Double>) -> Int32 in
                    out.withUnsafeMutableBufferPointer { (o: inout UnsafeMutableBufferPointer<Double>) -> Int32 in
                        cz_compare_scaling(vp.baseAddress, flags, c.baseAddress, &len, 1, o.baseAddress)
                    }
                }
            }
            guard rc == 1 else { return Scaling(base: nil, tag: nil) }
            return Scaling(base: out[0].isNaN ? nil : out[0], tag: out[1].isNaN ? nil : (CGFloat(out[1]), out[2]))
        }
    }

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
