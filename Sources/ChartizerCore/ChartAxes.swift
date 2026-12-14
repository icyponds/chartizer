import Foundation
import CoreGraphics
import ChartizerFFI

/// The chart's axes and crosshair (ChartView): which prices get a price-axis label, which bars a time-axis label and
/// at what level, the bar under the crosshair and whether it shows a price tag, and the bar another grid chart's
/// crosshair time falls on. The rules are the Rust core's (core/chartizer-core/src/axis.rs, which the other
/// platforms' charts use too), called directly once a frame (`cz_chart_axes`); ChartView formats and draws the texts.
enum ChartAxes {
    /// The frame's mapping (ChartView.Frame).
    struct View {
        let start: Int, end: Int
        let lastIndexF: Double
        let perBar: CGFloat
        let lo: Double, hi: Double
        let plot: CGRect
        let base: Double
        let log: Bool, percent: Bool, inverted: Bool
    }

    /// A time-axis label: the bar, its level (4 year, 3 month, 2 day, 1 hour, 0 minute) and its x.
    struct TimeLabel: Equatable {
        let index: Int, level: Int
        let x: CGFloat
    }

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

    private typealias View11 = (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)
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
