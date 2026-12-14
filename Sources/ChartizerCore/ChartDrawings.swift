import Foundation
import CoreGraphics
import ChartizerFFI

/// Drawings' geometry and edits (ChartView): bar index ↔ time (past either end by the bar spacing), a drawing's
/// outline on screen, whether a click hits it, which handle a drag starts on, and the points after a handle or body
/// drag. The rules are the Rust core's (core/chartizer-core/src/drawings.rs, which the other platforms use too),
/// called directly (`cz_drawing`); ChartView draws.
enum ChartDrawings {
    /// A drawing's outline: a rectangle (the area tools) or line segments (each its own subpath).
    enum Shape: Equatable {
        case rect(CGRect)
        case lines([CGPoint])   // pairs: start, end
    }

    private static func call(_ op: Int32, _ bars: [Bar], _ a: [Double]) -> (Int32, [Double]) {
        var out = [Double](repeating: .nan, count: 10)
        let n = bars.count
        let rc: Int32 = RustCore.withBars(bars) { (b: UnsafePointer<Double>?) -> Int32 in
            a.withUnsafeBufferPointer { (ap: UnsafeBufferPointer<Double>) -> Int32 in
                out.withUnsafeMutableBufferPointer { (o: inout UnsafeMutableBufferPointer<Double>) -> Int32 in
                    cz_drawing(op, b, n, ap.baseAddress, a.count, o.baseAddress)
                }
            }
        }
        return (rc, out)
    }

    /// The fractional bar index of a time (ChartView.index(of:)); 0 without bars.
    static func index(of t: Date, bars: [Bar]) -> Double {
        guard !bars.isEmpty else { return 0 }
        var x = 0.0
        var arg = t.timeIntervalSinceReferenceDate
        let rc: Int32 = RustCore.withBars(bars) { (b: UnsafePointer<Double>?) -> Int32 in cz_drawing(1, b, bars.count, &arg, 1, &x) }
        return rc == 1 ? x : 0
    }

    /// The time at a fractional bar index; now without bars.
    static func time(atIndex i: Double, bars: [Bar]) -> Date {
        guard !bars.isEmpty else { return Date() }
        var t = 0.0
        var arg = i
        let rc: Int32 = RustCore.withBars(bars) { (b: UnsafePointer<Double>?) -> Int32 in cz_drawing(2, b, bars.count, &arg, 1, &t) }
        return rc == 1 ? Date(timeIntervalSinceReferenceDate: t) : Date()
    }

    private static func shapeArgs(_ tool: DrawingTool, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint?, _ plot: CGRect) -> [Double] {
        let k = Double(DrawingTool.allCases.firstIndex(of: tool) ?? 0)
        return [k, Double(a.x), Double(a.y), Double(b.x), Double(b.y), c == nil ? 0 : 1, Double(c?.x ?? 0), Double(c?.y ?? 0),
                Double(plot.minX), Double(plot.minY), Double(plot.width), Double(plot.height)]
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

    /// A click at `p` on the drawing: within its outline's stroke of `width` (butt ends, square corners), or inside an
    /// area tool.
    static func hit(_ tool: DrawingTool, a: CGPoint, b: CGPoint, c: CGPoint?, plot: CGRect, at p: CGPoint, width: CGFloat) -> Bool {
        let (rc, o) = call(4, [], shapeArgs(tool, a, b, c, plot) + [Double(p.x), Double(p.y), Double(width)])
        return rc == 1 && o[0] == 1
    }

    /// The first handle closer than `reach` to `p`.
    static func handle(at p: CGPoint, in handles: [CGPoint], reach: CGFloat) -> Int? {
        guard handles.count == 2 || handles.count == 3 else { return nil }
        var a: [Double] = [Double(p.x), Double(p.y), Double(reach)]
        for h in handles { a += [Double(h.x), Double(h.y)] }
        let (rc, o) = call(5, [], a)
        return rc == 1 ? Int(o[0]) : nil
    }

    /// The drawing after a drag from `start` to `now` (chart points under the pointer): handle 0, 1 or 2 moves that
    /// point, -1 (the body) moves them all by the drag's whole bars and price (without bars: unchanged).
    static func dragged(_ d: Drawing, handle which: Int, from start: ChartPoint, to now: ChartPoint, bars: [Bar]) -> Drawing {
        // A body drag needs bars to count in (a chart without bars has no frame to drag in).
        guard !bars.isEmpty || (0...2).contains(which) else { return d }
        func t(_ p: ChartPoint) -> Double { p.time.timeIntervalSinceReferenceDate }
        let a: [Double] = [Double(which), t(d.a), d.a.price, t(d.b), d.b.price, d.c == nil ? 0 : 1, d.c.map(t) ?? 0, d.c?.price ?? 0,
                           t(start), start.price, t(now), now.price]
        let (rc, o) = call(6, bars, a)
        guard rc == 1 else { return d }
        var e = d
        e.a = ChartPoint(time: Date(timeIntervalSinceReferenceDate: o[0]), price: o[1])
        e.b = ChartPoint(time: Date(timeIntervalSinceReferenceDate: o[2]), price: o[3])
        e.c = o[4].isNaN ? nil : ChartPoint(time: Date(timeIntervalSinceReferenceDate: o[4]), price: o[5])
        return e
    }
}
