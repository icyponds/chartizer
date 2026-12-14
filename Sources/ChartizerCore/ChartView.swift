import SwiftUI

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        let v = UInt64(s, radix: 16) ?? 0x888888
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// Every color comes from the chart theme (Theme.swift): chrome from its tokens, data colors through `tc`, which maps
// Paper's palette to the theme's and leaves the user's own colors alone.
private var T: ChartTheme { ThemeState.shared.current }
private func tc(_ hex: String) -> Color { T.color(hex) }
/// Legend change text (+1.2% / −0.8%).
private var upColor: Color { Color(hex: T.changeUp) }
private var downColor: Color { tc(T.changeDown) }
private var ink: Color { tc(T.line) }
private var paper: Color { T.bg }
private var toolBlue: Color { tc(Palette.blue) }
let compareColors = [Palette.orange, Palette.violet, Palette.cyan, Palette.rose, Palette.aqua, Palette.brown]

struct CompareSeries: Equatable {
    let symbol: String
    let bars: [Bar]
    let colorHex: String
    static func == (a: Self, b: Self) -> Bool {
        a.symbol == b.symbol && a.bars.count == b.bars.count && a.bars.last?.close == b.bars.last?.close
    }
}

struct ChartOptions: Equatable {
    var log = false
    var inverted = false
    var percent = false
    var locked = false
    var autoScale = true
}

/// Values the AppKit scroll monitor reads; it outlives any single view value.
/// Another symbol or timeframe (or a scale set by an agent / undo): the fixed range is rebuilt from the saved
/// stretch, not kept in old prices.
private struct DropRange: ViewModifier {
    let keys: [String]
    @Binding var range: (lo: Double, hi: Double)?
    func body(content: Content) -> some View { content.onChange(of: keys) { _, _ in range = nil } }
}

/// A fixed price range as a stretch and shift of the auto-fitted one (see ChartView.savedPriceScale).
struct PriceScale: Codable, Equatable {
    var stretch: Double
    var shift: Double = 0
    func apply(_ a: (lo: Double, hi: Double)) -> (lo: Double, hi: Double) {
        let h = a.hi - a.lo, mid = (a.hi + a.lo) / 2 + shift * h, half = h * stretch / 2
        return (mid - half, mid + half)
    }
}

private final class ChartRef {
    var plotWidth: CGFloat = 1
    var plot: CGRect = .zero
    var locked = false
    var lastRange: (lo: Double, hi: Double)?   // most recent auto-fitted price range
    var autoRange: (lo: Double, hi: Double)?   // the auto-fitted range, whether or not auto is on
    var paneHs: [CGFloat] = []
    var lastTag: (rect: CGRect, text: String)?  // where the last-price label was drawn, for the tick flash
    /// Visible-range volume profiles, rebuilt only when the bars in view or the settings change.
    var visibleProfiles: [UUID: (key: String, profile: VPProfile?)] = [:]
    /// Visible-range VWAPs, from the first bar in view.
    var visibleVWAP: [UUID: (key: String, out: StudyOutput)] = [:]
    /// A context menu is open: the chart keeps what it showed when it opened, so the menu isn't rebuilt under the
    /// pointer (live ticks and pointer moves used to change its items and close the submenu).
    var menuOpen = false
    var menuObservers: [NSObjectProtocol] = []
}

private struct CaptureSize: Equatable { var size: CGSize; var plot: CGRect; var panes: [CGFloat] }



private let fibLevels: [(Double, String)] = [
    (0, "#787B86"), (0.236, "#F23645"), (0.382, "#FF9800"), (0.5, "#4CAF50"),
    (0.618, "#089981"), (0.786, "#00BCD4"), (1, "#787B86"),
]

#if os(macOS)
@MainActor private var debugPreviewWindows: [NSWindow] = []
#endif

/// Candlestick chart with moving averages, volume, compare lines and drawings, all drawn in one Canvas.
struct ChartView: View {
    var symbol: String = ""
    let bars: [Bar]
    let interval: Interval
    let averages: [MovingAverage]
    var events: [ChartEvent] = []
    var compares: [CompareSeries] = []
    var options = ChartOptions()
    var drawings: [Drawing] = []
    var activeTool: DrawingTool?
    var onAddDrawing: (Drawing) -> Void = { _ in }
    var onUpdateDrawing: (Drawing) -> Void = { _ in }
    var onDeleteDrawing: (UUID) -> Void = { _ in }
    var onToolFinished: () -> Void = {}
    var onSetAutoScale: (Bool) -> Void = { _ in }
    /// Hidden legend items: "ma" (all averages), "ma:<id>", "volume", "cmp:<symbol>".
    var hidden: Set<String> = []
    var onToggleHidden: (String) -> Void = { _ in }
    var onRemoveCompare: (String) -> Void = { _ in }
    var onRemoveAllCompares: () -> Void = {}
    var studies: [Study] = []
    /// Visual order on the price chart, back to front (Layers.swift); empty: the shipped order.
    var layers: [String] = []
    var style = Defaults.chartStyle
    var onRemoveStudy: (UUID) -> Void = { _ in }
    /// Pane order and heights can be changed (only on the live chart of a grid).
    var paneEditable = true
    /// Chart grid sync (Grid.swift): another chart's crosshair time, and the visible time range.
    var syncTime: Date? = nil
    var onHoverTime: ((Date?) -> Void)? = nil
    var syncView: ChartViewSync? = nil
    var onViewChange: ((Date, Date) -> Void)? = nil
    /// Saved zoom as candle width (points per bar) for this chart, the same on every timeframe; reported back,
    /// debounced, when the user zooms. `legacyBars`: a zoom saved the old way (bars across, per timeframe), used
    /// until the first width is saved.
    var savedZoom: Double? = nil
    var legacyBars: Double? = nil
    var onZoomChange: ((Double) -> Void)? = nil
    /// Price scale with auto off, saved per chart: the range's height and middle relative to the auto-fitted range
    /// (stretch 2 = twice the price span, shift 0.1 = middle raised by a tenth of it). Rebuilt from these after a
    /// change of symbol or timeframe; reported when a drag or pinch on the price axis ends.
    var savedPriceScale: PriceScale? = nil
    var onPriceScaleChange: (PriceScale?) -> Void = { _ in }
    /// Indicator panes stretched on their axis (Study.paneScale); `onPaneScale` saves a pane's.
    var onPaneScale: (UUID, Double?) -> Void = { _, _ in }
    @StateVar private var paneStretch: (id: UUID, k: Double)?
    @StateVar private var paneDragStart: (id: UUID, k: Double)?
    @StateVar private var pricePinchStart: (lo: Double, hi: Double)?
    @StateVar private var studyOut: [UUID: StudyOutput] = [:]
    /// Volume profiles: finer bars than the chart's (by timeframe), and each fixed-period study's profiles.
    @StateVar private var fineBars: [Interval: [Bar]] = [:]
    @StateVar private var fixedProfiles: [UUID: [VPProfile]] = [:]
    @StateVar private var studySettings: UUID?
    @Environment(Store.self) private var store

    /// Indicator panes top to bottom: those above the price chart, then those below it.
    private var paneStudies: [Study] {
        let p = studies.filter { !$0.kind.overlay }
        return p.filter { $0.abovePrice == true } + p.filter { $0.abovePrice != true }
    }
    private var panesAbove: Int { studies.filter { !$0.kind.overlay && $0.abovePrice == true }.count }
    private func studyVisible(_ s: Study) -> Bool { !hidden.contains("st:\(s.id)") }
    @StateVar private var paneDrag: (id: UUID, start: CGFloat, height: CGFloat)?
    /// Heights of the oscillator panes for a chart area of height `h` (resized ones keep their height;
    /// all shrink together if they'd leave the price chart under 120 pt).
    private func paneHeights(_ h: CGFloat) -> [CGFloat] {
        let n = CGFloat(paneStudies.count)
        guard n > 0 else { return [] }
        let d = min(min(140, max(70, h * 0.2)), h * 0.6 / n)
        var hs = paneStudies.map { st -> CGFloat in
            if let p = paneDrag, p.id == st.id { return p.height }
            return st.paneHeight.map { CGFloat($0) } ?? d
        }.map { min(max($0, 40), 600) }
        let room = max(h - 120, 40 * n), total = hs.reduce(0, +)
        if total > room { hs = hs.map { $0 * room / total } }
        return hs
    }

    @StateVar private var visibleCount: Double = 150
    @StateVar private var zoomSave: Task<Void, Never>?
    @StateVar private var restoringZoom = false
    // Bars hidden past the right edge; negative leaves empty room after the last candle. Starts at the right margin.
    @StateVar private var rightOffset: Double = -Double(LocalPrefs.shared.int("chart.rightMargin"))
    @StateVar private var manualRange: (lo: Double, hi: Double)?   // fixed price range when auto is off
    @StateVar private var hover: CGPoint?
    @StateVar private var dragStart: (offset: Double, range: (lo: Double, hi: Double), axis: Bool)?
    @StateVar private var dragHandle: (id: UUID, which: Int, original: Drawing, startPoint: ChartPoint)?
    @StateVar private var zoomStart: Double?
    @StateVar private var scrollMonitor: Any?
    @StateVar private var maLines: [[Double]] = []
    @StateVar private var compareLines: [[Double]] = []
    @StateVar private var eventIdx: [Int: [ChartEvent]] = [:]
    @StateVar private var pending: [ChartPoint] = []
    @StateVar private var selected: UUID?
    /// A selected indicator, moving average or compare (legend key: "st:<id>", "ma:<id>", "cmp:<symbol>"):
    /// drawn thicker, its legend line highlighted; Delete removes it.
    @StateVar private var selectedSeries: String?
    @FocusState private var chartFocused: Bool
    @StateVar private var ref = ChartRef()
    @StateVar private var fin: Financials?
    @StateVar private var legendHover: String?
    @StateVar private var showMASettings = false
    private var showVolume: Bool { !hidden.contains("volume") }
    private func maVisible(_ ma: MovingAverage) -> Bool { !hidden.contains("ma") && !hidden.contains("ma:\(ma.id)") }
    private func compareVisible(_ s: String) -> Bool { !hidden.contains("cmp:\(s)") }
    /// True when most bars have no range (open = high = low = close): the source only publishes closes.
    private var closeOnly: Bool { isCloseOnly(bars, symbol: symbol) }
    @StateVar private var eventPopover: EventPop?
    @StateVar private var pointer = false

    struct EventPop: Equatable {
        let kind: EventDetailView.Kind
        let date: Date
        let amount: Double?
        let anchor: CGPoint
        var color: Color = .gray
    }
    @StateVar private var cardSize = CGSize(width: 294, height: 160)

    /// Floating tools over the chart's left edge end at this window x (Mac): legends start past them.
    @Environment(\.legendClearance) private var legendClearance
    @StateVar private var globalOrigin: CGPoint = .zero
    @StateVar private var mainLegendHeight: CGFloat = 40
    @StateVar private var mainLegendWidth: CGFloat = 260
    /// How far a legend spanning `top..<top+height` (chart coordinates) moves right: only when it sits beside the
    /// floating drawing tools.
    private func legendInset(top: CGFloat, height: CGFloat) -> CGFloat {
        let r = legendClearance
        guard r != .zero else { return 0 }
        let a = globalOrigin.y + top, b = a + height
        guard b > r.minY - 2, a < r.maxY + 2 else { return 0 }
        return max(0, r.maxX + 6 - globalOrigin.x - 8)
    }

    private let axisWidth: CGFloat = 76
    /// Taller with a second row of times in this device's zone.
    private var timeAxisHeight: CGFloat { secondZone == nil ? 24 : 36 }
    /// This device's zone, when it's shown under the chart's own (see ChartTimeZone.second).
    private var secondZone: TimeZone? {
        ChartTimeZone.second(store.chartTimeZone, symbol: symbol, showLocal: store.showLocalTime, intraday: interval.isIntraday)
    }

    var body: some View {
        // The placing preview redraws when magnet mode turns on or off (⌘ pressed without moving the mouse).
        let _ = activeTool != nil ? MagnetState.shared.active : false
        let _ = ThemeState.shared.id
        let _ = ThemeState.shared.revision
        observersD(observersC(observersB(observersA(chartContent))))
    }

    // The body is split in pieces so older compilers (Xcode 26) type-check it in time.
    private var chartContent: some View {
        GeometryReader { geo in
            let paneHs = paneHeights(geo.size.height - timeAxisHeight)
            let plot = CGRect(x: 0, y: paneHs.prefix(panesAbove).reduce(0, +), width: max(geo.size.width - axisWidth, 10),
                              height: max(geo.size.height - timeAxisHeight - paneHs.reduce(0, +), 10))
            let _ = { ref.plotWidth = plot.width; ref.plot = plot; ref.locked = options.locked; ref.paneHs = paneHs }()
            let _ = registerCapture(CaptureSize(size: geo.size, plot: plot, panes: paneHs))
            ZStack(alignment: .topLeading) {
                chartCanvas(plot: plot, panes: paneHs)
                legend(plot: plot)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { mainLegendHeight = $0 }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mainLegendWidth = $0 }
                    .padding(8).padding(.leading, legendInset(top: plot.minY + 8, height: mainLegendHeight)).offset(y: plot.minY)
                paneLegends(plot: plot, panes: paneHs)
                paneDividers(plot: plot, panes: paneHs, width: geo.size.width)
                if let p = eventPopover { eventCard(p, plot: plot) }
                #if os(iOS)
                // The phone has no Delete key: the selected line gets a Remove button.
                if let k = selectedSeries, paneEditable {
                    HStack(spacing: 10) {
                        Text(seriesName(k)).font(.callout.weight(.medium)).lineLimit(1)
                        Button(role: .destructive) { selectedSeries = nil; removeSeries(k) } label: {
                            Label(k == "volume" ? "Hide" : "Remove", systemImage: k == "volume" ? "eye.slash" : "trash")
                        }
                        Button { selectedSeries = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Deselect")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassCapsule(interactive: true)
                    .frame(width: plot.width)
                    // Above the volume bars, so a selected volume stays in view.
                    .offset(y: plot.maxY - plot.height * 0.18 - 50)
                }
                #endif
                // The time zone, in the corner under the price axis.
                TimeZoneCornerButton(symbol: symbol, color: T.textColor.opacity(0.8), second: secondZone)
                    .frame(width: axisWidth - 4, height: timeAxisHeight - 4)
                    .offset(x: plot.maxX + 2, y: geo.size.height - timeAxisHeight + 2)
            }
            .background(paper)
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { globalOrigin = $0 }
            .environment(\.colorScheme, T.dark ? .dark : .light)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard !ref.menuOpen else { return }
                if case .active(let p) = phase { hover = p } else { hover = nil }
                if let report = onHoverTime {
                    report(hover.flatMap { h in frame(plot).map { f in bars[min(max(f.index(atX: h.x), 0), bars.count - 1)].time } })
                }
                // Pointing-hand cursor over E / D markers.
                let over = hover.flatMap { h in frame(plot).flatMap { marker(at: h, $0, plot) } } != nil
                if over != pointer {
                    pointer = over
                    #if os(macOS)
                    if over { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    #endif
                }
            }
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { g in eventPopover = nil; drag(g, plot: plot) }
                .onEnded { _ in
                    let moved = dragStart != nil && !options.autoScale
                    dragStart = nil; dragHandle = nil
                    if moved { reportPriceScale() }
                    endPaneStretch()
                })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { g in pinch(g, plot: plot) }
                .onEnded { _ in
                    if pricePinchStart != nil { pricePinchStart = nil; reportPriceScale() }
                    zoomStart = nil; endPaneStretch()
                })
            // While a drawing tool is picked, two quick taps are two points, not "reset view".
            // On the price axis (the chart's or a pane's) it puts that scale back on auto.
            .gesture(SpatialTapGesture(count: 2).onEnded { v in
                if v.location.x > plot.maxX { resetPriceScale(at: v.location.y, plot) } else { resetView() }
            }, including: activeTool == nil ? .all : .subviews)
            .onTapGesture { loc in tap(at: loc, plot: plot) }
            .focusable()
            .focused($chartFocused)
            .focusEffectDisabled()
            #if os(macOS)
            .onDeleteCommand { deleteSelection() }
            #endif
            .onKeyPress(.escape) { eventPopover = nil; pending = []; selected = nil; selectedSeries = nil; onToolFinished(); return .handled }
            .stableContextMenu { chartMenu() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chart")
        }
        .onAppear { appeared() }
    }

