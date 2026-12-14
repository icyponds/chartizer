import Foundation
import CoreGraphics
import ChartizerFFI

/// Indicator panes around the price chart (ChartView): their heights, where each sits, the price chart between them,
/// which pane a point is in, and a pane's value scale. The rules are the Rust core's (core/chartizer-core/src/panes.rs,
/// which the other platforms' chart uses too), called directly (`cz_panes`, `cz_pane_scale`); Swift draws.
enum ChartPanes {
    struct Layout {
        /// The price chart.
        let plot: CGRect
        /// The panes' heights and top edges, top to bottom.
        let heights: [CGFloat]
        let tops: [CGFloat]
        func rect(_ k: Int) -> CGRect { CGRect(x: plot.minX, y: tops[k], width: plot.width, height: heights[k]) }
    }

    /// The layout of a chart `size` (time axis included) with panes of their own heights (`nil`: the default), the first
    /// `above` above the price chart.
    static func layout(size: CGSize, timeAxis: CGFloat, axisWidth: CGFloat, sizes: [Double?], above: Int) -> Layout {
        let n = sizes.count, na = 5 + n, nout = 4 + 2 * n
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: na + nout) { (buf: UnsafeMutableBufferPointer<Double>) -> Layout in
            let a = buf.baseAddress!, out = a + na
            a[0] = Double(size.width); a[1] = Double(size.height); a[2] = Double(timeAxis); a[3] = Double(axisWidth); a[4] = Double(above)
            for k in 0..<n { a[5 + k] = sizes[k] ?? .nan }
            guard cz_panes(1, a, na, out, nout) == 1 else {
                let plot = CGRect(x: 0, y: 0, width: max(size.width - axisWidth, 10), height: max(size.height - timeAxis, 10))
                return Layout(plot: plot, heights: [], tops: [])
            }
            let plot = CGRect(x: out[0], y: out[1], width: out[2], height: out[3])
            let tops = (0..<n).map { (k: Int) -> CGFloat in CGFloat(out[4 + k]) }
            let hs = (0..<n).map { (k: Int) -> CGFloat in CGFloat(out[4 + n + k]) }
            return Layout(plot: plot, heights: hs, tops: tops)
        }
    }

    /// Pane `k`'s top edge.
    static func top(_ k: Int, plot: CGRect, heights: [CGFloat], above: Int) -> CGFloat {
        call(4, plot, heights, above: above, Double(k), nil).map { CGFloat($0) } ?? plot.maxY
    }

    /// One `cz_panes` call on a stack buffer: the plot, `above`, one or two numbers, the heights; its one answer.
    private static func call(_ op: Int32, _ plot: CGRect, _ heights: [CGFloat], above: Int, _ x: Double, _ y: Double?) -> Double? {
        let head = y == nil ? 6 : 7, na = head + heights.count
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: na + 1) { (buf: UnsafeMutableBufferPointer<Double>) -> Double? in
            let a = buf.baseAddress!
            a[0] = Double(plot.minX); a[1] = Double(plot.minY); a[2] = Double(plot.width); a[3] = Double(plot.height); a[4] = Double(above); a[5] = x
            if let y { a[6] = y }
            for (k, h) in heights.enumerated() { a[head + k] = Double(h) }
            return cz_panes(op, a, na, a + na, 1) == 1 ? a[na] : nil
        }
    }

    private static func pick(_ op: Int32, _ plot: CGRect, _ heights: [CGFloat], above: Int, _ x: Double, _ y: Double?) -> Int? {
        guard let k = call(op, plot, heights, above: above, x, y), k >= 0 else { return nil }
        return Int(k)
    }

    /// The pane at a height outside the price chart (its top edge in, its bottom edge out).
    static func pane(atY y: CGFloat, plot: CGRect, heights: [CGFloat], above: Int) -> Int? {
        pick(2, plot, heights, above: above, Double(y), nil)
    }

    /// The pane under a point outside the price chart.
    static func pane(at p: CGPoint, plot: CGRect, heights: [CGFloat], above: Int) -> Int? {
        pick(3, plot, heights, above: above, Double(p.x), Double(p.y))
    }
}
