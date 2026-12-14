import Foundation
import SwiftUI
import ChartizerFFI

/// The chart on a core session (step 7 of docs/port-plan.md): ChartView mirrors what it shows into a Rust `Session`
/// (core/chartizer-core/src/session_mirror.rs) and paints that session's draw list with `DrawListPainter`.
/// `CHARTIZER_DRAWLIST=1` paints the core's list instead of ChartView's own drawing (chart-compare compares the two).
final class CoreChart {
    static let enabled = ProcessInfo.processInfo.environment["CHARTIZER_DRAWLIST"] == "1"

    private let h: OpaquePointer?
    /// What was last mirrored, to mirror only what changed.
    private var barsKey: BarsKey?
    private var compareKeys: [String: BarsKey] = [:]
    private var stateText = ""

    private struct BarsKey: Equatable {
        let count: Int, first: Double, last: Double, close: Double, high: Double, low: Double, volume: Double
        init(_ b: [Bar]) {
            count = b.count
            first = b.first?.time.timeIntervalSinceReferenceDate ?? 0
            last = b.last?.time.timeIntervalSinceReferenceDate ?? 0
            close = b.last?.close ?? 0; high = b.last?.high ?? 0; low = b.last?.low ?? 0; volume = b.last?.volume ?? 0
        }
    }

    init(dark: Bool) { h = cz_chart_new(dark ? 1 : 0) }
    deinit { cz_chart_free(h) }

    private var handle: OpaquePointer? { h }

    /// The chart's input, mirrored when it changed: bars, compare bars, and the rest as the Mac's JSON shapes.
    struct Input {
        var symbol: String
        var interval: Interval
        var bars: [Bar]
        var compares: [CompareSeries]
        var averages: [MovingAverage]
        var studies: [Study]
        var drawings: [Drawing]
        var options: ChartOptions
        var style: ChartStyle
        var theme: ChartTheme
        var layers: [String]
        var hidden: Set<String>
        var events: [ChartEvent]
        var nextEarnings: Date?
    }

    func mirror(_ i: Input) {
        let text = Self.stateText(i)
        var changed = text != stateText
        stateText = text
        let bk = BarsKey(i.bars)
        if bk != barsKey {
            barsKey = bk
            changed = true
            RustCore.withBars(i.bars) { (p: UnsafePointer<Double>?) -> Void in _ = cz_mirror_bars(handle, p, i.bars.count, nil) }
        }
        for c in i.compares where compareKeys[c.symbol] != BarsKey(c.bars) {
            compareKeys[c.symbol] = BarsKey(c.bars)
            changed = true
            RustCore.withBars(c.bars) { (p: UnsafePointer<Double>?) -> Void in _ = c.symbol.withCString { (s: UnsafePointer<CChar>) -> Int32 in cz_mirror_bars(handle, p, c.bars.count, s) } }
        }
        // The session recomputes on a state call (new bars included).
        if changed { _ = text.withCString { (p: UnsafePointer<CChar>) -> Int32 in cz_mirror_state(handle, p) } }
    }

