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
        var a: [Double] = [Double(size.width), Double(size.height), Double(timeAxis), Double(axisWidth), Double(above)]
        a += sizes.map { (s: Double?) -> Double in s ?? .nan }
        let n = sizes.count
        var out = [Double](repeating: 0, count: 4 + 2 * n)
        let rc: Int32 = a.withUnsafeBufferPointer { (p: UnsafeBufferPointer<Double>) -> Int32 in
            out.withUnsafeMutableBufferPointer { (o: inout UnsafeMutableBufferPointer<Double>) -> Int32 in
                cz_panes(1, p.baseAddress, a.count, o.baseAddress, o.count)
            }
        }
        guard rc == 1 else {
            let plot = CGRect(x: 0, y: 0, width: max(size.width - axisWidth, 10), height: max(size.height - timeAxis, 10))
            return Layout(plot: plot, heights: [], tops: [])
        }
        let plot = CGRect(x: out[0], y: out[1], width: out[2], height: out[3])
        let tops = (0..<n).map { (k: Int) -> CGFloat in CGFloat(out[4 + k]) }
        let hs = (0..<n).map { (k: Int) -> CGFloat in CGFloat(out[4 + n + k]) }
        return Layout(plot: plot, heights: hs, tops: tops)
    }

    private static func pick(_ op: Int32, _ plot: CGRect, _ heights: [CGFloat], above: Int, _ point: [Double]) -> Int? {
        var a: [Double] = [Double(plot.minX), Double(plot.minY), Double(plot.width), Double(plot.height), Double(above)] + point
        a += heights.map { (h: CGFloat) -> Double in Double(h) }
        var k = -1.0
        let rc: Int32 = a.withUnsafeBufferPointer { (p: UnsafeBufferPointer<Double>) -> Int32 in cz_panes(op, p.baseAddress, a.count, &k, 1) }
        return rc == 1 && k >= 0 ? Int(k) : nil
    }

    /// Pane `k`'s top edge.
    static func top(_ k: Int, plot: CGRect, heights: [CGFloat], above: Int) -> CGFloat {
        var a: [Double] = [Double(plot.minX), Double(plot.minY), Double(plot.width), Double(plot.height), Double(above), Double(k)]
        a += heights.map { (h: CGFloat) -> Double in Double(h) }
        var t = 0.0
        let rc: Int32 = a.withUnsafeBufferPointer { (p: UnsafeBufferPointer<Double>) -> Int32 in cz_panes(4, p.baseAddress, a.count, &t, 1) }
        return rc == 1 ? CGFloat(t) : plot.maxY
    }

    /// The pane at a height outside the price chart (its top edge in, its bottom edge out).
    static func pane(atY y: CGFloat, plot: CGRect, heights: [CGFloat], above: Int) -> Int? {
        pick(2, plot, heights, above: above, [Double(y)])
    }

    /// The pane under a point outside the price chart.
    static func pane(at p: CGPoint, plot: CGRect, heights: [CGFloat], above: Int) -> Int? {
        pick(3, plot, heights, above: above, [Double(p.x), Double(p.y)])
    }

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
        let lines = out.lines
        let lens: [Int] = lines.map { (l: StudyLine) -> Int in l.values.count }
        let flags: [Int32] = lines.map { (l: StudyLine) -> Int32 in (l.hidden ? 1 : 0) | (l.style == .histogram ? 2 : 0) }
        let range: [Double] = out.range.map { [$0.0, $0.1] } ?? [.nan, .nan]
        let levels = out.levels
        let r: [Double] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
        var res = [Double](repeating: .nan, count: 4 + max(levels.count, 2))
        let rc: Int32 = withStorage(lines[...], []) { (ptrs: [UnsafePointer<Double>?]) -> Int32 in
            ptrs.withUnsafeBufferPointer { (pp: UnsafeBufferPointer<UnsafePointer<Double>?>) -> Int32 in
                cz_pane_scale(pp.baseAddress, lens, flags, lines.count, max(start, 0), max(end, 0), range, levels, levels.count, stretch, r,
                              last ?? .nan, &res)
            }
        }
        guard rc == 1 else { return nil }
        let n = Int(res[3])
        return Scale(lo: res[0], hi: res[1], tagY: res[2].isNaN ? nil : CGFloat(res[2]), marks: Array(res[4..<4 + n]), rect: rect)
    }

    /// The lines' storage, as is, for the length of `body`.
    private static func withStorage(_ lines: ArraySlice<StudyLine>, _ acc: [UnsafePointer<Double>?], _ body: ([UnsafePointer<Double>?]) -> Int32) -> Int32 {
        guard let first = lines.first else { return body(acc) }
        return first.values.withUnsafeBufferPointer { (p: UnsafeBufferPointer<Double>) -> Int32 in
            withStorage(lines.dropFirst(), acc + [p.baseAddress], body)
        }
    }
}