    private func observersA<V: View>(_ v: V) -> some View {
        v
        .task {
            // Phones without a saved zoom: start at about 5 points per bar rather than the Mac's 150 bars.
            guard !Platform.isMac, savedZoom == nil, legacyBars == nil else { return }
            try? await Task.sleep(for: .milliseconds(60))
            if ref.plotWidth > 0, ref.plotWidth < 700 { applyZoom(defaultCount) }
        }
        // Zoom set from outside (an agent's set_zoom, undo).
        .onChange(of: savedZoom) { _, z in
            if let z, ref.plotWidth > 1, abs(clampCount(Double(ref.plotWidth) / z) - visibleCount) > 0.5 { applyZoom(Double(ref.plotWidth) / z) }
        }
        // Another timeframe: same candle width.
        .onChange(of: interval) { _, _ in restoreZoom() }
        .onChange(of: visibleCount) { _, v in
            reportView()
            // Save the user's zoom once they stop pinching or scrolling (not restores of a saved one).
            if restoringZoom { restoringZoom = false; return }
            zoomSave?.cancel()
            zoomSave = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled, ref.plotWidth > 1 { onZoomChange?(Double(ref.plotWidth) / v) }
            }
        }
    }

    private func observersB<V: View>(_ v: V) -> some View {
        v
        .onChange(of: rightOffset) { _, _ in reportView() }
        .onChange(of: syncView) { _, v in applyView(v) }
        .onChange(of: store.panRequest) { _, r in
            guard paneEditable, let r else { return }
            rightOffset = r.latest ? homeOffset : clampOffset(rightOffset + r.bars)
        }
        .onChange(of: rightOffset) { _, o in if paneEditable { store.panOffset = o } }
        // A chart sitting at the latest bar follows a new right margin.
        .onChange(of: store.rightMargin) { old, new in if abs(rightOffset + Double(old)) < 0.5 { rightOffset = -Double(new) } }
        // Event cards opened or closed by an AI agent (show_event_card), on the live chart.
        .onChange(of: store.eventCardRequest) { _, r in
            guard paneEditable, let r else { return }
            if r.hide { eventPopover = nil; return }
            guard let f = frame(ref.plot) else { return }
            let cal = Calendar(identifier: .gregorian)
            eventPopover = markerSpots(f, ref.plot).filter { r.kind == nil || $0.kind == r.kind }
                .min { abs($0.date.timeIntervalSince(r.date)) < abs($1.date.timeIntervalSince(r.date)) }
                .flatMap { abs($0.date.timeIntervalSince(r.date)) < 4 * 86400 || cal.isDate($0.date, inSameDayAs: r.date) ? $0 : nil }
            if eventPopover == nil { store.eventCardShown = "not found on screen" }
        }
        .onChange(of: eventPopover) { _, p in
            guard paneEditable else { return }
            store.eventCardShown = p.map { "\($0.kind == .dividend ? "dividend" : $0.kind == .upcoming ? "next earnings" : "earnings") \($0.date.formatted(.iso8601.year().month().day()))" }
        }
    }

    private func observersC<V: View>(_ v: V) -> some View {
        v
        .onDisappear { tearDown() }
        .task(id: symbol) { await loadFinancials() }
        .task(id: profileSourceKey) { await loadProfileSources() }
        .onChange(of: events.count) { _, _ in Task { await loadFinancials() } }
        .onChange(of: bars.count) { _, _ in recompute() }
        .onChange(of: bars.last?.close) { _, _ in recompute() }
        .onChange(of: averages) { _, _ in recompute() }
        .onChange(of: studies) { _, _ in recompute() }
        .onReceive(NotificationCenter.default.publisher(for: NetVolumeService.ready)) { _ in netVolumeReady() }
    }

    private func observersD<V: View>(_ v: V) -> some View {
        v
        // Outputs carry theme colors (volume profile value-area lines).
        .onChange(of: ThemeState.shared.id) { _, _ in recompute() }
        .onChange(of: events.count) { _, _ in recompute() }
        .onChange(of: compares) { _, _ in recompute() }
        .onChange(of: options.log) { _, _ in manualRange = nil; onSetAutoScale(true) }
        .onChange(of: options.percent) { _, _ in manualRange = nil; onSetAutoScale(true) }
        .onChange(of: options.autoScale) { _, auto in autoScaleChanged(auto) }
        .onChange(of: activeTool) { _, _ in pending = [] }
        .modifier(DropRange(keys: [symbol, interval.rawValue, paneEditable ? String(store.priceScaleVersion) : ""], range: $manualRange))
    }

    /// Pinch: time zoom, or over the price axis a stretch of prices (that pane's, or the chart's).
    private func pinch(_ g: MagnifyGesture.Value, plot: CGRect) {
                    guard !options.locked else { return }
                    // A pinch that starts over the price axis stretches prices (that pane's, or the chart's), not time.
                    if zoomStart == nil, g.startLocation.x > plot.maxX {
                        if let id = paneAt(g.startLocation.y, plot) {
                            if paneDragStart == nil { paneDragStart = (id, paneScale(id)) }
                            paneStretch = (id, clampStretch(paneDragStart!.k / g.magnification))
                            return
                        }
                        guard let f = frame(plot) else { return }
                        if pricePinchStart == nil { pricePinchStart = (f.lo, f.hi) }
                        let s = pricePinchStart!, mid = (s.lo + s.hi) / 2, half = (s.hi - s.lo) / 2 / max(g.magnification, 0.05)
                        manualRange = (mid - half, mid + half)
                        if options.autoScale { onSetAutoScale(false) }
                        return
                    }
                    if zoomStart == nil { zoomStart = visibleCount }
                    visibleCount = clampCount(zoomStart! / g.magnification)
    }

    // MARK: Price axis stretch

    private func clampStretch(_ k: Double) -> Double { min(max(k, 0.05), 20) }
    private func paneScale(_ id: UUID) -> Double { studies.first { $0.id == id }?.paneScale ?? 1 }

    /// The indicator pane at a y, if any.
    private func paneAt(_ y: CGFloat, _ plot: CGRect) -> UUID? {
        guard y < plot.minY || y > plot.maxY else { return nil }
        let ps = paneStudies
        for k in ps.indices where k < ref.paneHs.count {
            let top = paneTop(plot, ref.paneHs, k)
            if y >= top && y < top + ref.paneHs[k] { return ps[k].id }
        }
        return nil
    }

    private func endPaneStretch() {
        guard let p = paneStretch else { paneDragStart = nil; return }
        onPaneScale(p.id, abs(p.k - 1) < 0.02 ? nil : p.k)
        paneStretch = nil; paneDragStart = nil
    }

    private func resetPriceScale(at y: CGFloat, _ plot: CGRect) {
        if let id = paneAt(y, plot) { onPaneScale(id, nil); return }
        manualRange = nil
        onSetAutoScale(true)
        onPriceScaleChange(nil)
    }

    /// Saves the fixed range as a stretch and shift of the auto-fitted one.
    private func reportPriceScale() {
        guard let m = manualRange, let a = ref.autoRange, a.hi > a.lo else { return }
        let h = a.hi - a.lo
        onPriceScaleChange(PriceScale(stretch: (m.hi - m.lo) / h, shift: ((m.hi + m.lo) / 2 - (a.hi + a.lo) / 2) / h))
    }

    // MARK: Interaction

    /// Bars across the plot: the zoom level, but no wider than the data, so short histories (quarterly, yearly)
    /// fill the chart instead of sitting at the right edge.
    /// Bars across the plot. Not capped at the history: zooming out past it shrinks the candles and leaves room on
    /// the left, so a short history can still be zoomed both ways.
    private var viewCount: Double { visibleCount }
    /// Time sync: tell the grid which time range is visible, and follow the range another chart reports.
    private func reportView() {
        guard let report = onViewChange, !bars.isEmpty else { return }
        let last = Double(bars.count - 1) - rightOffset
        let a = min(max(Int((last - viewCount).rounded()), 0), bars.count - 1), b = min(max(Int(last.rounded()), 0), bars.count - 1)
        report(bars[a].time, bars[b].time)
    }

    private func applyView(_ v: ChartViewSync?) {
        guard let v, bars.count > 1 else { return }
        let a = bars.lastIndex { $0.time <= v.start } ?? 0, b = bars.lastIndex { $0.time <= v.end } ?? 0
        let count = clampCount(Double(max(b - a, 10))), off = Double(bars.count - 1 - b)
        if abs(count - visibleCount) > 0.5 { visibleCount = count }
        if abs(off - rightOffset) > 0.5 { rightOffset = clampOffset(off) }
    }

    /// Sets the zoom without saving it again (it's already the saved one).
    /// The saved candle width (or an old-style saved bar count) as the bars across this chart.
    private func restoreZoom() {
        if let w = savedZoom, w > 0 {
            if ref.plotWidth > 1 { applyZoom(Double(ref.plotWidth) / w) }
        } else if let b = legacyBars {
            applyZoom(b)
            // Save it as a width, so it holds on every timeframe from now on.
            if ref.plotWidth > 1 { onZoomChange?(Double(ref.plotWidth) / clampCount(b)) }
        }
    }

    private func applyZoom(_ z: Double) {
        let c = clampCount(z)
        guard abs(c - visibleCount) > 0.01 else { return }
        restoringZoom = true
        visibleCount = c
        // Room left past the last bar (for the next earnings date) shrinks with the zoom, so the candles stay in view.
        if rightOffset < 0 { rightOffset = max(rightOffset, -c * 0.3) }
    }

    /// The shipped zoom: 150 bars on a Mac, about 5 points per bar on a phone.
    private var defaultCount: Double {
        Platform.isMac || ref.plotWidth >= 700 || ref.plotWidth <= 1 ? 150 : clampCount(max(40, ref.plotWidth / 5))
    }
    private func resetView() { visibleCount = defaultCount; rightOffset = homeOffset; manualRange = nil; onSetAutoScale(true) }
    /// Where the chart sits at the latest bar: the right margin's empty bars after the last candle.
    private var homeOffset: Double { -Double(store.rightMargin) }
    /// Candles between about 60 px wide (zoomed in) and 1 px (zoomed out), whatever the length of the history.
    private func clampCount(_ c: Double) -> Double {
        let w = Double(max(ref.plotWidth, 300))
        return min(max(c, max(w / 60, 5)), max(w, Double(bars.count) + 20))
    }
    private func clampOffset(_ o: Double) -> Double { min(max(o, -visibleCount * 0.8), max(Double(bars.count) - 5, 0)) }

    /// Trackpad / mouse wheel: scroll down zooms in, scroll up zooms out; sideways scroll pans.

    private func installScrollMonitor() {
        #if os(macOS)
        if scrollMonitor != nil { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            // Only scrolls aimed at a chart window: the hover point can be stale while another window (Settings, a
            // sheet) lies over the chart, and the wheel over that window must scroll that window.
            guard hover != nil, !ref.locked, WindowTracker.id(of: e.window) != nil else { return e }
            let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
            if abs(dx) > abs(dy) {
                let perBar = max(ref.plotWidth / viewCount, 0.5)
                rightOffset = clampOffset(rightOffset + dx / perBar)
            } else if dy != 0 {
                // dy > 0 zooms in, dy < 0 zooms out.
                let step = e.hasPreciseScrollingDeltas ? 0.01 : 0.1
                visibleCount = clampCount(visibleCount * (1 - dy * step))
            }
            return nil
        }
        #endif
    }

    private func chartPoint(_ loc: CGPoint, _ f: Frame) -> ChartPoint {
        // Magnet mode (or ⌘ held) snaps to the nearest wick end or body end (high, low, open, close) of the bar under
        // the cursor, so measured percentages are exact. One function for the preview, clicks and handle drags.
        if MagnetState.shared.active, !bars.isEmpty {
            let b = bars[Magnet.barIndex(fIndex: f.fIndex(atX: loc.x), count: bars.count)]
            return ChartPoint(time: b.time, price: Magnet.snapPrice(b, pointerY: loc.y, y: { f.y($0) }))
        }
        return ChartPoint(time: time(atIndex: f.fIndex(atX: loc.x)), price: f.price(atY: loc.y))
    }

    private func drag(_ g: DragGesture.Value, plot: CGRect) {
        guard !options.locked, activeTool == nil, let f = frame(plot) else { return }
        // Dragging a handle of the selected drawing moves that point (or the whole drawing from its body).
        if dragHandle == nil, dragStart == nil, let id = selected, let d = drawings.first(where: { $0.id == id }) {
            let pts = handles(d, f)
            if let k = pts.firstIndex(where: { hypot($0.x - g.startLocation.x, $0.y - g.startLocation.y) < (Platform.isMac ? 9 : 24) }) {
                dragHandle = (id, k, d, chartPoint(g.startLocation, f))
            } else if hitTest(d, g.startLocation, f) {
                dragHandle = (id, -1, d, chartPoint(g.startLocation, f))
            }
        }
        if let h = dragHandle {
            var d = h.original
            let now = chartPoint(g.location, f)
            switch h.which {
            case 0: d.a = now
            case 1: d.b = now
            case 2: d.c = now
            default:
                // Move the whole drawing by the drag delta (in bars and price).
                let di = index(of: now.time) - index(of: h.startPoint.time)
                let dp = now.price - h.startPoint.price
                func shift(_ p: ChartPoint) -> ChartPoint {
                    ChartPoint(time: time(atIndex: index(of: p.time) + di), price: p.price + dp)
                }
                d.a = shift(d.a); d.b = shift(d.b); d.c = d.c.map(shift)
            }
            onUpdateDrawing(d)
            return
        }
        // Dragging an indicator pane's axis stretches that pane only.
        if dragStart == nil, g.startLocation.x > plot.maxX, let id = paneDragStart?.id ?? paneAt(g.startLocation.y, plot) {
            if paneDragStart == nil { paneDragStart = (id, paneScale(id)) }
            paneStretch = (id, clampStretch(paneDragStart!.k * exp(Double(g.translation.height) / 150)))
            return
        }
        if dragStart == nil { dragStart = (rightOffset, (f.lo, f.hi), g.startLocation.x > plot.maxX) }
        let s = dragStart!
        // Fixes the price scale at `r` and turns "auto" off, on a vertical drag.
        func setManual(_ r: (lo: Double, hi: Double)) {
            manualRange = r
            if options.autoScale { onSetAutoScale(false) }
        }
        if s.axis {
            // Dragging the price axis stretches (up) or squeezes (down) the scale around its middle.
            let mid = (s.range.lo + s.range.hi) / 2, half = (s.range.hi - s.range.lo) / 2
            let k = exp(Double(g.translation.height) / 150)
            setManual((mid - half * k, mid + half * k))
            return
        }
        rightOffset = clampOffset(s.offset + g.translation.width / f.perBar)
        // While auto is on, small vertical wobble during a sideways pan doesn't unfix the scale.
        guard !options.autoScale || abs(g.translation.height) > 12 else { return }
        let unitsPerPx = (s.range.hi - s.range.lo) / Double(plot.height)
        let dy = Double(g.translation.height) * unitsPerPx * (options.inverted ? -1 : 1)
        setManual((s.range.lo + dy, s.range.hi + dy))
    }

    private func tap(at loc: CGPoint, plot: CGRect) {
        // A click in an indicator pane selects its indicator.
        if !plot.contains(loc), activeTool == nil, let k = paneStudies.indices.first(where: { k in
            k < ref.paneHs.count && CGRect(x: plot.minX, y: paneTop(plot, ref.paneHs, k), width: plot.width, height: ref.paneHs[k]).contains(loc)
        }) {
            selected = nil
            selectedSeries = paneEditable ? "st:\(paneStudies[k].id)" : nil
            return
        }
        guard plot.contains(loc), let f = frame(plot) else { return }
        if activeTool == nil, let m = marker(at: loc, f, plot) {
            // A second click on the same bubble closes its card.
            eventPopover = eventPopover.map { $0.date == m.date && $0.kind == m.kind } == true ? nil : m
            return
        }
        if eventPopover != nil { eventPopover = nil; return }   // a click elsewhere closes the card
        if let tool = activeTool, !options.locked {
            pending.append(chartPoint(Magnet.clickLocation(loc, hover: hover), f))
            guard pending.count >= tool.clicks else { return }
            var d = Drawing(tool: tool, a: pending[0], b: pending.count > 1 ? pending[1] : pending[0])
            if tool == .parallelChannel { d.c = pending[2] }
            if tool == .longPosition || tool == .shortPosition {
                // Second click sets the target; the stop starts at half the distance on the other side (2R).
                d.c = ChartPoint(time: d.b.time, price: d.a.price - (d.b.price - d.a.price) / 2)
            }
            onAddDrawing(d)
            selected = d.id
            pending = []
            onToolFinished()
            return
        }
        selected = drawings.first { hitTest($0, loc, f) }?.id
        selectedSeries = selected == nil && paneEditable ? seriesHit(loc, f) : nil
    }

    /// The front-most line (moving average, overlay indicator, compare) within a few points of a click.
    private func seriesHit(_ loc: CGPoint, _ f: Frame) -> String? {
        let i = f.index(atX: loc.x)
        guard i >= 0, i < bars.count else { return nil }
        let tol: CGFloat = 6
        // Distance from the click to a line's segment around bar i.
        func near(_ v: [Double], base: Double? = nil, y: ((Double) -> CGFloat)? = nil) -> Bool {
            let yf = y ?? { f.y($0, base: base) }
            for j in max(i - 1, 0)...min(i + 1, v.count - 1) where j < v.count && !v[j].isNaN {
                if abs(yf(v[j]) - loc.y) <= tol, abs(f.x(j) - loc.x) <= max(f.perBar, tol) { return true }
                if j + 1 < v.count, !v[j + 1].isNaN, loc.x >= f.x(j), loc.x <= f.x(j + 1) {
                    let t = (loc.x - f.x(j)) / max(f.x(j + 1) - f.x(j), 0.001)
                    let yy = yf(v[j]) + (yf(v[j + 1]) - yf(v[j])) * t
                    if abs(yy - loc.y) <= tol { return true }
                }
            }
            return false
        }
        for key in layerKeys.reversed() {
            if key == "volume", showVolume {
                // A volume bar (bottom 18% of the plot), or just above its top.
                var maxVol = 0.0
                for j in f.start..<f.end { maxVol = max(maxVol, bars[j].volume) }
                let vh = ref.plot.height * 0.18
                if maxVol > 0, loc.y >= ref.plot.maxY - vh, loc.y >= ref.plot.maxY - CGFloat(bars[i].volume / maxVol) * vh - 4 { return key }
            } else if key == "ma" {
                for (k, ma) in averages.enumerated().reversed() where k < maLines.count && maVisible(ma) && near(maLines[k]) { return "ma:\(ma.id)" }
            } else if key.hasPrefix("cmp:"), let k = compares.firstIndex(where: { "cmp:\($0.symbol)" == key }), k < compareLines.count,
                      compareVisible(compares[k].symbol) {
                let line = compareLines[k]
                let cb = (f.start..<f.end).first { !line[$0].isNaN }.map { line[$0] }
                if near(line, base: options.percent ? cb : nil) { return key }
            } else if let st = studies.first(where: { "st:\($0.id)" == key }), studyVisible(st), st.kind == .vpFixed || st.kind == .vpVisible {
                if onProfile(st, loc, f, ref.plot) { return key }
            } else if let st = studies.first(where: { "st:\($0.id)" == key }), studyVisible(st), let out = overlayOutput(st, f) {
                if out.lines.contains(where: { !$0.hidden && $0.style != .histogram && near($0.values, y: { f.y($0) }) }) { return key }
            }
        }
        return nil
    }

    /// Delete / Backspace: the selected drawing, or the selected indicator, moving average or compare.
    /// Closes the indicator's settings if they're open and ends any edit, then removes it.
    private func removeStudySafely(_ id: UUID) {
        if studySettings == id { studySettings = nil }
        removeAfterEditing { onRemoveStudy(id) }
    }

    private func deleteSelection() {
        if let s = selected { onDeleteDrawing(s); selected = nil; return }
        guard paneEditable, let k = selectedSeries else { return }
        selectedSeries = nil
        removeSeries(k)
    }

    private func seriesName(_ k: String) -> String {
        if k.hasPrefix("ma:"), let ma = averages.first(where: { "ma:\($0.id)" == k }) { return ma.label }
        if k.hasPrefix("cmp:") { return SymbolMap.display(String(k.dropFirst(4))) }
        if k == "volume" { return "Volume" }
        if let st = studies.first(where: { "st:\($0.id)" == k }) { return st.kind.rawValue }
        return k
    }

    private func removeSeries(_ k: String) {
        if k.hasPrefix("st:"), let id = UUID(uuidString: String(k.dropFirst(3))) { removeStudySafely(id) }
        else if k.hasPrefix("ma:"), let id = UUID(uuidString: String(k.dropFirst(3))) { store.movingAverages.removeAll { $0.id == id } }
        else if k.hasPrefix("cmp:") { onRemoveCompare(String(k.dropFirst(4))) }
        else if k == "volume", !hidden.contains("volume") { onToggleHidden("volume") }    // volume isn't removed, it's hidden
    }

    private func recompute() {
        maLines = averages.map { $0.values(bars) }
        var so: [UUID: StudyOutput] = [:]
        let utc = SymbolMap.cryptoProduct(symbol) != nil || CapSeries.of(symbol) != nil || IndexCFD.perpBacked(symbol)
        let computed = studies.filter { $0.kind != .netVolume }
        for (s, o) in zip(computed, Study.computeAll(computed, bars, intraday: interval.isIntraday, utcSessions: utc)) { so[s.id] = s.styled(o) }
        for s in studies where s.kind == .netVolume {
            so[s.id] = s.styled(NetVolumeService.output(s, symbol: symbol, interval: interval, bars: bars))
        }
        studyOut = so
        recomputeProfiles()
        // Line each compare series up with the main bars (last value at or before each bar).
        let slack: TimeInterval = interval.isIntraday ? 1 : 12 * 3600
        compareLines = compares.map { c in
            var out = [Double](repeating: .nan, count: bars.count)
            var j = -1
            for i in bars.indices {
                while j + 1 < c.bars.count && c.bars[j + 1].time <= bars[i].time.addingTimeInterval(slack) { j += 1 }
                if j >= 0 { out[i] = c.bars[j].close }
            }
            return out
        }
        var idx: [Int: [ChartEvent]] = [:]
        if !bars.isEmpty {
            var j = 0
            for e in events where e.time >= bars[0].time && e.time <= Date() {
                while j + 1 < bars.count && bars[j + 1].time <= e.time { j += 1 }
                // One marker per kind per bar (the latest): on quarterly/yearly bars several fall in one bar.
                idx[j, default: []].removeAll { $0.kind == e.kind }
                idx[j, default: []].append(e)
            }
        }
        eventIdx = idx
    }

    // MARK: Time <-> index

    private var barSpacing: TimeInterval {
        guard bars.count > 1 else { return 86400 }
        let n = min(bars.count - 1, 20)
        return bars[bars.count - 1].time.timeIntervalSince(bars[bars.count - 1 - n].time) / Double(n)
    }

    private func time(atIndex x: Double) -> Date {
        guard !bars.isEmpty else { return Date() }
        let i = safeInt(x.rounded())
        if i < 0 { return bars[0].time.addingTimeInterval(Double(i) * barSpacing) }
        if i >= bars.count { return bars[bars.count - 1].time.addingTimeInterval(Double(i - bars.count + 1) * barSpacing) }
        return bars[i].time
    }

    private func index(of t: Date) -> Double {
        guard let first = bars.first, let last = bars.last else { return 0 }
        if t >= last.time { return Double(bars.count - 1) + t.timeIntervalSince(last.time) / barSpacing }
        if t <= first.time { return t.timeIntervalSince(first.time) / barSpacing }
        var lo = 0, hi = bars.count - 1
        while lo + 1 < hi { let m = (lo + hi) / 2; if bars[m].time <= t { lo = m } else { hi = m } }
        return Double(lo)
    }

    // MARK: Geometry

    private struct Frame {
        let start: Int, end: Int          // visible bar indices [start, end)
        let lastIndexF: Double            // fractional index at the right edge
        let perBar: CGFloat
        let lo: Double, hi: Double        // in scale units
        let plot: CGRect
        let opts: ChartOptions
        let base: Double                  // percent-mode reference price (main series)

        func x(_ i: Double) -> CGFloat { plot.maxX - CGFloat(lastIndexF - i + 0.5) * perBar }
        func x(_ i: Int) -> CGFloat { x(Double(i)) }
        func fIndex(atX x: CGFloat) -> Double { lastIndexF + 0.5 - Double((plot.maxX - x) / perBar) }
        /// Bars are centred on their index, so the bar under x is the nearest index.
        func index(atX x: CGFloat) -> Int { safeInt(fIndex(atX: x).rounded()) }

        /// price -> scale units (log and/or percent aware)
        func v(_ p: Double, base b: Double? = nil) -> Double {
            let b = b ?? base
            if opts.percent { return opts.log ? log(max(p / b, 1e-9)) : (p / b - 1) * 100 }
            return opts.log ? log(max(p, 1e-9)) : p
        }
        func price(fromV u: Double) -> Double {
            if opts.percent { return opts.log ? exp(u) * base : (u / 100 + 1) * base }
            return opts.log ? exp(u) : u
        }
        /// scale units -> axis label value (price, or percent in percent mode)
        func label(fromV u: Double) -> Double {
            if opts.percent { return opts.log ? (exp(u) - 1) * 100 : u }
            return opts.log ? exp(u) : u
        }
        func yV(_ u: Double) -> CGFloat {
            let t = CGFloat((u - lo) / (hi - lo))
            return opts.inverted ? plot.minY + t * plot.height : plot.maxY - t * plot.height
        }
        func y(_ p: Double, base b: Double? = nil) -> CGFloat { yV(v(p, base: b)) }
        func price(atY y: CGFloat) -> Double {
            var t = Double((plot.maxY - y) / plot.height)
            if opts.inverted { t = 1 - t }
            return price(fromV: lo + t * (hi - lo))
        }
    }

    private func frame(_ plot: CGRect) -> Frame? {
        guard !bars.isEmpty else { return nil }
        let lastF = Double(bars.count - 1) - rightOffset
        let perBar = plot.width / viewCount
        let end = max(0, min(bars.count, safeInt(lastF.rounded(.up)) + 1))
        let start = max(0, min(safeInt((lastF - viewCount).rounded(.down)), bars.count - 1))
        guard start < end else { return nil }
        let base = bars[start].close
        let proto = Frame(start: start, end: end, lastIndexF: lastF, perBar: perBar, lo: 0, hi: 1,
                          plot: plot, opts: options, base: base)
        var lo = Double.infinity, hi = -Double.infinity
        for i in start..<end { lo = min(lo, proto.v(bars[i].low)); hi = max(hi, proto.v(bars[i].high)) }
        for (k, line) in compareLines.enumerated() where line.count == bars.count
            && (k >= compares.count || compareVisible(compares[k].symbol)) {
            let cb = (start..<end).first { !line[$0].isNaN }.map { line[$0] }
            for i in start..<end where !line[i].isNaN {
                // In $ mode compares share the price axis; in % mode each is measured from its own start.
                let u = options.percent ? proto.v(line[i], base: cb) : proto.v(line[i])
                lo = min(lo, u); hi = max(hi, u)
            }
        }
        // Log scale of a negative price (e.g. WTI in April 2020) gives NaN; never let that reach Int() conversions.
        if !lo.isFinite || !hi.isFinite { lo = 0; hi = 1 }
        if hi <= lo { hi = lo + 1 }
        let pad = (hi - lo) * 0.08
        let range = (hi - lo) + 2 * pad
        // Leave the bottom ~20% for volume so candles don't sit on the bars.
        let hasVolume = showVolume && bars[start..<end].contains { $0.volume > 0 }
        var r = (lo: lo - pad - range * (hasVolume ? 0.2 : 0), hi: hi + pad)
        ref.autoRange = r
        if options.autoScale { ref.lastRange = r }
        else if let m = manualRange { r = m }
        else if let ps = savedPriceScale { r = ps.apply(r) }
        return Frame(start: start, end: end, lastIndexF: lastF, perBar: perBar,
                     lo: r.lo, hi: r.hi, plot: plot, opts: options, base: base)
    }

    // MARK: Drawing

    private func tag(_ ctx: GraphicsContext, _ text: String, y: CGFloat, x: CGFloat, color: Color) {
        ctx.fill(Path(CGRect(x: x, y: y - 10, width: axisWidth, height: 20)), with: .color(color))
        ctx.draw(Text(text).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundColor(color.isLight ? .black : .white),
                 at: CGPoint(x: x + 6, y: y), anchor: .leading)
    }

    private func draw(_ ctx: GraphicsContext, plot: CGRect, panes: [CGFloat] = []) {
        let full = CGRect(x: plot.minX, y: 0, width: plot.width, height: plot.height + panes.reduce(0, +))
        guard let f = frame(plot) else { return }
        let textColor = T.textColor
        let font = T.monospaced ? Font.system(size: 11, design: .monospaced) : Font.system(size: 11).monospacedDigit()

        // Axis lines (no grid)
        var axisLine = Path()
        axisLine.move(to: CGPoint(x: plot.maxX, y: plot.minY)); axisLine.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        axisLine.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        ctx.stroke(axisLine, with: .color(Color(hex: T.axis)), lineWidth: 1)

        // Price axis labels
        let lv = f.label(fromV: f.lo), hv = f.label(fromV: f.hi)
        let step = niceStep(abs(hv - lv) / 9)
        var p = (min(lv, hv) / step).rounded(.up) * step
        var lastY = CGFloat.infinity
        while p < max(lv, hv) {
            let u: Double = options.percent ? (options.log ? log(max(p / 100 + 1, 1e-9)) : p)
                                            : (options.log ? log(max(p, 1e-9)) : p)
            let y = f.yV(u)
            // No labels in the volume strip at the bottom, and no negative prices.
            if abs(y - lastY) > 16, y > plot.minY + 6, y < plot.maxY - plot.height * 0.18, options.percent || p >= 0 {
                ctx.draw(Text(options.percent ? pct(p) : fmt(p)).font(font).foregroundColor(textColor),
                         at: CGPoint(x: plot.maxX + 6, y: y), anchor: .leading)
                lastY = y
            }
            p += step
        }

        drawTimeAxis(ctx, f, full, textColor)
        drawPanes(ctx, f, plot, panes)

        var clip = ctx
        clip.clip(to: Path(plot))

        // Pre-market / after-hours / overnight background (US stocks, intraday only).
        if interval.isIntraday, SymbolMap.hasExtendedSession(symbol) {
            var ext = Path(), night = Path()
            for i in f.start..<f.end {
                let x = f.x(i) - f.perBar / 2
                let r = CGRect(x: x, y: plot.minY, width: f.perBar + 0.5, height: plot.height)
                switch USSession.of(bars[i].time) {
                case .pre, .post: ext.addRect(r)
                case .overnight: night.addRect(r)
                case .regular: break
                }
            }
            // A faint tint over the theme's background (dark themes were painted with the light theme's solid blue).
            let tint = Color(hex: store.extHoursColor.isEmpty ? T.sessionTint : store.extHoursColor)
            let a = min(max(store.extHoursOpacity, 0), 100) / 100
            clip.fill(ext, with: .color(tint.opacity(a)))
            clip.fill(night, with: .color(tint.opacity(min(1, a * 1.5))))
        }

        for key in layerKeys { drawLayer(key, ctx: ctx, clip: clip, f: f, plot: plot) }
        drawEvents(clip, f, plot)

        // Last price tag
        if let last = bars.last {
            let y = f.y(last.close)
            var dash = Path(); dash.move(to: CGPoint(x: plot.minX, y: y)); dash.addLine(to: CGPoint(x: plot.maxX, y: y))
            clip.stroke(dash, with: .color(ink.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            if y > plot.minY && y < plot.maxY {
                let text = options.percent ? pct(f.label(fromV: f.v(last.close))) : fmt(last.close)
                tag(ctx, text, y: y, x: plot.maxX, color: ink)
                ref.lastTag = (CGRect(x: plot.maxX, y: y - 10, width: axisWidth, height: 20), text)
            } else { ref.lastTag = nil }
        }
        for (k, c) in compares.enumerated() where k < compareLines.count {
            let line = compareLines[k]
            guard let lastV = line.last(where: { !$0.isNaN }) else { continue }
            let cb = (f.start..<f.end).first { $0 < line.count && !line[$0].isNaN }.map { line[$0] }
            let y = f.y(lastV, base: options.percent ? cb : nil)
            guard y > plot.minY && y < plot.maxY else { continue }
            tag(ctx, options.percent ? pct(f.label(fromV: f.v(lastV, base: cb))) : fmt(lastV), y: y, x: plot.maxX,
                color: tc(c.colorHex))
        }

        // Another chart's crosshair (grid sync): the vertical line at the same time.
        if hover == nil, let t = syncTime, let first = bars.first, t >= first.time,
           let i = bars.lastIndex(where: { $0.time <= t }), i >= f.start, i < f.end {
            var line = Path()
            line.move(to: CGPoint(x: f.x(i), y: full.minY)); line.addLine(to: CGPoint(x: f.x(i), y: full.maxY))
            ctx.stroke(line, with: .color(textColor.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        // Crosshair with price and date tags (the vertical line runs through the indicator panes)
        if let h = hover, full.contains(h) {
            var cross = Path()
            if plot.contains(h) { cross.move(to: CGPoint(x: plot.minX, y: h.y)); cross.addLine(to: CGPoint(x: plot.maxX, y: h.y)) }
            let i = min(max(f.index(atX: h.x), 0), bars.count - 1)
            let x = f.x(i)
            cross.move(to: CGPoint(x: x, y: full.minY)); cross.addLine(to: CGPoint(x: x, y: full.maxY))
            ctx.stroke(cross, with: .color(textColor.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            // No price tag over the volume bars and event bubbles at the bottom of the plot.
            let bottomZone = showVolume ? plot.height * 0.18 : Self.markerR * 2 + 6
            if plot.contains(h), h.y < plot.maxY - bottomZone {
                let pv = f.price(atY: h.y)
                tag(ctx, options.percent ? pct(f.label(fromV: f.v(pv))) : fmt(pv), y: h.y, x: plot.maxX, color: Color(hex: T.tag))
            }
            let dl = dateLabel(bars[i].time)
            if let sz = secondZone {
                // Two lines: the chart's zone, then this device's ("11:30 PT"; with the day when it differs).
                let primary = dl + " " + ChartTimeZone.abbr(chartCalendar.timeZone, at: bars[i].time)
                let local = localLabel(bars[i].time, sz)
                let w = CGFloat(max(primary.count, local.count)) * 7 + 14
                ctx.fill(Path(roundedRect: CGRect(x: x - w / 2, y: full.maxY + 2, width: w, height: 32), cornerRadius: 3), with: .color(Color(hex: T.tag)))
                ctx.draw(Text(primary).font(font).foregroundColor(.white), at: CGPoint(x: x, y: full.maxY + 11))
                ctx.draw(Text(local).font(.system(size: 10)).foregroundColor(.white.opacity(0.75)), at: CGPoint(x: x, y: full.maxY + 26))
            } else {
                let w = CGFloat(dl.count) * 7 + 14
                ctx.fill(Path(CGRect(x: x - w / 2, y: full.maxY + 2, width: w, height: 20)), with: .color(Color(hex: T.tag)))
                ctx.draw(Text(dl).font(font).foregroundColor(.white), at: CGPoint(x: x, y: full.maxY + 12))
            }
        }
    }

    /// Lines, histograms, dots and band fills of one indicator, with `y` mapping values to the drawing area.
    private func drawStudy(_ ctx: GraphicsContext, _ out: StudyOutput, _ f: Frame, y: (Double) -> CGFloat, zeroY: CGFloat? = nil, emphasis: CGFloat = 0) {
        let lo = max(f.start - 1, 0)
        for (a, b, hex) in out.fills where a < out.lines.count && b < out.lines.count && !out.lines[a].hidden && !out.lines[b].hidden {
            let la = out.lines[a].values, lb = out.lines[b].values
            var i = lo
            while i < min(f.end + 1, la.count) {
                // One polygon per run of bars where both lines have values.
                guard !la[i].isNaN, !lb[i].isNaN else { i += 1; continue }
                var top: [CGPoint] = [], bottom: [CGPoint] = []
                while i < min(f.end + 1, la.count), !la[i].isNaN, !lb[i].isNaN {
                    top.append(CGPoint(x: f.x(i), y: y(la[i]))); bottom.append(CGPoint(x: f.x(i), y: y(lb[i]))); i += 1
                }
                var p = Path(); p.addLines(top + bottom.reversed()); p.closeSubpath()
                ctx.fill(p, with: .color(tc(hex).opacity(0.08)))
            }
        }
        for line in out.lines where !line.hidden {
            let v = line.values, color = tc(line.colorHex)
            let range = lo..<min(f.end + 1, v.count)
            switch line.style {
            case .histogram:
                let base = zeroY ?? y(0)
                let w = max(1, f.perBar * 0.6)
                for i in range where !v[i].isNaN {
                    let yy = y(v[i])
                    let c = line.colors.map { tc($0[i]) } ?? color
                    let r = CGRect(x: f.x(i) - w / 2, y: min(yy, base), width: w, height: max(1, abs(base - yy)))
                    ctx.fill(Path(r), with: .color(c))
                    if emphasis > 0 { ctx.stroke(Path(r), with: .color(T.textColor.opacity(0.55)), lineWidth: 0.8) }
                }
            case .dots:
                let r = max(1.2, min(2.5, f.perBar * 0.2)) + emphasis * 0.7
                for i in range where !v[i].isNaN {
                    ctx.fill(Path(ellipseIn: CGRect(x: f.x(i) - r, y: y(v[i]) - r, width: 2 * r, height: 2 * r)), with: .color(color))
                }
            case .line, .dashed, .stepped:
                var path = Path(); var started = false; var last = CGPoint.zero
                for i in range {
                    guard !v[i].isNaN else { started = false; continue }
                    let pt = CGPoint(x: f.x(i), y: y(v[i]))
                    if started {
                        if line.style == .stepped { path.addLine(to: CGPoint(x: pt.x, y: last.y)) }
                        path.addLine(to: pt)
                    } else { path.move(to: pt); started = true }
                    last = pt
                }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: line.width + emphasis, dash: line.style == .dashed ? [4, 3] : []))
            }
        }
    }

    /// Oscillator panes under the price chart, each with its own scale, guide levels and last-value tag.
    private func paneTop(_ plot: CGRect, _ panes: [CGFloat], _ k: Int) -> CGFloat {
        let above = min(panesAbove, panes.count)
        return k < above ? panes.prefix(k).reduce(0, +) : plot.maxY + panes[above..<min(k, panes.count)].reduce(0, +)
    }

    /// The price chart's layers back to front.
    private var layerKeys: [String] {
        Layers.resolve(layers, present: Layers.present(studies: studies, hasAverages: !averages.isEmpty, compares: compares.map(\.symbol)),
                       studies: studies)
    }

    private func drawLayer(_ key: String, ctx: GraphicsContext, clip: GraphicsContext, f: Frame, plot: CGRect) {
        switch key {
        case "volume": drawVolume(clip, f, plot)
        case "price": drawPrice(clip, f, plot)
        case "ma":
            for (k, ma) in averages.enumerated() where k < maLines.count && maLines[k].count == bars.count && maVisible(ma) {
                strokeLine(clip, maLines[k], f, color: tc(ma.colorHex), width: CGFloat(ma.width ?? 1.2) + (selectedSeries == "ma:\(ma.id)" ? 1.5 : 0),
                           base: nil, dashed: ma.dashed == true)
            }
        case "drawings": drawDrawings(clip, f, plot)
        default:
            if key.hasPrefix("cmp:"), let k = compares.firstIndex(where: { "cmp:\($0.symbol)" == key }) {
                let c = compares[k]
                guard k < compareLines.count, compareLines[k].count == bars.count, compareVisible(c.symbol) else { return }
                let line = compareLines[k]
                let cb = (f.start..<f.end).first { !line[$0].isNaN }.map { line[$0] }
                strokeLine(clip, line, f, color: tc(c.colorHex), width: selectedSeries == key ? 3.5 : 2, base: options.percent ? cb : nil)
            } else if let st = studies.first(where: { "st:\($0.id)" == key }), studyVisible(st) {
                if st.kind == .vpVisible || st.kind == .vpFixed {
                    drawProfiles(clip, st, f, plot)
                    drawPriorLevelTags(ctx, st, f, plot)
                } else if let out = overlayOutput(st, f), out.lines.first?.values.count == bars.count {
                    drawStudy(clip, out, f, y: { f.y($0) }, emphasis: selectedSeries == key ? 1.5 : 0)
                }
            }
        }
    }

    /// Volume (bottom 18% of plot).
    private func drawVolume(_ clip: GraphicsContext, _ f: Frame, _ plot: CGRect) {
        var maxVol = 0.0
        for i in f.start..<f.end { maxVol = max(maxVol, bars[i].volume) }
        let bodyW = max(f.perBar * 0.7, 1)
        if maxVol > 0, showVolume {
            var upV = Path(), dnV = Path()
            let vh = plot.height * 0.18
            for i in f.start..<f.end {
                let b = bars[i]
                let h = CGFloat(b.volume / maxVol) * vh
                let r = CGRect(x: f.x(i) - bodyW / 2, y: plot.maxY - h, width: bodyW, height: h)
                if b.close >= b.open { upV.addRect(r) } else { dnV.addRect(r) }
            }
            // Selected: stronger, each bar outlined.
            let sel = selectedSeries == "volume"
            let op = sel ? min(T.volOpacity + 0.3, 1) : T.volOpacity
            clip.fill(upV, with: .color(Color(hex: T.volUp).opacity(op)))
            clip.fill(dnV, with: .color(Color(hex: T.volDown).opacity(op)))
            if sel {
                clip.stroke(upV, with: .color(T.textColor.opacity(0.55)), lineWidth: 0.8)
                clip.stroke(dnV, with: .color(T.textColor.opacity(0.55)), lineWidth: 0.8)
            }
        }
    }


    private func drawPanes(_ ctx: GraphicsContext, _ f: Frame, _ plot: CGRect, _ panes: [CGFloat]) {
        guard !panes.isEmpty else { return }
        let font = Font.system(size: 10).monospacedDigit()
        for (k, st) in paneStudies.enumerated() where k < panes.count {
            let r = CGRect(x: plot.minX, y: paneTop(plot, panes, k), width: plot.width, height: panes[k])
            // The separator on the side facing the price chart.
            let sepY = k < panesAbove ? r.maxY : r.minY
            var sep = Path(); sep.move(to: CGPoint(x: 0, y: sepY)); sep.addLine(to: CGPoint(x: r.maxX + axisWidth, y: sepY))
            ctx.stroke(sep, with: .color(Color(hex: T.separator)), lineWidth: 1)
            var axis = Path(); axis.move(to: CGPoint(x: r.maxX, y: r.minY)); axis.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            ctx.stroke(axis, with: .color(Color(hex: T.axis)), lineWidth: 1)
            guard studyVisible(st), let out = studyOut[st.id], let first = out.lines.first, first.values.count == bars.count else { continue }
            // Scale: fixed (RSI 0–100) or fitted to the visible values.
            var lo = Double.infinity, hi = -Double.infinity
            if let fr = out.range { lo = fr.0; hi = fr.1 } else {
                for l in out.lines where !l.hidden { for i in f.start..<min(f.end, l.values.count) where !l.values[i].isNaN { lo = min(lo, l.values[i]); hi = max(hi, l.values[i]) } }
                if out.lines.contains(where: { $0.style == .histogram }) { lo = min(lo, 0); hi = max(hi, 0) }
                for lv in out.levels where lv > lo - (hi - lo) && lv < hi + (hi - lo) { lo = min(lo, lv); hi = max(hi, lv) }
                if !lo.isFinite || !hi.isFinite { continue }
                if hi <= lo { hi = lo + 1 }
                let pad = (hi - lo) * 0.08; lo -= pad; hi += pad
            }
            // Stretched on its axis (drag or pinch there; double-click / double-tap resets).
            let k = paneStretch?.id == st.id ? paneStretch!.k : (st.paneScale ?? 1)
            if k != 1 { let mid = (lo + hi) / 2, half = (hi - lo) / 2 * k; lo = mid - half; hi = mid + half }
            let top = r.minY + 6, bot = r.maxY - 4
            let yv: (Double) -> CGFloat = { v in bot - CGFloat((v - lo) / (hi - lo)) * (bot - top) }
            for lv in out.levels {
                var p = Path(); p.move(to: CGPoint(x: r.minX, y: yv(lv))); p.addLine(to: CGPoint(x: r.maxX, y: yv(lv)))
                ctx.stroke(p, with: .color(Color(hex: T.guide)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
            }
            if out.levelFill ?? (out.range != nil), out.levels.count >= 2 {
                var band = Path(); band.addRect(CGRect(x: r.minX, y: yv(out.levels.last!), width: r.width, height: yv(out.levels.first!) - yv(out.levels.last!)))
                ctx.fill(band, with: .color(tc(st.colorHex).opacity(0.05)))
            }
            var clip = ctx; clip.clip(to: Path(r))
            drawStudy(clip, out, f, y: yv, zeroY: yv(0), emphasis: selectedSeries == "st:\(st.id)" ? 1.5 : 0)
            // Axis labels: guide levels, or the scale's ends.
            let marks = out.levels.isEmpty ? [lo + (hi - lo) * 0.15, hi - (hi - lo) * 0.15] : out.levels
            for m in marks where yv(m) > r.minY + 8 && yv(m) < r.maxY - 6 {
                ctx.draw(Text(paneLabel(m, out.precision)).font(font).foregroundColor(T.textColor), at: CGPoint(x: r.maxX + 6, y: yv(m)), anchor: .leading)
            }
            if let lastLine = out.lines.first(where: { $0.style != .histogram && !$0.hidden }) ?? out.lines.first(where: { !$0.hidden }),
               let lv = lastLine.values.last(where: { !$0.isNaN }) {
                let yy = min(max(yv(lv), r.minY + 8), r.maxY - 8)
                ctx.fill(Path(CGRect(x: r.maxX, y: yy - 8, width: axisWidth, height: 16)), with: .color(tc(lastLine.colorHex)))
                ctx.draw(Text(paneLabel(lv, out.precision)).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.white),
                         at: CGPoint(x: r.maxX + 6, y: yy), anchor: .leading)
            }
        }
    }

    private func paneLabel(_ v: Double, _ precision: Int? = nil) -> String {
        if let p = precision { return String(format: "%.\(p)f", v) }
        let a = abs(v)
        if a == 0 { return "0" }
        if a >= 1e5 { return (v < 0 ? "-" : "") + compact(a) }
        if a >= 100 { return String(format: "%.0f", v) }
        if a >= 1 { return String(format: "%.2f", v) }
        return String(format: "%.4f", v)
    }

    /// Legend rows for overlays (inside the main legend) and one per pane.
    private func studyLegendRow(_ st: Study, index i: Int, onUp: (() -> Void)? = nil, onDown: (() -> Void)? = nil) -> some View {
        legendRow("st:\(st.id)", hidden: !studyVisible(st), onGear: { studySettings = st.id }, onRemove: { removeStudySafely(st.id) },
                  onUp: onUp, onDown: onDown) {
            Text(st.title).foregroundStyle(.secondary)
            if let out = ref.visibleVWAP[st.id]?.out ?? studyOut[st.id] {
                // A VWAP's legend shows the VWAP only, not each band.
                ForEach(Array((st.kind == .vwap ? Array(out.lines.prefix(1)) : out.lines.filter { !$0.hidden }).enumerated()), id: \.offset) { _, l in
                    let v = i < l.values.count ? l.values[i] : .nan
                    Text(v.isNaN ? "–" : out.precision.map { String(format: "%.\($0)f", v) } ?? (st.kind.overlay ? fmt(v) : paneLabel(v))).foregroundColor(tc(l.colorHex))
                }
                if let note = out.note { Text(note).foregroundStyle(.secondary).help(out.noteDetail ?? "") }
            }
        }
        .popover(isPresented: Binding(get: { studySettings == st.id }, set: { if !$0 { studySettings = nil } }), arrowEdge: .bottom) {
            #if os(iOS)
            NavigationStack {
                StudySettings(id: st.id).environment(store)
                    .navigationTitle(st.kind.rawValue).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { studySettings = nil } }
            }
            #else
            StudySettings(id: st.id).environment(store)
            #endif
        }
    }

    /// Drag the line above a pane to resize it.
    @ViewBuilder private func paneDividers(plot: CGRect, panes: [CGFloat], width: CGFloat) -> some View {
        ForEach(Array(paneStudies.enumerated()), id: \.element.id) { k, st in
            if k < panes.count {
                Color.clear
                    .frame(width: width, height: 7)
                    .contentShape(Rectangle())
                    .hoverCursor(true)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .local)
                        .onChanged { v in
                            let start = paneDrag?.id == st.id ? paneDrag!.start : panes[k]
                            // Above the price chart the handle is the pane's bottom edge, below it its top edge.
                            let dh = k < panesAbove ? v.translation.height : -v.translation.height
                            paneDrag = (st.id, start, min(max(start + dh, 40), 600))
                        }
                        .onEnded { _ in
                            if let p = paneDrag, paneEditable { store.setPaneHeight(p.id, Double(p.height)) }
                            paneDrag = nil
                        })
                    .offset(y: paneTop(plot, panes, k) + (k < panesAbove ? panes[k] : 0) - 3)
                    .help("Drag to resize")
            }
        }
    }

    @ViewBuilder private func paneLegends(plot: CGRect, panes: [CGFloat]) -> some View {
        if !panes.isEmpty, let f = frame(plot), !bars.isEmpty {
            let i: Int = {
                if let h = hover, h.x < plot.maxX { return min(max(f.index(atX: h.x), 0), bars.count - 1) }
                return bars.count - 1
            }()
            // Positions in the whole stack, the price chart included: any pane can move past it.
            let n = paneStudies.count + 1
            ForEach(Array(paneStudies.enumerated()), id: \.element.id) { k, st in
                let pos = k < panesAbove ? k : k + 1
                studyLegendRow(st, index: i,
                               onUp: pos > 0 && paneEditable ? { withAnimation(.easeInOut(duration: 0.2)) { store.movePane(st.id, by: -1) } } : nil,
                               onDown: pos < n - 1 && paneEditable ? { withAnimation(.easeInOut(duration: 0.2)) { store.movePane(st.id, by: 1) } } : nil)
                    .font(.system(size: 11).monospacedDigit())
                    .padding(.leading, 8 + legendInset(top: paneTop(plot, panes, k) + 3, height: 18))
                    .offset(y: paneTop(plot, panes, k) + 3)
            }
        }
    }

    /// The price series in the chosen chart type. Close-only feeds are always a line.
    private func drawPrice(_ ctx: GraphicsContext, _ f: Frame, _ plot: CGRect) {
        let st = T.apply(style)
        let type: ChartType = closeOnly && !st.type.usesLine ? .line : st.type
        let range = f.start..<f.end
        let w = max(f.perBar * CGFloat(st.thickness), 1)
        let up = tc(st.upColor), dn = tc(st.downColor), lineC = tc(st.lineColor)
        let lw = CGFloat(st.lineWidth)

        func linePath(_ v: (Int) -> Double, step: Bool = false) -> Path {
            var p = Path(); var last: CGPoint?
            for i in max(f.start - 1, 0)..<min(f.end + 1, bars.count) {
                let pt = CGPoint(x: f.x(i), y: f.y(v(i)))
                if let l = last { if step { p.addLine(to: CGPoint(x: pt.x, y: l.y)) }; p.addLine(to: pt) } else { p.move(to: pt) }
                last = pt
            }
            return p
        }
        func closed(_ p: Path, to y: CGFloat) -> Path {
            var a = p
            let lo = max(f.start - 1, 0), hi = min(f.end, bars.count - 1)
            guard hi >= lo else { return a }
            a.addLine(to: CGPoint(x: f.x(hi), y: y)); a.addLine(to: CGPoint(x: f.x(lo), y: y)); a.closeSubpath()
            return a
        }

        switch type {
        case .candles, .hollow, .heikinAshi, .volumeCandles:
            let src = type == .heikinAshi ? HeikinAshiCache.bars(bars) : bars
            let maxV = type == .volumeCandles ? max(range.map { bars[$0].volume }.max() ?? 0, 1) : 1
            // Group by color so each part is one fill or stroke per color.
            var bodies: [String: Path] = [:], hollowBodies: [String: Path] = [:], borders: [String: Path] = [:], wicks: [String: Path] = [:]
            for i in range {
                let b = src[i], x = f.x(i)
                let isUp = b.close >= b.open
                var bw = w
                if type == .volumeCandles { bw = max(1, f.perBar * 0.95 * CGFloat(0.15 + 0.85 * bars[i].volume / maxV)) }
                let y1 = f.y(b.open), y2 = f.y(b.close)
                let body = CGRect(x: x - bw / 2, y: min(y1, y2), width: bw, height: max(abs(y1 - y2), 1))
                if type == .hollow {
                    // Hollow when it closed above its open; colored by the change from the previous close.
                    let c = i > 0 && b.close < src[i - 1].close ? st.downColor : st.upColor
                    if st.showWick { wicks[c, default: Path()].move(to: CGPoint(x: x, y: f.y(b.high))); wicks[c]!.addLine(to: CGPoint(x: x, y: f.y(b.low))) }
                    if isUp { hollowBodies[c, default: Path()].addRect(body) } else { bodies[c, default: Path()].addRect(body) }
                    continue
                }
                if st.showWick {
                    let c = isUp ? st.upWick : st.downWick
                    wicks[c, default: Path()].move(to: CGPoint(x: x, y: f.y(b.high))); wicks[c]!.addLine(to: CGPoint(x: x, y: f.y(b.low)))
                }
                if st.showBody { bodies[isUp ? st.upBody : st.downBody, default: Path()].addRect(body) }
                if st.showBorder { borders[isUp ? st.upBorder : st.downBorder, default: Path()].addRect(body) }
            }
            for (c, p) in wicks { ctx.stroke(p, with: .color(tc(c)), lineWidth: 1) }
            for (c, p) in bodies { ctx.fill(p, with: .color(tc(c))) }
            for (c, p) in hollowBodies { ctx.fill(p, with: .color(paper)); ctx.stroke(p, with: .color(tc(c)), lineWidth: 1) }
            for (c, p) in borders { ctx.stroke(p, with: .color(tc(c)), lineWidth: 1) }
        case .bars, .highLow:
            var upP = Path(), dnP = Path()
            let tick = max(min(w / 2, 6), 1)
            for i in range {
                let b = bars[i], x = f.x(i)
                var p = Path()
                p.move(to: CGPoint(x: x, y: f.y(b.high))); p.addLine(to: CGPoint(x: x, y: f.y(b.low)))
                if type == .bars {
                    p.move(to: CGPoint(x: x - tick, y: f.y(b.open))); p.addLine(to: CGPoint(x: x, y: f.y(b.open)))
                    p.move(to: CGPoint(x: x, y: f.y(b.close))); p.addLine(to: CGPoint(x: x + tick, y: f.y(b.close)))
                }
                if b.close >= b.open { upP.addPath(p) } else { dnP.addPath(p) }
            }
            let bw: CGFloat = type == .highLow ? max(min(w, 4), 1.5) : (f.perBar > 6 ? 1.5 : 1)
            // Black and white: both in the line color; the open/close ticks show the direction, as on paper charts.
            ctx.stroke(upP, with: .color(st.monoBars ? lineC : up), lineWidth: bw)
            ctx.stroke(dnP, with: .color(st.monoBars ? lineC : dn), lineWidth: bw)
        case .columns:
            var upP = Path(), dnP = Path()
            for i in range {
                let b = bars[i], y = f.y(b.close)
                let r = CGRect(x: f.x(i) - w / 2, y: y, width: w, height: max(plot.maxY - y, 1))
                if i == 0 || b.close >= bars[i - 1].close { upP.addRect(r) } else { dnP.addRect(r) }
            }
            ctx.fill(upP, with: .color(up.opacity(0.7))); ctx.fill(dnP, with: .color(dn.opacity(0.7)))
        case .line, .lineMarkers, .step:
            ctx.stroke(linePath({ bars[$0].close }, step: type == .step), with: .color(lineC), lineWidth: lw)
            if type == .lineMarkers {
                let r = max(1.5, min(3, f.perBar * 0.25))
                for i in range { ctx.fill(Path(ellipseIn: CGRect(x: f.x(i) - r, y: f.y(bars[i].close) - r, width: 2 * r, height: 2 * r)), with: .color(lineC)) }
            }
        case .area:
            let p = linePath { bars[$0].close }
            ctx.fill(closed(p, to: plot.maxY), with: .linearGradient(Gradient(colors: [lineC.opacity(st.areaOpacity * 2), lineC.opacity(st.areaOpacity * 0.2)]),
                                                                       startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
            ctx.stroke(p, with: .color(lineC), lineWidth: lw)
        case .hlcArea:
            let hi = linePath { bars[$0].high }, lo = linePath { bars[$0].low }, cl = linePath { bars[$0].close }
            ctx.fill(closed(hi, to: plot.maxY), with: .color(up.opacity(st.areaOpacity)))
            ctx.fill(closed(lo, to: plot.maxY), with: .color(paper))
            ctx.fill(closed(lo, to: plot.maxY), with: .color(dn.opacity(st.areaOpacity * 0.5)))
            ctx.stroke(hi, with: .color(up), lineWidth: 1); ctx.stroke(lo, with: .color(dn), lineWidth: 1)
            ctx.stroke(cl, with: .color(lineC), lineWidth: lw)
        case .baseline:
            // Green above the base level, red below; the level is a share of the visible range.
            let baseY = plot.minY + plot.height * CGFloat(1 - st.baselineLevel)
            let p = linePath { bars[$0].close }
            // Black and white: one line in the line color, a gray fill above the level and a lighter one below.
            let above: (Color, Double) = st.monoBars ? (Color(hex: T.guide), st.areaOpacity) : (up, st.areaOpacity)
            let below: (Color, Double) = st.monoBars ? (Color(hex: T.guide), st.areaOpacity * 0.4) : (dn, st.areaOpacity)
            for (fill, rect) in [(above, CGRect(x: plot.minX, y: plot.minY, width: plot.width, height: baseY - plot.minY)),
                                 (below, CGRect(x: plot.minX, y: baseY, width: plot.width, height: plot.maxY - baseY))] {
                var c = ctx; c.clip(to: Path(rect))
                c.fill(closed(p, to: baseY), with: .color(fill.0.opacity(fill.1)))
                if !st.monoBars { c.stroke(p, with: .color(fill.0), lineWidth: lw) }
            }
            if st.monoBars { ctx.stroke(p, with: .color(lineC), lineWidth: lw) }
            var b = Path(); b.move(to: CGPoint(x: plot.minX, y: baseY)); b.addLine(to: CGPoint(x: plot.maxX, y: baseY))
            ctx.stroke(b, with: .color(Color(hex: T.guide)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }

    private func strokeLine(_ ctx: GraphicsContext, _ line: [Double], _ f: Frame, color: Color, width: CGFloat, base: Double?, dashed: Bool = false) {
        var path = Path(); var started = false
        for i in max(f.start - 1, 0)..<min(f.end + 1, line.count) where !line[i].isNaN {
            let pt = CGPoint(x: f.x(i), y: f.y(line[i], base: base))
            if started { path.addLine(to: pt) } else { path.move(to: pt); started = true }
        }
        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dashed ? [5, 3] : []))
    }

    /// Date labels along the bottom, years, months, days or times depending on zoom.
    /// Calendar for chart times: the chosen zone intraday; daily and longer bars in exchange time, so each keeps
    /// its session's date.
    private var chartCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = interval.isIntraday ? ChartTimeZone.zone(store.chartTimeZone, symbol: symbol) : ChartTimeZone.exchangeZone(symbol)
        return c
    }

    private func drawTimeAxis(_ ctx: GraphicsContext, _ f: Frame, _ plot: CGRect, _ color: Color) {
        let cal = chartCalendar
        let tz = cal.timeZone
        let second = secondZone
        // Boundary level of bar i vs bar i-1: 4 year, 3 month, 2 day, 1 hour, 0 none.
        func level(_ i: Int) -> Int {
            guard i > 0 else { return 4 }
            let a = bars[i - 1].time, b = bars[i].time
            if cal.component(.year, from: a) != cal.component(.year, from: b) { return 4 }
            if cal.component(.month, from: a) != cal.component(.month, from: b) { return 3 }
            if !cal.isDate(a, inSameDayAs: b) { return 2 }
            if cal.component(.hour, from: a) != cal.component(.hour, from: b) { return 1 }
            return 0
        }
        // Only the bars actually in view count (the frame's range can reach past the plot's edges).
        let lo = max(f.start, f.index(atX: plot.minX)), hi = min(f.end, f.index(atX: plot.maxX) + 1)
        let range = lo..<max(lo, hi)
        let levels = range.map(level)
        let minGap: CGFloat = 60
        // The finest level whose labels all fit. If none fit (a narrow chart), the coarsest level with at least two
        // boundaries in view, thinned by the gap check below: a few months on a phone still get month labels.
        var chosen: Int?
        for L in 0...4 {
            let n = levels.filter { $0 >= L }.count
            if n > 0, plot.width / CGFloat(n) >= minGap { chosen = L; break }
        }
        var shown = chosen ?? (2...4).reversed().first { L in levels.filter { $0 >= L }.count >= 2 } ?? 2
        // Too many months for one label each, but a few years: label every 2nd, 3rd or 6th month (Jan is the year),
        // rather than dropping to years only.
        var monthStep = 1
        if shown == 4 {
            let months = levels.filter { $0 >= 3 }.count
            if let step = [2, 3, 6].first(where: { plot.width / (CGFloat(months) / CGFloat($0)) >= minGap }), months >= 2 {
                shown = 3; monthStep = step
            }
        }
        var lastX = -CGFloat.infinity
        for (k, i) in range.enumerated() where levels[k] >= shown {
            if levels[k] == 3, monthStep > 1, (cal.component(.month, from: bars[i].time) - 1) % monthStep != 0 { continue }
            let x = f.x(i)
            guard x - lastX >= minGap, x > plot.minX + 16, x < plot.maxX - 16 else { continue }
            let d = bars[i].time
            var style = Date.FormatStyle.dateTime; style.timeZone = tz
            let text: String = switch levels[k] {
                case 4: d.formatted(style.year())
                case 3: d.formatted(style.month(.abbreviated))
                case 2: d.formatted(style.day())
                default: d.formatted(style.hour(.twoDigits(amPM: .omitted)).minute())
            }
            ctx.draw(Text(text).font(.system(size: 11, weight: levels[k] >= 4 ? .semibold : .regular)).foregroundColor(color),
                     at: CGPoint(x: x, y: plot.maxY + (second == nil ? timeAxisHeight / 2 : 11)))
            if let second {
                // The same moment where you are, smaller and muted.
                var ls = Date.FormatStyle.dateTime; ls.timeZone = second
                ctx.draw(Text(d.formatted(ls.hour(.twoDigits(amPM: .omitted)).minute())).font(.system(size: 9.5)).foregroundColor(color.opacity(0.6)),
                         at: CGPoint(x: x, y: plot.maxY + 26))
            }
            lastX = x
        }
    }

    private static let markerR: CGFloat = 8

    /// Earnings data for marker colors and the upcoming-earnings marker. Only for symbols that have E/D events
    /// (stocks); FinancialsProvider caches per symbol.
    private func appeared() {
        // Debug hook for window captures: CHARTIZER_POPOVER=ma opens the moving-average settings, or an indicator's
        // short name (RSI, MACD…) opens its settings, a few seconds after launch.
        if let p = ProcessInfo.processInfo.environment["CHARTIZER_POPOVER"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                #if os(macOS)
                // In a window of its own, which window captures can find (a popover of a hidden copy isn't drawn).
                let content: AnyView
                switch p {
                case "style": content = AnyView(ChartStyleSettings())
                case "timezone": content = AnyView(TimeZonePicker(symbol: symbol).frame(width: 340, height: 440))
                case "grid": content = AnyView(GridPanel(windowID: store.liveWindow))
                case "ma": content = AnyView(ScrollView { MovingAverageEditor() }.frame(height: 620))
                default:
                    if let st = studies.first(where: { $0.kind.short.lowercased() == p.lowercased() }) {
                        content = AnyView(StudySettings(id: st.id))
                    } else {
                        content = AnyView(Text("No \(p)"))
                    }
                }
                let w = NSWindow(contentViewController: NSHostingController(rootView: content.environment(store)))
                w.title = "Settings preview"; w.isReleasedWhenClosed = false; w.orderFront(nil)
                debugPreviewWindows.append(w)
                #else
                if p == "ma" { showMASettings = true } else { studySettings = studies.first { $0.kind.short.lowercased() == p.lowercased() }?.id }
                #endif
            }
        }
        recompute(); installScrollMonitor(); watchMenus()
        restoreZoom()
        // The plot's width is known after the first layout.
        DispatchQueue.main.async { restoreZoom() }
    }

    private func netVolumeReady() {
        if studies.contains(where: { $0.kind == .netVolume }) { recompute() }
    }

    private func autoScaleChanged(_ auto: Bool) {
        if auto {
            manualRange = nil
            if savedPriceScale != nil { onPriceScaleChange(nil) }
            return
        }
        let noRange: Bool = manualRange == nil
        let noSaved: Bool = savedPriceScale == nil
        if noRange && noSaved { manualRange = ref.lastRange }
    }

    /// The chart itself, in one Canvas (timed with CHARTIZER_FRAME_BENCH).
    private func chartCanvas(plot: CGRect, panes: [CGFloat]) -> some View {
        Canvas(rendersAsynchronously: false) { (ctx: inout GraphicsContext, _: CGSize) in
            ChartCaptures.shared.timed { draw(ctx, plot: plot, panes: panes) }
        }
    }

    /// Lets window captures draw this chart's canvas offscreen (ChartCaptures): the same `draw`, at the view's size.
    private func registerCapture(_ c: CaptureSize) {
        let view = self
        ChartCaptures.shared.set(ref) { (scale: CGFloat) -> (image: CGImage, frame: CGRect)? in
            let canvas = Canvas(rendersAsynchronously: false) { ctx, _ in ChartCaptures.shared.timed { view.draw(ctx, plot: c.plot, panes: c.panes) } }
                .frame(width: c.size.width, height: c.size.height)
                .background(paper)
                .environment(\.colorScheme, T.dark ? .dark : .light)
            let r = ImageRenderer(content: canvas)
            r.scale = scale
            guard let img = r.cgImage else { return nil }
            return (img, CGRect(origin: view.globalOrigin, size: c.size))
        }
    }

    private func tearDown() {
        ChartCaptures.shared.remove(ref)
        ref.menuObservers.forEach { NotificationCenter.default.removeObserver($0) }; ref.menuObservers = []
        #if os(macOS)
        if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
        if pointer { NSCursor.pop(); pointer = false }
        #endif
    }

    private func loadFinancials() async {
        guard fin == nil, !symbol.isEmpty, !events.isEmpty else { return }
        fin = try? await FinancialsProvider.shared.load(symbol)
        // Leave room past the last candle so the next earnings date shows.
        if let next = fin?.nextEarnings, rightOffset == homeOffset, !bars.isEmpty {
            let ahead = index(of: next) - Double(bars.count - 1)
            if ahead > 0, ahead < visibleCount * 0.3 { rightOffset = min(homeOffset, -(ahead + 3)) }
        }
    }

    /// Screen positions of every E / D marker (past events stacked above the time axis, plus the next earnings date).
    /// E / D bubbles along the bottom of the plot. Bubbles that would overlap (same bar, or bars a few pixels apart
    /// at this zoom) stack upwards, each still centered on its own bar, so every one stays fully visible and clickable.
    private func markerSpots(_ f: Frame, _ plot: CGRect) -> [EventPop] {
        var items: [EventMarkers.Item] = []
        for (i, evs) in eventIdx where i >= f.start && i < f.end {
            for e in evs {
                let kind: EventDetailView.Kind = e.kind == .dividend ? .dividend : .earnings
                items.append(EventMarkers.Item(x: Double(f.x(i)), kind: kind, value: e.value, estimate: e.estimate, time: e.time))
            }
        }
        if let next = fin?.nextEarnings, let last = bars.last, next > last.time {
            let x = f.x(index(of: next))
            if x > plot.minX, x < plot.maxX {
                items.append(EventMarkers.Item(x: Double(x), kind: .upcoming, value: nil, estimate: nil, time: next))
            }
        }
        let spots = EventMarkers.layout(items, quarterly: fin?.quarterly ?? [], plotMaxY: Double(plot.maxY), r: Double(Self.markerR))
        return spots.map { (s: EventMarkers.Spot) -> EventPop in
            let e = items[s.index]
            return EventPop(kind: e.kind, date: e.time, amount: e.value, anchor: CGPoint(x: e.x, y: s.y), color: markerColor(s.tone))
        }
    }

    private func markerColor(_ t: EventMarkers.Tone) -> Color {
        switch t {
        case .blue: return toolBlue
        case .up: return tc(Palette.up)
        case .down: return tc(Palette.down)
        case .gray: return tc(Palette.gray)
        case .guide: return Color(hex: T.guide)
        }
    }

    /// The event's card: above its bubble, outlined in the bubble's color, with a tail pointing at it. It stays
    /// inside the price plot; near an edge the card shifts and the tail stays on the bubble.
    @ViewBuilder private func eventCard(_ p: EventPop, plot: CGRect) -> some View {
        let w = cardSize.width, h = cardSize.height, tail: CGFloat = 7
        let x = min(max(p.anchor.x - w / 2, plot.minX + 4), max(plot.maxX - w - 4, plot.minX + 4))
        let y = max(p.anchor.y - Self.markerR - 4 - tail - h, plot.minY + 4)
        let tailX = min(max(p.anchor.x - x, 14), w - 14)
        EventDetailView(kind: p.kind, date: p.date, symbol: symbol, amount: p.amount, accent: p.color)
            .fixedSize()
            .background(EventCardShape(tailX: tailX, tail: tail).fill(paper).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
            .overlay(EventCardShape(tailX: tailX, tail: tail).stroke(p.color, lineWidth: 1.5))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
            .contentShape(Rectangle())
            .onTapGesture {}                    // clicks inside the card don't reach the chart
            .offset(x: x, y: y)
            .transition(.opacity)
    }

    /// The bubble nearest the point (not the one drawn on top), within reach: the bubble, or a finger's width on a phone.
    private func marker(at p: CGPoint, _ f: Frame, _ plot: CGRect) -> EventPop? {
        let reach: CGFloat = Platform.isPhone ? 22 : Self.markerR + 2
        let spots = markerSpots(f, plot)
        let pts = spots.map { (m: EventPop) -> (x: Double, y: Double) in (Double(m.anchor.x), Double(m.anchor.y)) }
        return EventMarkers.hit(pts, (Double(p.x), Double(p.y)), reach: Double(reach)).map { spots[$0] }
    }

    private func drawEvents(_ ctx: GraphicsContext, _ f: Frame, _ plot: CGRect) {
        let spots = markerSpots(f, plot)
        let hot: EventPop? = hover.flatMap { marker(at: $0, f, plot) }
        for m in spots where m != hot { drawBubble(ctx, m, scale: 1) }
        // The bubble under the cursor: larger, ringed, on top, with what it is.
        guard let m = hot else { return }
        let r: CGFloat = Self.markerR * 1.15 + 2.5
        let ring = CGRect(x: m.anchor.x - r, y: m.anchor.y - r, width: 2 * r, height: 2 * r)
        ctx.stroke(Path(ellipseIn: ring), with: .color(m.color.opacity(0.45)), lineWidth: 2)
        drawBubble(ctx, m, scale: 1.15)
        let day = OptionDays.label(m.date)
        let what: String
        switch m.kind {
        case .dividend: what = "Dividend · ex " + day
        case .upcoming: what = "Next earnings · " + day
        case .earnings: what = "Earnings · " + day
        }
        let label = ctx.resolve(Text(what).font(.system(size: 10, weight: .medium)).foregroundColor(.white))
        let sz = label.measure(in: CGSize(width: 300, height: 30))
        var tip = CGRect(x: m.anchor.x - sz.width / 2 - 6, y: m.anchor.y - r - sz.height - 8, width: sz.width + 12, height: sz.height + 4)
        tip.origin.x = min(max(tip.minX, plot.minX + 2), plot.maxX - tip.width - 2)
        ctx.fill(Path(roundedRect: tip, cornerRadius: 4), with: .color(m.color))
        ctx.draw(label, at: CGPoint(x: tip.midX, y: tip.midY))
    }

    private func drawBubble(_ ctx: GraphicsContext, _ m: EventPop, scale: CGFloat) {
        let r: CGFloat = Self.markerR * scale
        let box = CGRect(x: m.anchor.x - r, y: m.anchor.y - r, width: 2 * r, height: 2 * r)
        ctx.fill(Path(ellipseIn: box), with: .color(paper))
        if m.kind == .upcoming {
            ctx.stroke(Path(ellipseIn: box), with: .color(m.color), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
        } else {
            ctx.stroke(Path(ellipseIn: box), with: .color(m.color), lineWidth: 1.5)
        }
        let letter = m.kind == .dividend ? "D" : "E"
        ctx.draw(Text(letter).font(.system(size: 9 * scale, weight: .bold)).foregroundColor(m.color), at: m.anchor)
    }

    // MARK: User drawings

    private func point(_ p: ChartPoint, _ f: Frame) -> CGPoint { CGPoint(x: f.x(index(of: p.time)), y: f.y(p.price)) }

    private func handles(_ d: Drawing, _ f: Frame) -> [CGPoint] {
        var pts = [point(d.a, f), point(d.b, f)]
        if let c = d.c { pts.append(point(c, f)) }
        return pts
    }

    private func line(_ a: CGPoint, _ b: CGPoint) -> Path { var p = Path(); p.move(to: a); p.addLine(to: b); return p }

    /// The hit-testable outline of a drawing.
    private func outline(_ d: Drawing, _ f: Frame, _ plot: CGRect) -> Path {
        let a = point(d.a, f), b = point(d.b, f)
        switch d.tool {
        case .trendLine: return line(a, b)
        case .ray:
            let dx = b.x - a.x, dy = b.y - a.y
            if abs(dx) < 0.001 { return line(a, CGPoint(x: a.x, y: dy >= 0 ? plot.maxY : plot.minY)) }
            let tx = dx > 0 ? plot.maxX : plot.minX
            return line(a, CGPoint(x: tx, y: a.y + dy * (tx - a.x) / dx))
        case .horizontalLine: return line(CGPoint(x: plot.minX, y: a.y), CGPoint(x: plot.maxX, y: a.y))
        case .horizontalRay: return line(a, CGPoint(x: plot.maxX, y: a.y))
        case .verticalLine: return line(CGPoint(x: a.x, y: plot.minY), CGPoint(x: a.x, y: plot.maxY))
        case .parallelChannel:
            var p = line(a, b)
            if let c = d.c {
                let off = point(c, f).y - (a.y + (b.y - a.y) * (point(c, f).x - a.x) / max(b.x - a.x, 0.001))
                p.addPath(line(CGPoint(x: a.x, y: a.y + off), CGPoint(x: b.x, y: b.y + off)))
            }
            return p
        case .rectangle, .priceRange, .fibRetracement:
            return Path(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
        case .longPosition, .shortPosition:
            let s = d.c.map { point($0, f) } ?? a
            let top = min(b.y, s.y), bottom = max(b.y, s.y)
            return Path(CGRect(x: a.x, y: top, width: max(b.x - a.x, 1), height: bottom - top))
        }
    }

    private func drawDrawings(_ ctx: GraphicsContext, _ f: Frame, _ plot: CGRect) {
        // Range labels are placed last, around every other drawing's label and each other (selected one first,
        // so it keeps its preferred spot).
        let boxes = LabelBoxes()
        // The legend in the top-left corner (symbol, OHLC, indicator rows) is a box to keep clear too.
        let inset = legendInset(top: plot.minY + 8, height: mainLegendHeight)
        boxes.add(CGRect(x: plot.minX + 8 + inset, y: plot.minY + 8, width: mainLegendWidth, height: mainLegendHeight))
        // The floating drawing tools over the left edge (Mac), in this chart's coordinates.
        if legendClearance != .zero {
            boxes.add(legendClearance.offsetBy(dx: -globalOrigin.x, dy: -globalOrigin.y))
        }
        let ranges = drawings.filter { $0.tool == .priceRange }.sorted { ($0.id == selected ? 0 : 1) < ($1.id == selected ? 0 : 1) }
        for d in drawings where d.tool != .priceRange { render(d, ctx, f, plot, preview: false, boxes: boxes) }
        for d in ranges { render(d, ctx, f, plot, preview: false, boxes: boxes) }
        // Preview while placing points.
        if let tool = activeTool, let first = pending.first, let h = hover {
            let cur = chartPoint(h, f)
            var d = Drawing(tool: tool, a: first, b: pending.count > 1 ? pending[1] : cur)
            if tool == .parallelChannel && pending.count > 1 { d.c = cur }
            if tool == .longPosition || tool == .shortPosition {
                d.c = ChartPoint(time: d.b.time, price: d.a.price - (d.b.price - d.a.price) / 2)
            }
            render(d, ctx, f, plot, preview: true, boxes: boxes)
        } else if activeTool != nil {
            // Touch (no pointer to preview with): mark the points placed so far.
            for p in pending {
                let q = point(p, f)
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10)), with: .color(.accentColor))
            }
        }
    }

    private func label(_ ctx: GraphicsContext, _ text: String, at p: CGPoint, color: Color, anchor: UnitPoint = .center,
                       boxes: LabelBoxes? = nil) {
        let t = ctx.resolve(Text(text).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(color))
        if let boxes {
            let sz = t.measure(in: CGSize(width: 1000, height: 40))
            boxes.add(CGRect(x: p.x - sz.width * anchor.x, y: p.y - sz.height * anchor.y, width: sz.width, height: sz.height))
        }
        ctx.draw(t, at: p, anchor: anchor)
    }

    private func render(_ d: Drawing, _ ctx: GraphicsContext, _ f: Frame, _ plot: CGRect, preview: Bool, boxes: LabelBoxes = LabelBoxes()) {
        let c = tc(d.colorHex)
        let isSel = d.id == selected
        let width: CGFloat = isSel ? 2.2 : 1.4
        let style = preview ? StrokeStyle(lineWidth: 1.4, dash: [5, 3]) : StrokeStyle(lineWidth: width)
        let a = point(d.a, f), b = point(d.b, f)
        switch d.tool {
        case .fibRetracement:
            let x0 = min(a.x, b.x), x1 = plot.maxX
            var prevY: CGFloat?
            for (lvl, hex) in fibLevels {
                let price = d.b.price + (d.a.price - d.b.price) * lvl
                let y = f.y(price)
                if let py = prevY {
                    ctx.fill(Path(CGRect(x: x0, y: min(py, y), width: x1 - x0, height: abs(y - py))),
                             with: .color(tc(hex).opacity(0.08)))
                }
                ctx.stroke(line(CGPoint(x: x0, y: y), CGPoint(x: x1, y: y)), with: .color(tc(hex)), style: style)
                label(ctx, "\(String(format: "%g", lvl)) (\(fmt(price)))", at: CGPoint(x: x0 - 4, y: y), color: tc(hex), anchor: .trailing, boxes: boxes)
                prevY = y
            }
            ctx.stroke(line(a, b), with: .color(Color(hex: T.guide)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        case .priceRange:
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            let up = d.b.price >= d.a.price
            let col = up ? toolBlue : tc(Palette.down)
            ctx.fill(Path(r), with: .color(col.opacity(0.12)))
            ctx.stroke(line(CGPoint(x: r.midX, y: a.y), CGPoint(x: r.midX, y: b.y)), with: .color(col), style: style)
            ctx.stroke(line(CGPoint(x: a.x, y: r.midY), CGPoint(x: b.x, y: r.midY)), with: .color(col), style: style)
            let dp = d.b.price - d.a.price
            let nb = safeInt((index(of: d.b.time) - index(of: d.a.time)).rounded())
            let text = "\(fmt(dp)) (\(pct(dp / d.a.price * 100)))  \(nb) bars · \(Elapsed.format(d.b.time.timeIntervalSince(d.a.time), intraday: interval.isIntraday))"
            let t = ctx.resolve(Text(text).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(.white))
            let w = t.measure(in: CGSize(width: 1000, height: 40)).width + 12, h: CGFloat = 20
            // Preferred: past the end the range points to; then the other end, then inside the box, then stepped
            // further out, always inside the plot and clear of other labels and range boxes.
            let near = up ? r.minY - 2 - h : r.maxY + 2, far = up ? r.maxY + 2 : r.minY - 2 - h
            var ys = [near, far, up ? r.minY + 4 : r.maxY - 4 - h]
            // Then stepped up and down from each end, nearest first.
            for k in 1...24 { for base in [near, far] { ys.append(base - CGFloat(k) * (h + 3)); ys.append(base + CGFloat(k) * (h + 3)) } }
            let xs = [r.midX - w / 2, r.minX, r.maxX - w]
            let inner = plot.insetBy(dx: 2, dy: 2)
            func fit(_ x: CGFloat, _ y: CGFloat) -> CGRect {
                CGRect(x: min(max(x, inner.minX), inner.maxX - w), y: min(max(y, inner.minY), inner.maxY - h), width: w, height: h)
            }
            let box = ys.lazy.flatMap { y in xs.lazy.map { fit($0, y) } }.first { !boxes.hits($0) }
                ?? ys.flatMap { y in xs.map { fit($0, y) } }.min { boxes.overlap($0) < boxes.overlap($1) } ?? fit(xs[0], near)
            boxes.add(box)
            ctx.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(col))
            ctx.draw(t, at: CGPoint(x: box.midX, y: box.midY))
        case .longPosition, .shortPosition:
            let stop = d.c ?? d.a
            let s = point(stop, f)
            let x1 = max(b.x, a.x + 40)
            let tgt = CGRect(x: a.x, y: min(a.y, b.y), width: x1 - a.x, height: abs(b.y - a.y))
            let stp = CGRect(x: a.x, y: min(a.y, s.y), width: x1 - a.x, height: abs(s.y - a.y))
            ctx.fill(Path(tgt), with: .color(tc(Palette.up).opacity(0.2)))
            ctx.fill(Path(stp), with: .color(tc(Palette.down).opacity(0.2)))
            ctx.stroke(line(CGPoint(x: a.x, y: a.y), CGPoint(x: x1, y: a.y)), with: .color(Color(hex: T.guide)), style: style)
            let reward = abs(d.b.price - d.a.price), risk = abs(stop.price - d.a.price)
            let rr = risk > 0 ? reward / risk : 0
            label(ctx, "Target \(fmt(d.b.price)) (\(pct((d.b.price / d.a.price - 1) * 100)))",
                  at: CGPoint(x: (a.x + x1) / 2, y: b.y + (b.y < a.y ? -10 : 10)), color: tc(Palette.up), boxes: boxes)
            label(ctx, "Stop \(fmt(stop.price)) (\(pct((stop.price / d.a.price - 1) * 100)))",
                  at: CGPoint(x: (a.x + x1) / 2, y: s.y + (s.y > a.y ? 10 : -10)), color: tc(Palette.down), boxes: boxes)
            label(ctx, "\(d.tool == .longPosition ? "Long" : "Short")  R:R \(String(format: "%.2f", rr))",
                  at: CGPoint(x: (a.x + x1) / 2, y: a.y - 9), color: T.textColor, boxes: boxes)
        case .rectangle:
            let p = outline(d, f, plot)
            ctx.fill(p, with: .color(c.opacity(0.12)))
            ctx.stroke(p, with: .color(c), style: style)
        case .parallelChannel:
            let p = outline(d, f, plot)
            if let cc = d.c {
                let cp = point(cc, f)
                let off = cp.y - (a.y + (b.y - a.y) * (cp.x - a.x) / max(b.x - a.x, 0.001))
                var fill = Path()
                fill.move(to: a); fill.addLine(to: b)
                fill.addLine(to: CGPoint(x: b.x, y: b.y + off)); fill.addLine(to: CGPoint(x: a.x, y: a.y + off)); fill.closeSubpath()
                ctx.fill(fill, with: .color(c.opacity(0.1)))
                ctx.stroke(line(CGPoint(x: a.x, y: a.y + off / 2), CGPoint(x: b.x, y: b.y + off / 2)),
                           with: .color(c.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            ctx.stroke(p, with: .color(c), style: style)
        case .horizontalRay, .horizontalLine:
            ctx.stroke(outline(d, f, plot), with: .color(c), style: style)
            label(ctx, fmt(d.a.price), at: CGPoint(x: plot.maxX - 4, y: a.y - 9), color: c, anchor: .trailing, boxes: boxes)
        default:
            ctx.stroke(outline(d, f, plot), with: .color(c), style: style)
        }
        if isSel {
            for q in handles(d, f) {
                let r = CGRect(x: q.x - 4.5, y: q.y - 4.5, width: 9, height: 9)
                ctx.fill(Path(ellipseIn: r), with: .color(paper))
                ctx.stroke(Path(ellipseIn: r), with: .color(toolBlue), lineWidth: 1.5)
            }
        }
    }

    private func hitTest(_ d: Drawing, _ pt: CGPoint, _ f: Frame) -> Bool {
        let p = outline(d, f, f.plot)
        let filled: Set<DrawingTool> = [.rectangle, .priceRange, .longPosition, .shortPosition, .fibRetracement]
        return p.strokedPath(StrokeStyle(lineWidth: Platform.isMac ? 10 : 28)).contains(pt) || (filled.contains(d.tool) && p.contains(pt))
    }

    // MARK: Legend

    @ViewBuilder private func legend(plot: CGRect) -> some View {
        if let f = frame(plot), !bars.isEmpty {
            let i: Int = {
                if let h = hover, h.x < plot.maxX, h.y >= 0 { return min(max(f.index(atX: h.x), 0), bars.count - 1) }
                return bars.count - 1
            }()
            let b = bars[i]
            let vc = b.close >= b.open ? upColor : downColor
            let chg = i > 0 ? b.close - bars[i - 1].close : 0
            let chgPct = i > 0 && bars[i - 1].close != 0 ? chg / bars[i - 1].close * 100 : 0
            let narrow = plot.width < 520
            VStack(alignment: .leading, spacing: 3) {
                if narrow {
                    HStack(spacing: 6) {
                        Text("O").foregroundStyle(.secondary) + Text(fmt(b.open))
                        Text("H").foregroundStyle(.secondary) + Text(fmt(b.high))
                        Text("L").foregroundStyle(.secondary) + Text(fmt(b.low))
                        Text("C").foregroundStyle(.secondary) + Text(fmt(b.close))
                    }
                    .lineLimit(1).allowsHitTesting(false)
                } else {
                HStack(spacing: 8) {
                    // "ZC1! · Corn Futures · CBOT · W": what the chart is, shortened first when the chart is narrow.
                    Text(([SymbolMap.display(symbol), SymbolNames.shared.legendLabel(symbol)].compactMap { $0 } + [interval.rawValue]).joined(separator: " · "))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                    Text("O").foregroundStyle(.secondary) + Text(fmt(b.open))
                    Text("H").foregroundStyle(.secondary) + Text(fmt(b.high))
                    Text("L").foregroundStyle(.secondary) + Text(fmt(b.low))
                    Text("C").foregroundStyle(.secondary) + Text(fmt(b.close))
                    Text(fmtChange(chg, price: b.close) + String(format: " (%+.2f%%)", chgPct)).foregroundColor(chg >= 0 ? upColor : downColor)
                    if closeOnly { Text("close only").font(.system(size: 10)).foregroundStyle(.secondary) }
                }
                .allowsHitTesting(false)
                }
                if !averages.isEmpty {
                    legendRow("ma", hidden: hidden.contains("ma"), onGear: { showMASettings = true }) {
                        Text(MovingAverage.title(averages, narrow: narrow)).foregroundStyle(.secondary)
                        // Narrow charts: as many values as fit (about 55 points each).
                        ForEach(Array(averages.enumerated().prefix(narrow ? max(Int((plot.width - 110) / 55), 0) : averages.count)), id: \.element.id) { k, ma in
                            let v = k < maLines.count && i < maLines[k].count ? maLines[k][i] : .nan
                            Text(v.isNaN ? "–" : fmt(v)).foregroundColor(tc(ma.colorHex))
                                .opacity(maVisible(ma) ? 1 : 0.35)
                                .help(ma.label)
                        }
                    }
                    .popover(isPresented: $showMASettings, arrowEdge: .bottom) {
                        let editor = MovingAverageEditor(isHidden: { hidden.contains("ma:\($0)") }, toggleHidden: { onToggleHidden("ma:\($0)") })
                            .environment(store)
                        #if os(iOS)
                        NavigationStack {
                            editor.navigationTitle("Moving averages").navigationBarTitleDisplayMode(.inline)
                                .toolbar { Button("Done") { showMASettings = false } }
                        }
                        #else
                        ScrollView { editor }.frame(maxHeight: 620)
                        #endif
                    }
                }
                ForEach(studies.filter(\.kind.overlay)) { st in studyLegendRow(st, index: i) }
                if bars.contains(where: { $0.volume > 0 }) {
                    legendRow("volume", hidden: hidden.contains("volume")) {
                        Text(SymbolMap.yahoo(symbol).hasSuffix("=F") ? "Vol (front-month futures) " : "Vol ").foregroundStyle(.secondary) + Text(b.volume > 0 ? compact(b.volume) : "—").foregroundColor(vc)
                    }
                }
                ForEach(Array(compares.enumerated()), id: \.element.symbol) { k, c in
                    let line = k < compareLines.count ? compareLines[k] : []
                    let v = i < line.count ? line[i] : .nan
                    let cb = (f.start..<f.end).first { $0 < line.count && !line[$0].isNaN }.map { line[$0] }
                    legendRow("cmp:\(c.symbol)", hidden: !compareVisible(c.symbol), onRemove: { onRemoveCompare(c.symbol) }) {
                        Circle().fill(tc(c.colorHex)).frame(width: 8, height: 8)
                        Text(SymbolMap.display(c.symbol)).fontWeight(.medium)
                        Text(v.isNaN ? "–" : (options.percent ? pct(f.label(fromV: f.v(v, base: cb))) : fmt(v)))
                            .foregroundColor(tc(c.colorHex))
                    }
                }
                ForEach(Array((eventIdx[i] ?? []).enumerated()), id: \.offset) { _, e in
                    switch e.kind {
                    case .dividend:
                        Text("Dividend \(e.time.formatted(date: .abbreviated, time: .omitted))  \(e.value.map { String(format: "%.4g", $0) } ?? "")")
                    case .earnings:
                        Text("Earnings report \(e.time.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
            }
            .font(.system(size: 12).monospacedDigit())
            .foregroundColor(T.textColor)
        }
    }

    /// A legend line that shows eye / gear / × buttons on hover. Hidden items stay, greyed out.
    private func legendRow<Content: View>(_ key: String, hidden isHidden: Bool, onGear: (() -> Void)? = nil,
                                          onRemove: (() -> Void)? = nil, onUp: (() -> Void)? = nil, onDown: (() -> Void)? = nil,
                                          @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) { content() }.opacity(isHidden ? 0.4 : 1)
            if legendHover == key || isHidden {
                HStack(spacing: 4) {
                    Button { onToggleHidden(key) } label: { Image(systemName: isHidden ? "eye.slash" : "eye") }
                        .help(isHidden ? "Show" : "Hide")
                    if let onUp { Button(action: onUp) { Image(systemName: "chevron.up") }.help("Move pane up") }
                    if let onDown { Button(action: onDown) { Image(systemName: "chevron.down") }.help("Move pane down") }
                    if let onGear { Button(action: onGear) { Image(systemName: "gearshape") }.help("Settings") }
                    if let onRemove { Button(action: onRemove) { Image(systemName: "xmark") }.help("Remove") }
                }
                .buttonStyle(.borderless).foregroundStyle(T.textColor)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .glassCapsule(interactive: true)
            }
        }
        .padding(.vertical, 1).padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 4).fill(legendHover == key ? Color(hex: T.hover) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor.opacity(legendSelected(key) ? 0.8 : 0), lineWidth: 1.5))
        .contentShape(Rectangle())
        .onHover { legendHover = $0 ? key : (legendHover == key ? nil : legendHover) }
        .stableContextMenu { legendMenu(key) }
        #if os(macOS)
        // A click selects the line (Delete removes it); the buttons on the row still work.
        .simultaneousGesture(TapGesture().onEnded {
            guard paneEditable, key.hasPrefix("st:") || key.hasPrefix("cmp:") || key == "volume" else { return }
            selected = nil; selectedSeries = key; chartFocused = true
        })
        #endif
        #if os(iOS)
        // No hover on the phone: a tap on a legend line opens its settings.
        .highPriorityGesture(TapGesture().onEnded { onGear?() }, including: onGear == nil ? .subviews : .all)
        #endif
    }

    /// The legend line of the selection ("ma" for one of the averages).
    private func legendSelected(_ key: String) -> Bool {
        guard let s = selectedSeries else { return false }
        return s == key || (key == "ma" && s.hasPrefix("ma:"))
    }

    /// "Visual order" submenu: bring a price-chart layer forward or send it back.
    /// A legend line's right-click (long-press) menu.
    private func legendMenu(_ key: String) -> [MenuEntry] {
        var m: [MenuEntry] = []
        if key.hasPrefix("st:"), let st = studies.first(where: { "st:\($0.id)" == key }) {
            if !st.kind.overlay, paneEditable, let k = paneStudies.firstIndex(where: { $0.id == st.id }) {
                let pos = k < panesAbove ? k : k + 1, n = paneStudies.count + 1
                m += [.action("Move pane up", enabled: pos > 0) { withAnimation(.easeInOut(duration: 0.2)) { store.movePane(st.id, by: -1) } },
                      .action("Move pane down", enabled: pos < n - 1) { withAnimation(.easeInOut(duration: 0.2)) { store.movePane(st.id, by: 1) } },
                      .divider]
            }
            m += [.action("Settings…") { studySettings = st.id },
                  .action(studyVisible(st) ? "Hide" : "Show") { onToggleHidden(key) }]
            if paneEditable, layerKeys.contains(key) { m += [visualOrderEntry(key), arrangeEntry(marking: key)] }
            m.append(.action("Remove \(st.kind.short)", icon: "trash", destructive: true) { removeStudySafely(st.id) })
            return m
        }
        // Right-click (long-press on the phone): visual order, for what's drawn on the price chart.
        if paneEditable, layerKeys.contains(key) { m += [visualOrderEntry(key), arrangeEntry(marking: key)] }
        if paneEditable, key.hasPrefix("cmp:") || key == "volume" {
            m.append(.action(key == "volume" ? "Hide" : "Remove", icon: key == "volume" ? "eye.slash" : "trash", destructive: true) { removeSeries(key) })
        }
        return m
    }

    /// The chart's right-click menu, built when it opens (where the pointer is then). Over a legend line, that
    /// line's menu (the chart's menu catcher sits above the legend on the Mac).
    private func chartMenu() -> [MenuEntry] {
        if let k = legendHover { let lm = legendMenu(k); if !lm.isEmpty { return lm } }
        var m: [MenuEntry] = []
        if let s = selected { m.append(.action("Delete drawing") { onDeleteDrawing(s); selected = nil }) }
        let inPlot = hover.map { ref.plot.contains($0) } ?? true
        if paneEditable, inPlot || selected != nil {
            // What's under the pointer (the same hit test as a click), else the price.
            var target = "price"
            if selected != nil { target = "drawings" }
            else if let h = hover, let f = frame(ref.plot), let k = seriesHit(h, f) { target = k.hasPrefix("ma:") ? "ma" : k }
            m.append(visualOrderEntry(target))
            m.append(arrangeEntry(marking: target))
        }
        m.append(.action("Reset chart view") { resetView() })
        if paneEditable, let h = hover, let f = frame(ref.plot), ref.plot.contains(h), !bars.isEmpty {
            let t = bars[min(max(f.index(atX: h.x), 0), bars.count - 1)].time
            m.append(.action("Anchor VWAP here (\(t.formatted(date: .abbreviated, time: interval.isIntraday ? .shortened : .omitted)))") {
                store.addAnchoredVWAP(at: t)
            })
        }
        if paneEditable, !paneStudies.isEmpty {
            m.append(.action("Move price chart up", enabled: panesAbove > 0) { withAnimation(.easeInOut(duration: 0.2)) { store.movePane(nil, by: -1) } })
            m.append(.action("Move price chart down", enabled: panesAbove < paneStudies.count) { withAnimation(.easeInOut(duration: 0.2)) { store.movePane(nil, by: 1) } })
        }
        if !compares.isEmpty { m.append(.action("Remove all compares") { onRemoveAllCompares() }) }
        return m
    }

    /// Everything on the price chart, front to back, grouped like the legend (the averages as one row, each indicator
    /// its own row), each with its moves; the item that was right-clicked is marked.
    private func arrangeEntry(marking target: String) -> MenuEntry {
        let order = Array(store.resolvedLayers.reversed())
        var rows: [MenuEntry] = order.map { key in
            let title = (key == target ? "✓ " : "") + layerTitle(key)
            return .submenu(title, moves(key))
        }
        if !store.layerOrder.isEmpty { rows += [.divider, .action("Reset order") { store.layerOrder = [] }] }
        return .submenu(Platform.isMac ? "Arrange all (front to back)" : "Arrange all, front to back", rows)
    }

    /// A layer's name as the legend shows it: "8 MAs", "VWAP Session", "Compare MSFT".
    private func layerTitle(_ key: String) -> String {
        if key == "ma" { return "\(averages.count) MAs" }
        if key.hasPrefix("st:"), let st = studies.first(where: { "st:\($0.id)" == key }) { return st.title }
        return Layers.title(key, studies: store.studies)
    }

    private func moves(_ key: String) -> [MenuEntry] {
        LayerMove.allCases.map { mv in
            .action(mv.title, icon: mv.icon, enabled: Layers.canMove(store.layerOrder, key: key, mv, present: store.presentLayers, studies: store.studies)) {
                store.moveLayer(key, mv)
            }
        }
    }

    /// "Visual order: <item>" with the four moves (and Reset order).
    private func visualOrderEntry(_ key: String) -> MenuEntry {
        var items: [MenuEntry] = LayerMove.allCases.map { mv in
            .action(mv.title, icon: mv.icon, enabled: Layers.canMove(store.layerOrder, key: key, mv, present: store.presentLayers, studies: store.studies)) {
                store.moveLayer(key, mv)
            }
        }
        if !store.layerOrder.isEmpty { items += [.divider, .action("Reset order") { store.layerOrder = [] }] }
        return .submenu("Visual order: \(layerTitle(key))", items)
    }

    /// Mac: notes when a menu opens and closes (see ChartRef.menuOpen).
    private func watchMenus() {
        #if os(macOS)
        guard ref.menuObservers.isEmpty else { return }
        let r = ref
        ref.menuObservers = [
            NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in r.menuOpen = true },
            NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in r.menuOpen = false },
        ]
        #endif
    }

    /// A bar's time in another zone: "11:30 PT", or "Sat 13 01:30 JST" when it falls on another day there.
    private func localLabel(_ d: Date, _ tz: TimeZone) -> String {
        var s = Date.FormatStyle.dateTime; s.timeZone = tz
        var a = Calendar(identifier: .gregorian); a.timeZone = chartCalendar.timeZone
        var b = Calendar(identifier: .gregorian); b.timeZone = tz
        let sameDay = a.component(.day, from: d) == b.component(.day, from: d)
        let t = sameDay ? d.formatted(s.hour(.twoDigits(amPM: .omitted)).minute())
            : d.formatted(s.weekday(.abbreviated).day().hour(.twoDigits(amPM: .omitted)).minute())
        return t + " " + ChartTimeZone.abbr(tz, at: d)
    }

    private func dateLabel(_ d: Date) -> String {
        var s = Date.FormatStyle.dateTime; s.timeZone = chartCalendar.timeZone
        return interval.isIntraday
            ? d.formatted(s.weekday(.abbreviated).day().month(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute())
            : d.formatted(s.weekday(.abbreviated).day().month(.abbreviated).year(.twoDigits))
    }
}

func niceStep(_ raw: Double) -> Double {
    guard raw > 0, raw.isFinite else { return 1 }
    let mag = pow(10, floor(log10(raw)))
    let n = raw / mag
    return (n < 1.5 ? 1 : n < 3 ? 2 : n < 7 ? 5 : 10) * mag
}

func fmt(_ v: Double) -> String {
    // Below 1, keep about 4 significant digits (0.02384, 0.00001234), like a typical tick size.
    let a = abs(v)
    // Market caps and other huge values: 1.726T, 312.4B.
    if a >= 1e9, a.isFinite {
        let (div, unit) = a >= 1e12 ? (1e12, "T") : (1e9, "B")
        return (v < 0 ? "-" : "") + String(format: a / div >= 100 ? "%.1f%@" : "%.3f%@", a / div, unit)
    }
    let d = a >= 1 || a == 0 || !a.isFinite ? 2 : min(10, max(4, 3 - Int(floor(log10(a)))))
    return v.formatted(.number.precision(.fractionLength(d)))
}

/// Signed change, compact (−423.1M) when the price itself is in the billions.
func fmtChange(_ c: Double, price: Double) -> String {
    let s = c >= 0 ? "+" : "-"
    return abs(price) >= 1e9 ? s + compact(abs(c)) : String(format: "%+.2f", c)
}

func pct(_ v: Double) -> String { String(format: "%+.2f%%", v) }

func compact(_ v: Double) -> String {
    let a = abs(v), sign = v < 0 ? "-" : ""
    switch a {
    case 1e12...: return sign + String(format: "%.2fT", a / 1e12)
    case 1e9...: return sign + String(format: "%.2fB", a / 1e9)
    case 1e6...: return sign + String(format: "%.2fM", a / 1e6)
    case 1e3...: return sign + String(format: "%.1fK", a / 1e3)
    default: return String(format: "%.0f", v)
    }
}

/// The Command Line Tools toolchain on this Mac lacks the SwiftUI @State macro plugin; this alias avoids it.
typealias StateVar<Value> = SwiftUI.State<Value>

/// Int(Double) traps on NaN/±∞ or out-of-range values; chart math can produce those (empty ranges, log of ≤0).
@inline(__always) func safeInt<T: BinaryFloatingPoint>(_ d: T) -> Int {
    guard d.isFinite else { return 0 }
    return Int(Swift.max(Swift.min(Double(d), 1e12), -1e12))
}

/// Card with a tail at the bottom (`tailX` from the left) pointing down at an event bubble.
struct EventCardShape: Shape {
    var tailX: CGFloat
    var tail: CGFloat
    func path(in r: CGRect) -> Path {
        let body = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height)
        var p = Path(roundedRect: body, cornerRadius: 8)
        var t = Path()
        t.move(to: CGPoint(x: r.minX + tailX - tail, y: body.maxY - 0.5))
        t.addLine(to: CGPoint(x: r.minX + tailX, y: body.maxY + tail))
        t.addLine(to: CGPoint(x: r.minX + tailX + tail, y: body.maxY - 0.5))
        p.addPath(t)
        return p.normalized()
    }
}

// MARK: - Volume profiles

extension ChartView {
    private var profileStudies: [Study] { studies.filter { $0.kind == .vpVisible || $0.kind == .vpFixed } }
    private var utcSessions: Bool { SymbolMap.cryptoProduct(symbol) != nil || CapSeries.of(symbol) != nil || IndexCFD.perpBacked(symbol) }

    /// The finer timeframe each profile study wants (nil: the chart's own bars).
    private func profileSource(_ st: Study) -> Interval? {
        if st.kind == .vpFixed { return VolumeProfile.source(period: st.profilePeriod(chart: interval), chart: interval) }
        // Visible range: about what's in view at the default zoom.
        let mins = VolumeProfile.span(interval) * 150
        let p = VolumeProfile.periods.last { VolumeProfile.span($0) <= mins } ?? .d1
        return VolumeProfile.source(period: p, chart: interval)
    }

    private var profileSourceKey: String {
        "\(symbol)|\(interval.rawValue)|" + Set(profileStudies.compactMap { profileSource($0)?.rawValue }).sorted().joined(separator: ",")
    }

    /// Loads the finer bars the profiles need (shared cache, so other charts and timeframes reuse them).
    private func loadProfileSources() async {
        let need = Set(profileStudies.compactMap(profileSource))
        guard !need.isEmpty, !symbol.isEmpty else { if !fineBars.isEmpty { fineBars = [:] }; return }
        var got: [Interval: [Bar]] = [:]
        for iv in need {
            if let b = try? await BarCache.shared.bars(symbol, iv, maxAge: iv.isIntraday ? 120 : 3600, provider: store.dataProvider), !b.isEmpty {
                got[iv] = b
            }
        }
        guard !Task.isCancelled else { return }
        fineBars = got
        ref.visibleProfiles = [:]
        recomputeProfiles()
    }

    /// Fixed-period profiles, and their POC / VAH / VAL per bar for the legend.
    private func recomputeProfiles() {
        var fx: [UUID: [VPProfile]] = [:]
        for st in profileStudies where st.kind == .vpFixed {
            let fine = profileSource(st).flatMap { fineBars[$0] }
            let ps = VolumeProfile.fixed(chart: bars, fine: fine, chartInterval: interval, period: st.profilePeriod(chart: interval),
                                         rows: st.n(0), valueArea: st.p(1), utc: utcSessions)
            fx[st.id] = ps
            var poc = [Double](repeating: .nan, count: bars.count), vah = poc, val = poc
            var k = 0
            for i in bars.indices {
                while k < ps.count && ps[k].end <= bars[i].time { k += 1 }
                if k < ps.count, ps[k].start <= bars[i].time { poc[i] = ps[k].pocPrice; vah[i] = ps[k].vah; val[i] = ps[k].val }
            }
            studyOut[st.id] = StudyOutput(lines: [StudyLine(name: "POC", values: poc, colorHex: T.poc),
                                                  StudyLine(name: "VAH", values: vah, colorHex: T.valueArea),
                                                  StudyLine(name: "VAL", values: val, colorHex: T.valueArea)])
        }
        fixedProfiles = fx
        ref.visibleProfiles = ref.visibleProfiles.filter { id, _ in profileStudies.contains { $0.id == id } }
    }

    /// An overlay's lines; a visible-range VWAP is computed again from the first bar in view.
    private func overlayOutput(_ st: Study, _ f: Frame) -> StudyOutput? {
        guard st.kind == .vwap, VWAPAnchor(st.vwapOptions.anchor, intraday: interval.isIntraday) == .visible, !bars.isEmpty else {
            return studyOut[st.id]
        }
        let a = max(0, min(f.start, bars.count - 1))
        let key = "\(a)-\(bars.count)-\(bars[bars.count - 1].close)-\(st.params)-\(st.vwapOptions.bands)-\(st.vwapOptions.fill)-\(st.colorHex)-\(st.style.map { "\($0)" } ?? "")"
        if let c = ref.visibleVWAP[st.id], c.key == key { return c.out }
        let out = st.styled(RustCore.visibleVWAP(st, bars, from: a, utc: false) ?? StudyOutput())
        ref.visibleVWAP[st.id] = (key, out)
        return out
    }

    /// The profile of the period before this one (the one that ends where it starts).
    private func priorProfile(_ st: Study, _ p: VPProfile) -> VPProfile? {
        guard let ps = fixedProfiles[st.id], let i = ps.firstIndex(where: { $0.start == p.start }), i > 0 else { return nil }
        return ps[i - 1]
    }

    /// "pDH 60.33" / "pDL 57.55" on the price axis: the latest period's previous high and low.
    private func drawPriorLevelTags(_ ctx: GraphicsContext, _ st: Study, _ f: Frame, _ plot: CGRect) {
        guard st.kind == .vpFixed, st.vpOptions.showsPriorLevels, let ps = fixedProfiles[st.id], ps.count >= 2 else { return }
        let prev = ps[ps.count - 2]
        let name = VolumeProfile.levelName(st.profilePeriod(chart: interval))
        for (v, s) in [(prev.high, "H"), (prev.low, "L")] {
            let y = f.y(v)
            guard y > plot.minY + 8, y < plot.maxY - 8 else { continue }
            tag(ctx, "p\(name)\(s) " + fmt(v), y: y, x: plot.maxX, color: T.textColor.opacity(0.55))
        }
    }

    private func barIndex(atOrAfter t: Date) -> Int {
        var lo = 0, hi = bars.count
        while lo < hi { let m = (lo + hi) / 2; if bars[m].time < t { lo = m + 1 } else { hi = m } }
        return lo
    }

    private func visibleProfile(_ st: Study, _ f: Frame) -> VPProfile? {
        let a = max(0, f.start), z = min(bars.count, f.end)
        guard a < z else { return nil }
        let fine = profileSource(st).flatMap { fineBars[$0] }
        let key = "\(a)-\(z)-\(bars.count)-\(bars[z - 1].close)-\(st.params)-\(fine?.count ?? 0)"
        if let c = ref.visibleProfiles[st.id], c.key == key { return c.profile }
        var p: VPProfile?
        if let fb = fine, let first = fb.first, first.time <= bars[a].time {
            let s = ArraySlice(fb)
            p = VolumeProfile.build(s[VolumeProfile.lowerBound(s, bars[a].time)...], rows: st.n(0), valueArea: st.p(1))
        }
        if p == nil { p = VolumeProfile.build(bars[a..<z], rows: st.n(0), valueArea: st.p(1)) }
        ref.visibleProfiles[st.id] = (key, p)
        return p
    }

    /// Draws a profile study: rows (up / down), value area, POC, VAH / VAL, outline and labels, in theme colors.
    private func drawProfiles(_ ctx: GraphicsContext, _ st: Study, _ f: Frame, _ plot: CGRect) {
        let o = st.vpOptions
        let sel = selectedSeries == "st:\(st.id)"
        // Selected: stronger fill and an outline in the text color.
        let alpha = min(min(max(st.p(3), 5), 100) / 100 + (sel ? 0.25 : 0), 1)
        let items = profileItems(st, f, plot)
        let font = Font.system(size: 9, weight: .medium).monospacedDigit()
        for (p, x0, x1, W) in items {
            let mx = p.maxRow
            guard mx > 0, W > 0.5 else { continue }
            var outline: [CGPoint] = []
            for (k, r) in p.rows.enumerated() where r.total > 0 {
                let top = f.y(p.price(row: Double(k + 1))), bot = f.y(p.price(row: Double(k)))
                let gap: CGFloat = abs(bot - top) > 4 ? 1 : 0
                let y0 = min(top, bot) + gap / 2, h = max(abs(bot - top) - gap, 0.5)
                let len = CGFloat(r.total / mx) * W
                let inVA = k >= p.vaLow && k <= p.vaHigh
                let a = inVA ? alpha : alpha * 0.45
                let upLen = o.split ? len * CGFloat(r.up / r.total) : len
                let start = o.left ? x0 : x1
                let dir: CGFloat = o.left ? 1 : -1
                func seg(_ from: CGFloat, _ l: CGFloat) -> CGRect {
                    CGRect(x: dir > 0 ? start + from : start - from - l, y: y0, width: l, height: h)
                }
                if o.drawStyle != .outline {
                    ctx.fill(Path(seg(0, upLen)), with: .color(Color(hex: T.profileUp).opacity(a)))
                    if o.split, len - upLen > 0 { ctx.fill(Path(seg(upLen, len - upLen)), with: .color(Color(hex: T.profileDown).opacity(a))) }
                }
                if k == p.poc, o.poc, o.drawStyle != .outline {
                    ctx.fill(Path(seg(0, len)), with: .color(Color(hex: T.poc).opacity(a * 0.9)))
                }
            }
            // The outline steps row by row, from the lowest price up (empty rows at the base line), so it is one
            // continuous staircase without diagonals.
            if o.drawStyle != .filled || sel {
                let base = o.left ? x0 : x1, dir: CGFloat = o.left ? 1 : -1
                for (k, r) in p.rows.enumerated() {
                    let top = f.y(p.price(row: Double(k + 1))), bot = f.y(p.price(row: Double(k)))
                    let x = base + dir * CGFloat(r.total / mx) * W
                    outline.append(CGPoint(x: x, y: bot)); outline.append(CGPoint(x: x, y: top))
                }
            }
            if o.drawStyle != .filled || sel, outline.count > 1 {
                // One continuous stepped outline of the histogram. Outline only: in the up color at the
                // profile's opacity, so it reads like the filled version without the fill.
                var path = Path(); path.move(to: CGPoint(x: o.left ? x0 : x1, y: outline[0].y))
                for pt in outline { path.addLine(to: pt) }
                path.addLine(to: CGPoint(x: o.left ? x0 : x1, y: outline.last!.y))
                let c = sel ? T.textColor.opacity(0.85)
                    : o.drawStyle == .outline ? Color(hex: T.profileUp).opacity(min(1, alpha + 0.2)) : Color(hex: T.profileOutline)
                ctx.stroke(path, with: .color(c), style: StrokeStyle(lineWidth: o.lineWidth + (sel ? 0.8 : 0), lineJoin: .miter))
            }
            drawProfileExtras(ctx, st, p, x0, x1, W, f, plot, font)
        }
    }

    /// Each profile on screen: profile, left and right x, and the longest row's length.
    private func profileItems(_ st: Study, _ f: Frame, _ plot: CGRect) -> [(VPProfile, CGFloat, CGFloat, CGFloat)] {
        let widthPct = CGFloat(min(max(st.p(2), 2), 100)) / 100
        var items: [(VPProfile, CGFloat, CGFloat, CGFloat)] = []      // profile, x0, x1, max length
        if st.kind == .vpVisible {
            if let p = visibleProfile(st, f) { items.append((p, plot.minX, plot.maxX, plot.width * widthPct)) }
        } else {
            for p in fixedProfiles[st.id] ?? [] {
                let i0 = barIndex(atOrAfter: p.start), i1 = barIndex(atOrAfter: p.end) - 1
                guard i0 <= i1, i1 >= f.start - 1, i0 <= f.end else { continue }
                let x0 = f.x(i0) - f.perBar / 2, x1 = f.x(i1) + f.perBar / 2
                items.append((p, x0, x1, (x1 - x0) * widthPct))
            }
        }
        return items
    }

    /// Whether a point is on one of a volume profile's rows.
    private func onProfile(_ st: Study, _ loc: CGPoint, _ f: Frame, _ plot: CGRect) -> Bool {
        let o = st.vpOptions
        for (p, x0, x1, W) in profileItems(st, f, plot) where p.maxRow > 0 {
            for (k, r) in p.rows.enumerated() where r.total > 0 {
                let top = f.y(p.price(row: Double(k + 1))), bot = f.y(p.price(row: Double(k)))
                guard loc.y >= min(top, bot) - 1, loc.y <= max(top, bot) + 1 else { continue }
                let len = CGFloat(r.total / p.maxRow) * W
                let inX = o.left ? (loc.x >= x0 && loc.x <= x0 + len + 3) : (loc.x <= x1 && loc.x >= x1 - len - 3)
                if inX { return true }
            }
        }
        return false
    }

    private func drawProfileExtras(_ ctx: GraphicsContext, _ st: Study, _ p: VPProfile, _ x0: CGFloat, _ x1: CGFloat, _ W: CGFloat, _ f: Frame, _ plot: CGRect, _ font: Font) {
        let o = st.vpOptions
        do {
            if o.valueArea {
                for v in [p.vah, p.val] {
                    var l = Path(); l.move(to: CGPoint(x: x0, y: f.y(v))); l.addLine(to: CGPoint(x: x1, y: f.y(v)))
                    ctx.stroke(l, with: .color(Color(hex: T.valueArea).opacity(0.55)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                }
            }
            if o.poc {
                let y = f.y(p.pocPrice)
                var l = Path(); l.move(to: CGPoint(x: x0, y: y)); l.addLine(to: CGPoint(x: x1, y: y))
                ctx.stroke(l, with: .color(Color(hex: T.poc).opacity(0.85)), lineWidth: st.kind == .vpVisible ? 1 : 1.3)
                // A POC price hasn't revisited since its period: extend it until it is.
                if o.extendPOC, st.kind == .vpFixed {
                    let from = barIndex(atOrAfter: p.end)
                    let hit = (from..<bars.count).first { bars[$0].low <= p.pocPrice && bars[$0].high >= p.pocPrice }
                    let xe = hit.map { f.x($0) } ?? plot.maxX
                    if xe > x1 {
                        var e = Path(); e.move(to: CGPoint(x: x1, y: y)); e.addLine(to: CGPoint(x: min(xe, plot.maxX), y: y))
                        ctx.stroke(e, with: .color(Color(hex: T.poc).opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
            }
            if st.kind == .vpFixed {
                // Value area lines carried on until price trades back through them.
                if o.extendsVA {
                    for v in [p.vah, p.val] {
                        let from = barIndex(atOrAfter: p.end)
                        let hit = (from..<bars.count).first { bars[$0].low <= v && bars[$0].high >= v }
                        let xe = min(hit.map { f.x($0) } ?? plot.maxX, plot.maxX)
                        guard xe > x1 else { continue }
                        var e = Path(); e.move(to: CGPoint(x: x1, y: f.y(v))); e.addLine(to: CGPoint(x: xe, y: f.y(v)))
                        ctx.stroke(e, with: .color(Color(hex: T.valueArea).opacity(0.5)), style: StrokeStyle(lineWidth: 0.8, dash: [2, 3]))
                    }
                }
                if o.showsOpenLines {
                    var l = Path(); l.move(to: CGPoint(x: x0, y: plot.minY)); l.addLine(to: CGPoint(x: x0, y: plot.maxY))
                    ctx.stroke(l, with: .color(Color(hex: T.guide).opacity(0.8)), style: StrokeStyle(lineWidth: 0.8, dash: [1, 3]))
                }
                if o.showsPriorLevels, let prev = priorProfile(st, p) {
                    for v in [prev.high, prev.low] {
                        var l = Path(); l.move(to: CGPoint(x: x0, y: f.y(v))); l.addLine(to: CGPoint(x: x1, y: f.y(v)))
                        ctx.stroke(l, with: .color(T.textColor.opacity(0.45)), style: StrokeStyle(lineWidth: 0.8, dash: [6, 3]))
                    }
                }
                if o.showsStats, x1 - x0 > 40 {
                    let txt = compact(p.total) + " · " + fmt(p.high - p.low)
                    ctx.draw(Text(txt).font(font).foregroundColor(T.textColor.opacity(0.6)),
                             at: CGPoint(x: (x0 + x1) / 2, y: f.y(p.low) + 3), anchor: .top)
                }
            }
            if o.labels, x1 - x0 > 70 || st.kind == .vpVisible {
                // Beside the profile's widest row, on the open side.
                let vis = st.kind == .vpVisible
                let lx = vis ? (o.left ? x0 + W + 4 : x1 - W - 4) : (o.left ? x1 - 4 : x0 + 4)
                let leading = vis ? o.left : !o.left
                let anchor: UnitPoint = leading ? .bottomLeading : .bottomTrailing
                if o.poc {
                    ctx.draw(Text("POC " + fmt(p.pocPrice)).font(font).foregroundColor(Color(hex: T.poc)),
                             at: CGPoint(x: lx, y: f.y(p.pocPrice) - 1), anchor: anchor)
                }
                if o.valueArea && st.kind == .vpVisible {
                    ctx.draw(Text("VAH " + fmt(p.vah)).font(font).foregroundColor(T.textColor.opacity(0.7)),
                             at: CGPoint(x: lx, y: f.y(p.vah) - 1), anchor: anchor)
                    ctx.draw(Text("VAL " + fmt(p.val)).font(font).foregroundColor(T.textColor.opacity(0.7)),
                             at: CGPoint(x: lx, y: f.y(p.val) + 1), anchor: leading ? .topLeading : .topTrailing)
                }
            }
        }
    }
}

/// Label rectangles already drawn on the chart this frame, so range labels can be placed clear of them.
final class LabelBoxes {
    private(set) var rects: [CGRect] = []
    func add(_ r: CGRect) { rects.append(r) }
    func hits(_ r: CGRect) -> Bool { rects.contains { $0.insetBy(dx: -2, dy: -2).intersects(r) } }
    /// Area of `r` covered by the boxes, for when no spot is free.
    func overlap(_ r: CGRect) -> CGFloat {
        rects.reduce(0) { let i = $1.intersection(r); return $0 + (i.isNull ? 0 : i.width * i.height) }
    }
}