    private static func json<T: Encodable>(_ v: T) -> String {
        (try? JSONEncoder().encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    private static func stateText(_ i: Input) -> String {
        let o = i.options
        let events = i.events.map { (e: ChartEvent) -> String in
            "[\"\(e.kind == .dividend ? "dividend" : "earnings")\",\(e.time.timeIntervalSince1970),\(e.value.map { "\($0)" } ?? "null"),\(e.estimate.map { "\($0)" } ?? "null")]"
        }
        let settings = "{\"studies\":\(json(i.studies)),\"movingAverages\":\(json(i.averages)),\"drawings\":\(json(i.drawings)),"
            + "\"compareSymbols\":\(json(i.compares.map(\.symbol))),\"logScale\":\(o.log),\"percentScale\":\(o.percent),"
            + "\"inverted\":\(o.inverted),\"autoScale\":\(o.autoScale)}"
        var s = "{\"symbol\":\(json(i.symbol)),\"interval\":\(json(i.interval.rawValue)),\"prefs\":\(LocalPrefs.shared.fileText() ?? "{}"),"
        s += "\"settings\":\(settings),\"theme\":\(json(i.theme)),\"style\":\(json(i.style)),\"layers\":\(json(i.layers)),"
        s += "\"hidden\":\(json(i.hidden.sorted())),\"events\":[\(events.joined(separator: ","))],"
        s += "\"nextEarnings\":\(i.nextEarnings.map { "\($0.timeIntervalSince1970)" } ?? "null")}"
        return s
    }

    /// The view for the next render: size, right offset, bars across, hand-set range, crosshair, synced time.
    func view(size: CGSize, rightOffset: Double, visibleCount: Double, manual: (lo: Double, hi: Double)?, hover: CGPoint?, sync: Date?) {
        withUnsafeTemporaryAllocation(of: Double.self, capacity: 9) { (b: UnsafeMutableBufferPointer<Double>) -> Void in
            let p = b.baseAddress!
            p[0] = Double(size.width); p[1] = Double(size.height); p[2] = rightOffset; p[3] = visibleCount
            p[4] = manual?.lo ?? .nan; p[5] = manual?.hi ?? .nan
            p[6] = hover.map { Double($0.x) } ?? .nan; p[7] = hover.map { Double($0.y) } ?? .nan
            p[8] = sync?.timeIntervalSince1970 ?? .nan
            _ = cz_mirror_view(handle, p)
        }
    }

    /// Paints the session's draw list.
    func paint(_ ctx: GraphicsContext) {
        guard let d = cz_mirror_render(handle) else { return }
        defer { cz_drawlist_free(d) }
        var nn = 0, nt = 0
        guard let nums = cz_drawlist_nums(d, &nn) else { return }
        let text = cz_drawlist_text(d, &nt)
        DrawListPainter.paint(ctx, UnsafeBufferPointer(start: nums, count: nn), UnsafeBufferPointer(start: text, count: nt))
    }
}

/// Paints a core draw list (swift_chart.rs `encode`) with the primitives ChartView used.
enum DrawListPainter {
    static func paint(_ base: GraphicsContext, _ n: UnsafeBufferPointer<Double>, _ text: UnsafeBufferPointer<UInt8>) {
        var stack: [GraphicsContext] = [base]
        var i = 0
        func next() -> Double { let v = n[i]; i += 1; return v }
        func color() -> Color {
            let r = next(), g = next(), b = next(), a = next()
            return Color(red: r, green: g, blue: b).opacity(a)
        }
        func path() -> Path {
            var p = Path()
            let count = Int(next())
            for _ in 0..<count {
                switch Int(next()) {
                case 1: p.move(to: CGPoint(x: next(), y: next()))
                case 2: p.addLine(to: CGPoint(x: next(), y: next()))
                case 3: p.addRect(CGRect(x: next(), y: next(), width: next(), height: next()))
                case 4: p.addEllipse(in: CGRect(x: next(), y: next(), width: next(), height: next()))
                default: p.closeSubpath()
                }
            }
            return p
        }
        while i < n.count {
            let ctx = stack[stack.count - 1]
            switch Int(next()) {
            case 1:
                let c = color()
                ctx.fill(path(), with: .color(c))
            case 2:
                let c = color(), w = next(), nd = Int(next())
                var dash: [CGFloat] = []
                for _ in 0..<nd { dash.append(CGFloat(next())) }
                ctx.stroke(path(), with: .color(c), style: StrokeStyle(lineWidth: w, dash: dash))
            case 3:
                let top = color(), bottom = color(), y0 = next(), y1 = next()
                ctx.fill(path(), with: .linearGradient(Gradient(colors: [top, bottom]), startPoint: CGPoint(x: 0, y: y0), endPoint: CGPoint(x: 0, y: y1)))
            case 4:
                let c = color(), x = next(), y = next(), anchor = next(), size = next(), bold = next() != 0, mono = next() != 0
                let start = Int(next()), len = Int(next())
                let s = String(decoding: UnsafeBufferPointer(rebasing: text[start..<start + len]), as: UTF8.self)
                let font: Font = mono ? .system(size: size, weight: bold ? .semibold : .regular, design: .monospaced)
                    : .system(size: size, weight: bold ? .semibold : .regular).monospacedDigit()
                ctx.draw(Text(s).font(font).foregroundColor(c), at: CGPoint(x: x, y: y), anchor: anchor == 0 ? .leading : .center)
            case 5:
                var c = ctx
                c.clip(to: Path(CGRect(x: next(), y: next(), width: next(), height: next())))
                stack.append(c)
            case 6:
                if stack.count > 1 { stack.removeLast() }
            default:
                return
            }
        }
    }
}
