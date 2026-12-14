import Foundation
import CoreGraphics

/// The chart's viewport (ChartView): which bars are in view and their price range, and how zoom, pan and price-axis
/// gestures change them. The rules are the Rust core's (core/chartizer-core/src/viewport.rs, which the other
/// platforms' charts use too), called directly (`cz_chart_frame`, `cz_viewport`): these are wrappers.
enum ChartViewport {
    typealias Range = (lo: Double, hi: Double)

    /// The bars in view [start, end), the fractional index at the right edge, points a bar, the price range in scale
    /// units, percent mode's base price, and the auto-fitted range (whether or not auto is on).
    struct Fit {
        let start: Int, end: Int
        let lastIndexF: Double
        let perBar: CGFloat
        let lo: Double, hi: Double
        let base: Double
        let auto: Range
    }

    /// `count` bars across `plot`, `offset` bars off the right edge. The range fits the visible lows and highs and the
    /// visible compare lines (in percent mode each from its own first value), padded 8 %, with a fifth below for the
    /// volume when there is any; with auto off, the hand-set range, else the saved scale.
    static func fit(bars: [Bar], compares: [[Double]], offset: Double, count: Double, plot: CGRect, options: ChartOptions,
                    showVolume: Bool, manual: Range?, scale: PriceScale?) -> Fit? {
        RustCore.viewportFit(bars: bars, compares: compares, offset: offset, count: count, plot: plot, options: options,
                             showVolume: showVolume, manual: manual, scale: scale) ?? nil
    }

    private static func one(_ op: Int32, _ na: Int, _ a0: Double, _ a1: Double, _ a2: Double, _ a3: Double = 0, _ a4: Double = 0) -> Double? {
        (RustCore.viewport2(op, a0, a1, a2, a3, a4, count: na) ?? nil)?.0
    }

    private static func two(_ op: Int32, _ na: Int, _ a0: Double, _ a1: Double, _ a2: Double, _ a3: Double = 0, _ a4: Double = 0) -> Range? {
        guard let v = RustCore.viewport2(op, a0, a1, a2, a3, a4, count: na) ?? nil else { return nil }
        return (v.0, v.1)
    }

    /// Candles between about 60 px wide (zoomed in) and 1 px (zoomed out), whatever the length of the history.
    static func clampCount(_ c: Double, plotWidth: CGFloat, n: Int) -> Double { one(1, 3, c, Double(plotWidth), Double(n)) ?? c }

    static func clampOffset(_ o: Double, count: Double, n: Int) -> Double { one(2, 3, o, count, Double(n)) ?? o }

    /// Sideways scroll of `dx` points.
    static func scrollPan(_ offset: Double, dx: Double, plotWidth: CGFloat, count: Double, n: Int) -> Double {
        one(3, 5, offset, dx, Double(plotWidth), count, Double(n)) ?? offset
    }

    /// A drag of `tx` points from where it started.
    static func dragPan(_ start: Double, tx: Double, perBar: CGFloat, count: Double, n: Int) -> Double {
        one(4, 5, start, tx, Double(perBar), count, Double(n)) ?? start
    }

    /// Wheel / trackpad: dy > 0 zooms in.
    static func scrollZoom(_ count: Double, dy: Double, precise: Bool, plotWidth: CGFloat, n: Int) -> Double {
        one(5, 5, count, dy, precise ? 1 : 0, Double(plotWidth), Double(n)) ?? count
    }

    static func pinchZoom(_ start: Double, magnification: Double, plotWidth: CGFloat, n: Int) -> Double {
        one(6, 4, start, magnification, Double(plotWidth), Double(n)) ?? start
    }

    /// A zoom set from outside: the count and the offset (room past the last bar shrinks with the zoom); nil when the
    /// count hardly changes.
    static func applyZoom(_ target: Double, count: Double, offset: Double, plotWidth: CGFloat, n: Int) -> (count: Double, offset: Double)? {
        two(7, 5, target, count, offset, Double(plotWidth), Double(n)).map { ($0.lo, $0.hi) }
    }

    /// Dragging the price axis stretches (down) or squeezes (up) the range around its middle.
    static func axisStretch(_ r: Range, ty: Double) -> Range { two(8, 3, r.lo, r.hi, ty) ?? r }

    static func pinchPrice(_ r: Range, magnification: Double) -> Range { two(9, 3, r.lo, r.hi, magnification) ?? r }

    /// A vertical drag moves the range with the pointer.
    static func dragPrice(_ r: Range, ty: Double, plotHeight: CGFloat, inverted: Bool) -> Range {
        two(10, 5, r.lo, r.hi, ty, Double(plotHeight), inverted ? 1 : 0) ?? r
    }

    /// A fixed range as a stretch and shift of the auto-fitted one.
    static func priceScale(manual m: Range, auto a: Range) -> PriceScale? {
        two(11, 4, m.lo, m.hi, a.lo, a.hi).map { PriceScale(stretch: $0.lo, shift: $0.hi) }
    }

    /// A saved scale on an auto-fitted range.
    static func apply(_ s: PriceScale, to a: Range) -> Range { two(12, 4, s.stretch, s.shift, a.lo, a.hi) ?? a }
}
