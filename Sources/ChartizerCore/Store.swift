import SwiftUI
import Foundation
import Observation
import Security

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case yahoo = "Yahoo Finance (free, unofficial)"
    case tradier = "Tradier (real-time, needs token)"
    var id: String { rawValue }
}

private struct Settings: Codable {
    var watchlists: [Watchlist]
    var selectedListID: UUID?
    var selectedSymbol: String?
    var interval: Interval
    var movingAverages: [MovingAverage]
    var provider: ProviderKind
}

@MainActor @Observable
final class Store {
    var watchlists: [Watchlist] = [] { willSet { noteUserChange() } didSet { save() } }
    var selectedListID: UUID? { didSet { save(); Task { await refreshQuotes() } } }
    var selectedSymbol: String? {
        didSet {
            guard oldValue != selectedSymbol, loaded else { return }
            save(); Task { await loadBars() }
            if let s = selectedSymbol { syncSymbolToGrid(s) }
        }
    }
    var interval: Interval = Defaults.interval {
        didSet {
            guard oldValue != interval, loaded else { return }
            save(); Task { await loadBars() }
            syncIntervalToGrid(interval)
        }
    }
    /// Windows and their chart grids (Grid.swift); the live chart is the active cell of `liveWindow`.
    var chartWindows: [ChartWindowState] = []
    var liveWindow: UUID = Store.mainWindowID
    @ObservationIgnored var applyingCell = false
    @ObservationIgnored var cellFeeds: [UUID: CellFeed] = [:]
    @ObservationIgnored var hiddenWindows: Set<UUID> = []
    @ObservationIgnored var gridSaveTask: Task<Void, Never>?
    @ObservationIgnored var terminating = false
    @ObservationIgnored var openWindowAction: ((UUID) -> Void)?
    /// Windows being opened as a tab of another (new id → the window it joins). macOS only.
    @ObservationIgnored var pendingTabParent: [UUID: UUID] = [:]
    var eventCardRequest: EventCardRequest?
    var panRequest: PanRequest?
    /// Bars hidden past the live chart's right edge (negative: empty space after the last bar), as last drawn.
    var panOffset: Double = 0
    /// Bumped when a crypto symbol's data source changes (the Feed menu redraws).
    var cryptoFeedVersion = 0
    /// Bumped to open the Mac's Settings window (agent commands).
    var settingsOpenRequest = 0
    /// Options chain and strategy builder (Options.swift).
    @ObservationIgnored let options = OptionsState()
    /// Drawing tools folded to a single button (Mac).
    var extHoursColor = LocalPrefs.shared.string("chart.extHoursColor") {
        didSet { LocalPrefs.shared.set(extHoursColor, forKey: "chart.extHoursColor") }
    }
    var extHoursOpacity = LocalPrefs.shared.double("chart.extHoursOpacity") {
        didSet { LocalPrefs.shared.set(extHoursOpacity, forKey: "chart.extHoursOpacity") }
    }
    var toolRailCollapsed = LocalPrefs.shared.bool("draw.railCollapsed") {
        didSet { LocalPrefs.shared.set(toolRailCollapsed, forKey: "draw.railCollapsed") }
    }
    /// The section the Settings window shows (Mac tabs, iPhone list); the last one is remembered on this device.
    var settingsSection = SettingsSection(rawValue: LocalPrefs.shared.string("settings.section")) ?? SettingsSection(rawValue: Defaults.settingsSection)! {
        didSet { LocalPrefs.shared.set(settingsSection.rawValue, forKey: "settings.section") }
    }
    var showFuturesNames = LocalPrefs.shared.bool("watchlist.futuresNames") {
        didSet { LocalPrefs.shared.set(showFuturesNames, forKey: "watchlist.futuresNames") }
    }
    @ObservationIgnored var eventCardShown: String?
    var movingAverages: [MovingAverage] = [] { willSet { noteUserChange() } didSet { save() } }

    /// The same average twice (an earlier sync merged two devices' default sets) is kept once.
    /// The list without averages equal to an earlier one but for the id (ui_state.rs `deduped_averages`).
    nonisolated static func dedupedAverages(_ list: [MovingAverage]) -> [MovingAverage] {
        guard let t = RustCore.encoded(list), let keep = RustCore.call("uiDedupe", ["averages": t])?["keep"] as? [Int] else { return list }
        return keep.filter { $0 < list.count }.map { list[$0] }
    }
    var provider: ProviderKind = .yahoo { didSet { if loaded { save(); Task { await reloadAll() } } } }

    /// Latest quotes. Not observed as a whole: each symbol's row observes only its own `QuoteCell`, so a tick on
    /// BTC redraws one row instead of re-laying out the whole watchlist (that cost 10–17% CPU while streaming).
    @ObservationIgnored var quotes: [String: Quote] = [:] {
        didSet {
            for (k, v) in quotes where oldValue[k] != v {   // (also observed by the grid's background charts)
                let c = cell(k)
                if let old = oldValue[k]?.price, old != v.price { c.tick(up: v.price > old) }
                c.quote = v
            }
        }
    }
    @ObservationIgnored private var quoteCells: [String: QuoteCell] = [:]
    func cell(_ symbol: String) -> QuoteCell {
        if let c = quoteCells[symbol] { return c }
        let c = QuoteCell(); c.quote = quotes[symbol]; quoteCells[symbol] = c
        return c
    }
    /// Live crypto over websocket; REST polling only refreshes the daily-change baseline for those symbols.
    @ObservationIgnored private let cryptoStream = CryptoStream()
    @ObservationIgnored private var cryptoBaselineAt = Date.distantPast
    var bars: [Bar] = []
    var events: [ChartEvent] = []
    var barsSymbol: String?
    var error: String?
    var loading = false
    var lastUpdate: Date?

    @ObservationIgnored private var loaded = false
    // Undo / redo of the person's changes (AgentState.swift).
    @ObservationIgnored var userUndo: [AgentSnapshot] = []
    @ObservationIgnored var userRedo: [AgentSnapshot] = []
    @ObservationIgnored var lastUserChange = Date.distantPast
    @ObservationIgnored var restoringUndo = false
    var undoVersion = 0
    var loadedForUndo: Bool { loaded && uiLoadedForUndo }
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lastFullBarLoad = Date.distantPast

    var currentList: Watchlist? { watchlists.first { $0.id == selectedListID } ?? watchlists.first }

    init() {
        watchlists = LocalWatchlists.defaults
        selectedListID = watchlists[0].id
        selectedSymbol = Defaults.symbol
        interval = Defaults.interval
        movingAverages = Defaults.movingAverages
        // Earlier versions kept these in the app's preferences; settings.json (read below) wins when present.
        if let data = UserDefaults.standard.data(forKey: "settings.v3"),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            watchlists = s.watchlists
            selectedListID = s.selectedListID
            selectedSymbol = s.selectedSymbol
            interval = s.interval
            movingAverages = s.movingAverages
            provider = s.provider
        }
        // Watchlists come from the local config file when present (they never live in the source tree).
        if let local = LocalWatchlists.load() {
            watchlists = local.lists
            if let id = local.selected, local.lists.contains(where: { $0.id == id }) { selectedListID = id }
        }
        syncPortfoliosList()
        loadUIState()
        loadLayouts()
        loadGrid()
        NotificationCenter.default.addObserver(forName: Platform.willTerminate, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.terminating = true; self?.saveGridNow(); self?.saveUIStateNow() }
        }
        // Debug hooks for window captures of a separate test copy: pick symbol / list / timeframe.
        let env = ProcessInfo.processInfo.environment
        if let v = env["CHARTIZER_SYMBOL"] { selectedSymbol = v }
        if let v = env["CHARTIZER_LIST"], let l = watchlists.first(where: { $0.name == v }) { selectedListID = l.id }
        if let v = env["CHARTIZER_INTERVAL"], let i = Interval(rawValue: v) { interval = i }
        // CHARTIZER_SEARCH=text opens symbol search with that query.
        if let q = env["CHARTIZER_SEARCH"] {
            Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(2)); self?.searchText = q; self?.showSearch = true }
        }
        // CHARTIZER_DO=a,b,c sets up states a tap would reach (Simulator checks without touch input):
        // lists (sample Futures / Crypto / Macro lists), collapse:SECTION, type:<chart type>, log, pct, invert, noauto,
        // zoom:<bars>, layout:<name>, strategy:<preset>, undo (a change so undo shows; runs after load). Applied 3 s after launch.
        if let actions = env["CHARTIZER_DO"]?.split(separator: ",").map(String.init) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self else { return }
                // Select the list first so collapse acts on its sections.
                @MainActor func pickList() { if let v = env["CHARTIZER_LIST"], let l = self.watchlists.first(where: { $0.name == v }) { self.selectedListID = l.id } }
                for act in actions {
                    let parts = act.split(separator: ":", maxSplits: 1).map(String.init)
                    let arg = parts.count > 1 ? parts[1] : ""
                    switch parts[0] {
                    case "lists":
                        for (n, syms) in [("Futures", ["###ENERGY", "CL1!", "NG1!", "###METALS", "GC1!", "SI1!", "###EQUITY", "ES1!", "NQ1!"]),
                                          ("Crypto", ["COINBASE:BTCUSD", "COINBASE:ETHUSD", "COINBASE:SOLUSD", "HYPERLIQUID:HYPEUSD.P"]),
                                          ("Macro", ["US10Y", "US02Y", "DXY", "SPY/QQQ", "NAS100"])] where !self.watchlists.contains(where: { $0.name == n }) {
                            self.watchlists.append(Watchlist(name: n, symbols: syms))
                        }
                        pickList()
                    case "collapse": pickList(); if !self.isCollapsed(arg) { self.toggleCollapsed(arg) }
                    case "type": if let t = ChartType.allCases.first(where: { $0.rawValue.lowercased().hasPrefix(arg.lowercased()) }) { self.chartStyle.type = t }
                    case "log": self.logScale = true
                    case "pct": self.percentScale = true
                    case "invert": self.inverted = true
                    case "noauto": self.autoScale = false
                    case "zoom": if let z = Double(arg), let sym = self.selectedSymbol { self.zoomBars[sym] = z; self.priceScaleVersion += 1 }
                    case "undo": self.autoScale.toggle(); try? await Task.sleep(for: .seconds(1.2)); self.autoScale.toggle()
                    case "layout": self.saveLayoutAs(arg)
                    case "strategy":
                        // After the options sheet loaded its chain (CHARTIZER_SHEET=options).
                        try? await Task.sleep(for: .seconds(2))
                        for _ in 0..<60 where self.options.chain == nil && self.options.spot <= 0 { try? await Task.sleep(for: .milliseconds(500)) }
                        if let p = StrategyPreset.allCases.first(where: { $0.rawValue.lowercased() == arg.replacingOccurrences(of: "_", with: " ").lowercased() }) { await self.applyPreset(p) }
                    default: break
                    }
                }
                pickList()
            }
        }
        // CHARTIZER_SYMBOL_SEQ=A,B,C switches symbol every 5s (captures of symbol switching).
        if let seq = env["CHARTIZER_SYMBOL_SEQ"]?.split(separator: ",").map(String.init), !seq.isEmpty {
            Task { @MainActor [weak self] in
                for s in seq { self?.selectedSymbol = s; try? await Task.sleep(for: .seconds(5)) }
            }
        }
        loaded = true
        save()
        cryptoStream.onTicks = { [weak self] ticks in self?.applyCryptoTicks(ticks) }
        // When the exchanges' market lists arrive (first run / daily), crypto symbols may move to another exchange.
        NotificationCenter.default.addObserver(forName: CryptoDirectory.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.cryptoBaselineAt = .distantPast
                if let s = self.selectedSymbol, SymbolMap.cryptoProduct(s) != nil || IndexCFD.perpBacked(s) { await self.loadBars() }
                await self.refreshQuotes()
            }
        }
        // A broker connected, disconnected or reordered (Settings → Data sources): load prices again from the new order.
        NotificationCenter.default.addObserver(forName: BrokerHub.configChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reloadAll() }
        }
        startTimer()
        Task { await reloadAll() }
    }

    private func save() {
        guard loaded else { return }
        LocalWatchlists.save(watchlists, selected: selectedListID)
        scheduleUISave()
    }

    // MARK: Data

    @ObservationIgnored private var tokenCache: String?
    var tradierToken: String {
        get {
            if tokenCache == nil { tokenCache = Keychain.read("tradier") ?? "" }
            return tokenCache!
        }
        set { Keychain.write("tradier", newValue); tokenCache = newValue; Task { await reloadAll() } }
    }

    var dataProvider: DataProvider {
        // Crypto -> Coinbase, "AAPL/COST"-style expressions, stocks -> Yahoo (or Tradier when chosen).
        // Stocks, ETFs, indices: connected brokers first (Settings → Data sources), Yahoo for the rest.
        RoutedProvider(stocks: BrokerFirstProvider(fallback: YahooProvider()))
    }

    // MARK: Chart UI state used by App/ChartView (missing from the v2 Store.swift)
    var searchText = ""
    var showSearch = false
    /// AI control (Control.swift): undo snapshots, the "Changed by AI agent" toast, and panel open requests.
    @ObservationIgnored var agentUndo: [AgentSnapshot] = []
    var agentToast: AgentToast?
    var panelRequest: PanelRequest?
    var searchForCompare = false
    var activeTool: DrawingTool?
    var locked = false { didSet { scheduleUISave() } }
    var logScale = false { didSet { scheduleUISave() } }
    var percentScale = false { didSet { scheduleUISave(); percentFromCompare = false } }
    /// True while % scale is on only because a compare turned it on.
    @ObservationIgnored private var percentFromCompare = false
    var inverted = false { didSet { scheduleUISave() } }
    var autoScale = true { willSet { if newValue != autoScale { noteUserChange() } } didSet { scheduleUISave() } }
    /// Extended trading hours (pre/post-market) on intraday stock charts.
    var extendedHours: Bool = LocalPrefs.shared.bool("chart.eth") {
        didSet {
            guard oldValue != extendedHours else { return }
            LocalPrefs.shared.set(extendedHours, forKey: "chart.eth")
            if interval.isIntraday { Task { await loadBars() } }
        }
    }
    /// Starred timeframes shown in the top bar, saved in prefs.json "tf.favorites".
    var favoriteIntervals: [Interval] = {
        LocalPrefs.shared.strings("tf.favorites").compactMap(Interval.init(rawValue:))
    }()
    func toggleFavorite(_ iv: Interval) {
        var set = Set(favoriteIntervals)
        if set.contains(iv) { set.remove(iv) } else { set.insert(iv) }
        favoriteIntervals = Interval.allCases.filter(set.contains)
        LocalPrefs.shared.set(favoriteIntervals.map(\.rawValue), forKey: "tf.favorites")
    }
    var drawings: [String: [Drawing]] = [:] { willSet { noteUserChange() } didSet { scheduleUISave() } }   // by symbol
    /// Saved layouts (layouts.json) and which one is in use.
    var layouts: [ChartLayout] = []
    var currentLayoutID: UUID = ChartLayout.defaultID
    var layoutIncludesSymbol = false
    /// Chart type and candle colors.
    @ObservationIgnored private var suspectTicks: [String: [Double]] = [:]
    @ObservationIgnored private var lastHealReload = Date.distantPast
    var chartStyle: ChartStyle = Defaults.chartStyle { willSet { noteUserChange() } didSet { scheduleUISave() } }
    /// The chart theme showing now (Theme.swift): the light or the dark one, by `appearance`. Set through
    /// `pickTheme`, `appearance`, `lightTheme` and `darkTheme`.
    private(set) var chartTheme: String = Defaults.chartTheme {
        didSet { ThemeState.shared.id = chartTheme; if oldValue != chartTheme { scheduleUISave() } }
    }
    /// Match system, always light or always dark; synced.
    var appearance: AppearanceMode = Defaults.appearance {
        willSet { if newValue != appearance { noteUserChange() } }
        didSet {
            ThemeState.shared.followsSystem = appearance == .system
            if appearance == .system { ThemeState.shared.systemDark = SystemAppearance.isDark }
            updateTheme(); if oldValue != appearance { scheduleUISave() }
        }
    }
    /// The theme for light mode and the one for dark mode; synced.
    var lightTheme: String = Defaults.lightTheme {
        willSet { if newValue != lightTheme { noteUserChange() } }
        didSet { updateTheme(); if oldValue != lightTheme { scheduleUISave() } }
    }
    var darkTheme: String = Defaults.darkTheme {
        willSet { if newValue != darkTheme { noteUserChange() } }
        didSet { updateTheme(); if oldValue != darkTheme { scheduleUISave() } }
    }
    /// Light or dark now: the system's under Match system.
    var showsDark: Bool {
        switch appearance {
        case .system: ThemeState.shared.systemDark
        case .light: false
        case .dark: true
        }
    }
    private func updateTheme() {
        let id = showsDark ? darkTheme : lightTheme
        if chartTheme != id { chartTheme = id }
    }
    /// A custom theme was deleted (here, by sync or undo): its variants fall back to Paper's.
    func dropMissingCustomThemes() {
        if ChartTheme.named(lightTheme) == nil { lightTheme = ChartTheme.paper.id }
        if ChartTheme.named(darkTheme) == nil { darkTheme = ChartTheme.paperDark.id }
    }
    /// New custom theme from a family (default: the current one), picked at once.
    @discardableResult func createCustomTheme(name: String = "My theme", from base: String? = nil) -> CustomTheme {
        let fam = base.flatMap(ChartTheme.family) ?? ChartTheme.family(chartTheme) ?? ChartTheme.builtInFamilies[0]
        let t = CustomThemes.shared.create(name: name, from: fam)
        pickFamily(t.id)
        return t
    }
    func deleteCustomTheme(_ id: String) {
        CustomThemes.shared.delete(id)
        dropMissingCustomThemes()
    }
    /// A theme family: its light and its dark variant.
    func pickFamily(_ id: String) {
        guard let f = ChartTheme.family(id) else { return }
        lightTheme = f.light.id; darkTheme = f.dark.id
    }
    /// A theme picked from the list becomes the light or the dark theme, by its kind. Under Always light / dark, a
    /// theme of the other kind switches to that mode, so the pick shows.
    func pickTheme(_ id: String) {
        guard let t = ChartTheme.named(id) else { return }
        if t.dark { darkTheme = t.id } else { lightTheme = t.id }
        if appearance == .light, t.dark { appearance = .dark }
        if appearance == .dark, !t.dark { appearance = .light }
    }
    /// The system switched between light and dark.
    func systemAppearanceChanged(_ dark: Bool) {
        guard ThemeState.shared.systemDark != dark else { return }
        ThemeState.shared.systemDark = dark
        updateTheme()
    }
    /// Light and dark themes from settings.json, or from the single theme saved before there were two.
    private func applyAppearance(_ u: UIState) {
        let r = Self.resolvedAppearance(u, families: LocalPrefs.shared.bool("themes.families"))
        if !LocalPrefs.shared.bool("themes.families") { LocalPrefs.shared.set(true, forKey: "themes.families") }
        if lightTheme != r.light { lightTheme = r.light }
        if darkTheme != r.dark { darkTheme = r.dark }
        if appearance != r.mode { appearance = r.mode }
        updateTheme()
    }
    /// The light and dark themes and the mode a settings.json gives; `families`: prefs "themes.families" is set.
    /// ui_state.rs `resolved_appearance`; the old single theme's family is looked up here (custom themes included).
    static func resolvedAppearance(_ u: UIState, families: Bool) -> (light: String, dark: String, mode: AppearanceMode) {
        // Before light and dark themes there was one: both variants of its family.
        let old = u.theme.flatMap(ChartTheme.family)
        var req: [String: Any] = ["families": families]
        req["lightTheme"] = u.lightTheme; req["darkTheme"] = u.darkTheme; req["appearance"] = u.appearance?.rawValue
        req["oldLight"] = old?.light.id; req["oldDark"] = old?.dark.id
        let r = RustCore.call("uiAppearance", req)
        let l = r?["light"] as? String ?? Defaults.lightTheme
        let d = r?["dark"] as? String ?? Defaults.darkTheme
        let m = (r?["mode"] as? String).flatMap(AppearanceMode.init(rawValue:)) ?? Defaults.appearance
        return (l, d, m)
    }
    /// Back to the theme's colors: candle colors, moving averages and indicators lose the colors picked by hand.
    func resetColorsToTheme() {
        let d = ChartStyle()
        chartStyle.upBody = d.upBody; chartStyle.downBody = d.downBody; chartStyle.upBorder = d.upBorder
        chartStyle.downBorder = d.downBorder; chartStyle.upWick = d.upWick; chartStyle.downWick = d.downWick
        chartStyle.lineColor = d.lineColor; chartStyle.upColor = d.upColor; chartStyle.downColor = d.downColor
        for i in movingAverages.indices { movingAverages[i].colorHex = Palette.movingAverages[i % Palette.movingAverages.count] }
        for i in studies.indices { studies[i].colorHex = studies[i].kind.defaultColor }
    }
    /// Indicators from the library (Bollinger Bands, RSI, MACD…), in the order added.
    var studies: [Study] = [] { willSet { noteUserChange() } didSet { scheduleUISave() } }

    /// Chart zoom as the number of bars across the chart, anchored to the latest bar: per chart and timeframe
    /// ("<chart id>|<timeframe>"), plus the last zoom used on each timeframe ("*|<timeframe>") for charts that
    /// have none of their own yet. Saved in settings.json; none means the shipped default.
    var zoomBars: [String: Double] = [:] { didSet { scheduleUISave() } }
    /// Bumped when the price scale is set from outside (agent, undo), so the live chart drops its dragged range.
    var priceScaleVersion = 0
    func zoom(_ cell: UUID, _ iv: Interval) -> Double? { zoomBars["\(cell)|\(iv.rawValue)"] ?? zoomBars["*|\(iv.rawValue)"] }
    /// Zoom as candle width in points per bar ("<chart id>|w"), the same on every timeframe, plus the last width
    /// used ("*|w") for charts that have none of their own yet. The per-timeframe bar counts above are older saves,
    /// used once and then replaced by a width.
    /// Fixed price scale (auto off) as stretch and shift, per chart ("<chart id>|ps", "|pc").
    func priceScale(_ cell: UUID) -> PriceScale? {
        zoomBars["\(cell)|ps"].map { PriceScale(stretch: $0, shift: zoomBars["\(cell)|pc"] ?? 0) }
    }
    func setPriceScale(_ p: PriceScale?, cell: UUID) {
        let v = Self.clampedPriceScale(p)
        guard zoomBars["\(cell)|ps"] != v.stretch || zoomBars["\(cell)|pc"] != v.shift else { return }
        noteUserChange()
        zoomBars["\(cell)|ps"] = v.stretch
        zoomBars["\(cell)|pc"] = v.shift == 0 ? nil : v.shift
    }
    /// A fixed price scale as saved: stretch 0.05–20 and shift ±20, to three decimals.
    /// ui_state.rs `price_scale` (the doubles cross as bit patterns, so NaN and infinities do too).
    nonisolated static func clampedPriceScale(_ p: PriceScale?) -> (stretch: Double?, shift: Double?) {
        guard let p, let r = RustCore.call("uiPriceScale", ["stretch": p.stretch.bitPattern, "shift": p.shift.bitPattern]),
              let s = (r["stretch"] as? NSNumber)?.uint64Value, let c = (r["shift"] as? NSNumber)?.uint64Value else { return (nil, nil) }
        return (Double(bitPattern: s), Double(bitPattern: c))
    }
    func zoomWidth(_ cell: UUID) -> Double? { zoomBars["\(cell)|w"] ?? zoomBars["*|w"] }
    func setZoomWidth(_ w: Double, cell: UUID) {
        let v = (min(max(w, 0.2), 80) * 100).rounded() / 100
        guard zoomBars["\(cell)|w"] != v || zoomBars["*|w"] != v else { return }
        zoomBars["\(cell)|w"] = v
        zoomBars["*|w"] = v
    }
    func setZoom(_ bars: Double, cell: UUID, _ iv: Interval) {
        let v = (bars * 10).rounded() / 10
        guard zoomBars["\(cell)|\(iv.rawValue)"] != v || zoomBars["*|\(iv.rawValue)"] != v else { return }
        zoomBars["\(cell)|\(iv.rawValue)"] = v
        zoomBars["*|\(iv.rawValue)"] = v
    }
    /// The active chart of the live window, which the top bar and agents act on.
    var activeCellID: UUID? {
        guard let w = windowIndex(liveWindow) else { return nil }
        let st = chartWindows[w]
        return st.cellIDs.indices.contains(st.active) ? st.cellIDs[st.active] : nil
    }
    func addStudy(_ k: StudyKind) { studies.append(newStudy(k)) }

    /// A VWAP that starts at this bar.
    func addAnchoredVWAP(at t: Date) {
        var st = newStudy(.vwap)
        st.vw?.anchor = VWAPAnchor.date(t).raw
        studies.append(st)
    }

    /// A new indicator; a second VWAP (or more) takes the next color of the theme's series palette.
    func newStudy(_ k: StudyKind) -> Study {
        // The person's saved default for this indicator, if they saved one ("Save as my default").
        if var t = IndicatorDefaults.template(k) { t.id = UUID(); return t.validated }
        var st = Study(k)
        if k == .vwap {
            let used = Set(studies.filter { $0.kind == .vwap }.map { $0.colorHex.uppercased() })
            let order = [Palette.magenta, Palette.blue, Palette.orange, Palette.teal, Palette.purple, Palette.green, Palette.pink, Palette.brown]
            st.colorHex = order.first { !used.contains($0.uppercased()) } ?? Palette.magenta
        }
        return st
    }
    /// Moves a pane indicator above (-1) or below (+1) the neighbouring pane.
    /// The pane stack top to bottom: indicator ids, with nil for the price chart.
    static func paneStack(_ studies: [Study]) -> [UUID?] {
        let panes = studies.filter { !$0.kind.overlay }
        return panes.filter { $0.abovePrice == true }.map(\.id) + [nil] + panes.filter { $0.abovePrice != true }.map(\.id)
    }
    /// Move a pane (an indicator id, or nil for the price chart) up (-1) or down (+1) in the stack.
    func movePane(_ id: UUID?, by d: Int) {
        var stack = Self.paneStack(studies)
        guard let k = stack.firstIndex(of: id), stack.indices.contains(k + d) else { return }
        stack.swapAt(k, k + d)
        setPaneStack(stack)
    }
    /// Put the panes in this order (nil = the price chart); overlays keep their places.
    func setPaneStack(_ stack: [UUID?]) {
        let price = stack.firstIndex(of: nil) ?? 0
        var byID = Dictionary(uniqueKeysWithValues: studies.map { ($0.id, $0) })
        for (k, id) in stack.enumerated() { if let id { byID[id]?.abovePrice = k < price ? true : nil } }
        let ordered = stack.compactMap { $0 }.compactMap { byID[$0] }
        var it = ordered.makeIterator()
        let new = studies.map { $0.kind.overlay ? $0 : (it.next() ?? $0) }
        if new != studies { studies = new }
    }
    func setPaneHeight(_ id: UUID, _ h: Double) {
        if let i = studies.firstIndex(where: { $0.id == id }) { studies[i].paneHeight = h }
    }
    func removeStudy(_ id: UUID) { studies.removeAll { $0.id == id }; hiddenSeries.remove("st:\(id)") }
    var compareSymbols: [String] = [] {
        willSet { noteUserChange() }
        didSet {
            guard oldValue != compareSymbols else { return }
            scheduleUISave()
            // Back to the $ axis once the last compare is removed (comparing switched it to %).
            // Only undoes the switch the compare made: if the user had chosen %, it stays.
            if compareSymbols.isEmpty, !oldValue.isEmpty, percentFromCompare { percentScale = false }
            Task { await loadCompares() }
        }
    }
    var compareBars: [String: [Bar]] = [:]

    func addCompare(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: " ", with: "")
        guard !s.isEmpty, s != selectedSymbol, !compareSymbols.contains(s) else { return }
        compareSymbols.append(s)
        if !percentScale { percentScale = true; percentFromCompare = true }   // comparing switches to % scale
    }

    func loadCompares() async {
        let syms = compareSymbols, iv = interval, dp = dataProvider
        var out: [String: [Bar]] = [:]
        for s in syms { out[s] = (try? await BarCache.shared.bars(s, iv, maxAge: 15, provider: dp)) ?? [] }
        guard syms == compareSymbols, iv == interval else { return }
        compareBars = out
    }

    func addDrawing(_ d: Drawing) {
        guard let s = selectedSymbol else { return }
        drawings[s, default: []].append(d)
    }

    func updateDrawing(_ d: Drawing) {
        guard let s = selectedSymbol, let i = drawings[s]?.firstIndex(where: { $0.id == d.id }) else { return }
        drawings[s]![i] = d
    }

    func removeDrawing(_ id: UUID) {
        guard let s = selectedSymbol else { return }
        drawings[s]?.removeAll { $0.id == id }
    }

    func reloadAll() async {
        await loadBars()
        await refreshQuotes()
    }

    func loadBars() async {
        guard let sym = selectedSymbol else { bars = []; return }
        loading = true
        defer { loading = false }
        do {
            let newSymbol = sym != barsSymbol
            let iv = interval
            // Another chart may already have this symbol and timeframe: show it at once, then refresh.
            if newSymbol || bars.isEmpty, let cached = BarCache.shared.peek(sym, iv) { bars = cached; barsSymbol = sym; events = [] }
            let b = try await BarCache.shared.bars(sym, iv, maxAge: 15, provider: dataProvider)
            guard sym == selectedSymbol, iv == interval else { return }   // user moved on
            if newSymbol { events = [] }
            bars = b
            barsSymbol = sym
            // Debug: CHARTIZER_DRAW_RANGES=n draws n overlapping date & price ranges on the latest bars (label placement).
            if let n = ProcessInfo.processInfo.environment["CHARTIZER_DRAW_RANGES"].flatMap(Int.init), drawings[sym]?.isEmpty ?? true, b.count > 60 {
                for k in 0..<n {
                    let i0 = b.count - 50 + k * 4, i1 = min(b.count - 1, i0 + 30)
                    addDrawing(Drawing(tool: .priceRange, a: ChartPoint(time: b[i0].time, price: b[i0].close * (1 - 0.01 * Double(k))),
                                       b: ChartPoint(time: b[i1].time, price: b[i1].close * (1.05 + 0.005 * Double(k)))))
                }
            }
            if newSymbol {
                Task { [dataProvider] in
                    let ev = (try? await dataProvider.events(symbol: sym)) ?? []
                    if sym == self.selectedSymbol { self.events = ev }
                }
            }
            error = nil
            lastFullBarLoad = Date()
            if !compareSymbols.isEmpty { Task { await loadCompares() } }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refreshQuotes() async {
        var syms = (currentList?.symbols ?? []).filter { !$0.hasPrefix("###") }
        if let s = selectedSymbol, !syms.contains(s) { syms.append(s) }
        for s in gridSymbols.sorted() where !syms.contains(s) && Expr.parse(s) == nil { syms.append(s) }
        updateCryptoSubscriptions()
        // Streamed crypto pairs don't need polling, except every 5 min to refresh the 00:00 UTC baseline.
        let refreshBaseline = Date().timeIntervalSince(cryptoBaselineAt) > 300
        if refreshBaseline { cryptoBaselineAt = Date() } else {
            syms.removeAll { s in
                guard let p = CryptoDirectory.shared.resolveLive(s), let t = cryptoStream.lastTickAt[p.key] else { return false }
                return Date().timeIntervalSince(t) < 60 && quotes[s] != nil
            }
        }
        guard !syms.isEmpty else { return }
        do {
            let q = try await dataProvider.quotes(symbols: syms).filter { acceptPrice($0.key, $0.value.price) }
            quotes.merge(q) { _, new in new }
            lastUpdate = Date()
            patchLastBar()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Every crypto pair in any watchlist, plus the chart and its compares.
    func updateCryptoSubscriptions() {
        var all = Set(watchlists.flatMap(\.symbols)).union(gridSymbols)
        if let s = selectedSymbol { all.insert(s) }
        all.formUnion(compareSymbols)
        cryptoStream.setPairs(Set(all.compactMap { CryptoDirectory.shared.resolveLive($0) }))
    }

    /// Websocket ticks (coalesced, ≤4/s): update quotes and the chart's last candle, rolling to a new candle
    /// when a tick falls past the current one's end.
    private func applyCryptoTicks(_ ticks: [String: CryptoStream.Tick]) {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let symbols = Set(watchlists.flatMap(\.symbols) + [selectedSymbol].compactMap { $0 } + compareSymbols).union(gridSymbols)
        for s in symbols {
            guard let p = CryptoDirectory.shared.resolveLive(s), let t = ticks[p.key], acceptPrice(s, t.price) else { continue }
            let prev = quotes[s]?.previousClose ?? t.price
            quotes[s] = Quote(price: t.price, previousClose: prev)
            guard s == selectedSymbol, s == barsSymbol, Expr.parse(s) == nil, let last = bars.last else { continue }
            let rolls: Bool
            if let m = interval.minutes { rolls = t.time >= last.time.addingTimeInterval(Double(m * 60)) }
            else if interval == .d1 { rolls = !utc.isDate(t.time, inSameDayAs: last.time) }
            else { rolls = false }
            if rolls {
                var start = t.time
                if let m = interval.minutes {
                    let step = Double(m * 60)
                    start = last.time.addingTimeInterval((t.time.timeIntervalSince(last.time) / step).rounded(.down) * step)
                } else { start = utc.startOfDay(for: t.time) }
                bars.append(Bar(time: start, open: t.price, high: t.price, low: t.price, close: t.price, volume: t.size))
            } else {
                bars[bars.count - 1] = Bar(time: last.time, open: last.open, high: max(last.high, t.price),
                                           low: min(last.low, t.price), close: t.price, volume: last.volume + t.size)
            }
        }
    }

    /// Bad-tick guard for every live price (quotes and websocket trades): a price more than 20 % (crypto) or 12 %
    /// (everything else) away from the chart's last close, or the last accepted price, is held back until three in a
    /// row agree with each other; the chart's bars are reloaded meanwhile, so a real move shows from the exchange's
    /// own candles. Rejections are logged (CHARTIZER_TICKLOG=1 or Console).
    func acceptPrice(_ s: String, _ p: Double) -> Bool {
        guard p.isFinite, p > 0 else { return false }
        let ref = (s == barsSymbol ? bars.last?.close : nil) ?? quotes[s]?.price
        guard let ref, ref > 0 else { return true }
        let limit = CryptoDirectory.shared.resolve(s) != nil || SymbolMap.cryptoProduct(s) != nil ? 0.20 : 0.12
        if abs(p / ref - 1) <= limit { suspectTicks[s] = nil; return true }
        var held = suspectTicks[s] ?? []
        if let first = held.first, abs(p / first - 1) > 0.02 { held = [] }
        held.append(p)
        suspectTicks[s] = held
        FileHandle.standardError.write("[ticks] \(s): held back \(p) (reference \(ref), \(held.count) in a row)\n".data(using: .utf8)!)
        if s == barsSymbol, Date().timeIntervalSince(lastHealReload) > 60 {
            lastHealReload = Date()
            Task { await loadBars() }
        }
        if held.count >= 3 { suspectTicks[s] = nil; return true }
        return false
    }

    /// Moves the newest bar with the latest quote so the chart ticks between full reloads.
    private func patchLastBar() {
        guard let sym = barsSymbol, sym == selectedSymbol, let q = quotes[sym], let last = bars.last else { return }
        bars[bars.count - 1] = Bar(time: last.time, open: last.open, high: max(last.high, q.price),
                                   low: min(last.low, q.price), close: q.price, volume: last.volume)
    }

    private func startTimer() {
        timer = Task { [weak self] in
            while !Task.isCancelled {
                let active = Platform.appActive
                try? await Task.sleep(for: .seconds(active ? 5 : 30))
                guard let self else { return }
                await self.refreshQuotes()
                self.refreshFeeds()
                // Intraday bars: full refresh each minute so new candles appear.
                if self.interval.isIntraday, Date().timeIntervalSince(self.lastFullBarLoad) > 60 {
                    await self.loadBars()
                }
            }
        }
    }

    // MARK: Watchlist editing

    func addSymbol(_ raw: String) {
        guard let s = applyListEdit(["op": "addSymbol", "raw": raw]) else { return }
        selectedSymbol = s
        Task { await refreshQuotes() }
    }

    func removeSymbol(_ s: String) { applyListEdit(["op": "remove", "symbol": s]) }

    // MARK: View state saved across launches (~/Library/Application Support/Chartizer/settings.json)

    struct UIState: Codable {
        var locked = false, logScale = false, percentScale = false, inverted = false, autoScale = true
        var compareSymbols: [String] = []
        var drawings: [String: [Drawing]] = [:]
        var watchlistWidth: Double?
        var studies: [Study]?
        var symbol: String?
        var interval: Interval?
        var movingAverages: [MovingAverage]?
        var provider: ProviderKind?
        var chartStyle: ChartStyle?
        /// The theme showing when saved (before light and dark themes, the only one).
        var theme: String?
        var appearance: AppearanceMode?
        var lightTheme: String?
        var darkTheme: String?
        var zoom: [String: Double]?
    }
    @ObservationIgnored private var uiLoaded = false
    var uiLoadedForUndo: Bool { uiLoaded }
    @ObservationIgnored private var uiSaveTask: Task<Void, Never>?

    static var settingsURL: URL { LocalWatchlists.url.deletingLastPathComponent().appendingPathComponent("settings.json") }

    private func loadUIState() {
        // Missing or unreadable file: keep the defaults.
        if let d = try? Data(contentsOf: Self.settingsURL), let u = Self.decodeUIState(d) {
            locked = u.locked; logScale = u.logScale; inverted = u.inverted; autoScale = u.autoScale
            drawings = u.drawings
            compareSymbols = u.compareSymbols
            percentScale = u.percentScale
            studies = u.studies ?? Defaults.studies
            if let v = u.symbol { selectedSymbol = v }
            if let v = u.interval { interval = v }
            if let v = u.movingAverages { movingAverages = Self.dedupedAverages(v) }
            if let v = u.provider { provider = v }
            chartStyle = u.chartStyle ?? Defaults.chartStyle
            applyAppearance(u)
            zoomBars = u.zoom ?? [:]
            if let w = Self.savedWidth(u.watchlistWidth) { savedWatchlistWidth = CGFloat(w); watchlistWidth = CGFloat(w) }
            if !compareSymbols.isEmpty { Task { await loadCompares() } }
        }
        uiLoaded = true
    }

    /// settings.json without what is per device (symbol, timeframe, compares, panel width), after a sync.
    func reloadSharedUIState() {
        MagnetState.shared.reload()
        guard let d = try? Data(contentsOf: Self.settingsURL), let u = Self.decodeUIState(d) else { return }
        if locked != u.locked { locked = u.locked }
        if logScale != u.logScale { logScale = u.logScale }
        if inverted != u.inverted { inverted = u.inverted }
        if autoScale != u.autoScale { autoScale = u.autoScale }
        if percentScale != u.percentScale { percentScale = u.percentScale }
        if drawings != u.drawings { drawings = u.drawings }
        if let v = u.studies, studies != v { studies = v }
        if let v = u.movingAverages.map(Self.dedupedAverages), movingAverages != v { movingAverages = v }
        if let v = u.chartStyle, chartStyle != v { chartStyle = v }
        applyAppearance(u)
        if let v = u.zoom, zoomBars != v { zoomBars = v }
    }

    /// A saved watchlist width that can be used (a number, at least 150).
    nonisolated static func savedWidth(_ w: Double?) -> Double? {
        guard let w else { return nil }
        let r = RustCore.call("uiSavedWidth", ["width": w.bitPattern])
        return (r?["width"] as? NSNumber).map { Double(bitPattern: $0.uint64Value) }
    }

    /// settings.json read as before (ui_state.rs `settings_load`: Swift's decoder's rules); the typed state is built from
    /// the core's normalized text, nil when the file can't be read.
    nonisolated static func decodeUIState(_ d: Data) -> UIState? {
        guard let t = RustCore.call("uiLoad", ["text": String(decoding: d, as: UTF8.self)])?["state"] as? String else { return nil }
        return try? JSONDecoder().decode(UIState.self, from: Data(t.utf8))
    }

    /// settings.json's text (ui_state.rs `settings_text`: Swift's encoder, pretty printed with sorted keys).
    nonisolated static func settingsText(_ u: UIState) -> String? {
        RustCore.encoded(u).flatMap { RustCore.call("uiText", ["state": $0])?["text"] as? String }
    }

    private func scheduleUISave() {
        guard uiLoaded else { return }
        uiSaveTask?.cancel()
        uiSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveUIStateNow()
            // The live chart's cell too: on launch it is read back from windows.json, so a change saved only to
            // settings.json was lost if the app didn't quit normally.
            self?.saveGridNow()
        }
    }

    /// Everything back to the shipped defaults (Defaults.swift). Watchlists, drawings and layouts are kept.
    func resetToDefaults() {
        locked = Defaults.locked; logScale = Defaults.logScale; percentScale = Defaults.percentScale
        inverted = Defaults.inverted; autoScale = Defaults.autoScale
        movingAverages = Defaults.movingAverages; studies = Defaults.studies; interval = Defaults.interval
        IndicatorDefaults.clearAll()
        chartStyle = Defaults.chartStyle
        appearance = Defaults.appearance; lightTheme = Defaults.lightTheme; darkTheme = Defaults.darkTheme
        extHoursColor = Defaults.extHoursColor; extHoursOpacity = Defaults.extHoursOpacity
        zoomBars = [:]
        compareSymbols = []; compareBars = [:]
        if let w = windowIndex(liveWindow) {
            chartWindows[w].sync = GridSync(); chartWindows[w].showWatchlist = Defaults.showWatchlist
        }
        setPreset(.single)
        LocalPrefs.shared.reset()
        MagnetState.shared.mode = Defaults.magnetMode
        CloudSync.shared.setEnabled(Defaults.iCloudSync)
        hiddenSeries = []; collapsedSections = []; layerOrder = Defaults.layerOrder
        chartTimeZone = Defaults.chartTimeZone; showLocalTime = Defaults.showLocalTime; rightMargin = Defaults.rightMargin; LocalPrefs.shared.set(nil, forKey: "chart.timeZoneRecents")
        extendedHours = Defaults.extendedHours
        favoriteIntervals = Defaults.favoriteIntervals
        savedWatchlistWidth = nil
        colWidths = Store.defaultColWidths
        saveUIStateNow()
    }

    func saveUIStateNow() {
        guard uiLoaded else { return }
        let u = UIState(locked: locked, logScale: logScale, percentScale: percentScale, inverted: inverted, autoScale: autoScale,
                        compareSymbols: compareSymbols, drawings: drawings, watchlistWidth: savedWatchlistWidth.map(Double.init),
                        studies: studies, symbol: selectedSymbol, interval: interval, movingAverages: movingAverages,
                        provider: provider, chartStyle: chartStyle, theme: chartTheme,
                        appearance: appearance, lightTheme: lightTheme, darkTheme: darkTheme, zoom: zoomBars.isEmpty ? nil : zoomBars)
        guard let t = Self.settingsText(u) else { return }
        try? FileManager.default.createDirectory(at: Self.settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(t.utf8).write(to: Self.settingsURL, options: .atomic)
        LocalWatchlists.save(watchlists, selected: selectedListID)
    }

    // MARK: Watchlist UI state (saved in UserDefaults)

    /// Time zone of chart times (ChartTimeZone): exchange, utc, local or a zone id; saved in prefs "chart.timeZone".
    /// Portfolios charted as "PF:NAME" (Portfolio.swift), saved in portfolios.json.
    var portfolios: [Portfolio] = PortfoliosFile.load() {
        willSet { if newValue != portfolios { noteUserChange() } }
        didSet { if oldValue != portfolios { PortfoliosFile.save(portfolios); portfoliosChanged(from: oldValue) } }
    }

    /// Empty bars past the last candle (0–50).
    var rightMargin: Int = LocalPrefs.shared.int("chart.rightMargin") {
        willSet { if newValue != rightMargin { noteUserChange() } }
        didSet {
            if rightMargin != min(max(rightMargin, 0), 50) { rightMargin = min(max(rightMargin, 0), 50) }
            if oldValue != rightMargin { LocalPrefs.shared.set(rightMargin, forKey: "chart.rightMargin") }
        }
    }
    var showLocalTime: Bool = LocalPrefs.shared.bool("chart.showLocalTime") {
        willSet { if newValue != showLocalTime { noteUserChange() } }
        didSet { if oldValue != showLocalTime { LocalPrefs.shared.set(showLocalTime, forKey: "chart.showLocalTime") } }
    }
    var chartTimeZone: String = LocalPrefs.shared.string("chart.timeZone") {
        willSet { if newValue != chartTimeZone { noteUserChange() } }
        didSet { if oldValue != chartTimeZone { LocalPrefs.shared.set(chartTimeZone, forKey: "chart.timeZone") } }
    }

    /// Visual order on the price chart, back to front (Layers.swift), saved in prefs "chart.layers". Empty: shipped order.
    var layerOrder: [String] = LocalPrefs.shared.strings("chart.layers") {
        willSet { if newValue != layerOrder { noteUserChange() } }
        didSet { if oldValue != layerOrder { LocalPrefs.shared.set(layerOrder, forKey: "chart.layers") } }
    }
    /// The live chart's layer keys in shipped order.
    var presentLayers: [String] { Layers.present(studies: studies, hasAverages: !movingAverages.isEmpty, compares: compareSymbols) }
    /// The live chart's layers back to front.
    var resolvedLayers: [String] { Layers.resolve(layerOrder, present: presentLayers, studies: studies) }
    /// Moves a layer of the live chart; false when it can't move that way.
    @discardableResult func moveLayer(_ key: String, _ move: LayerMove) -> Bool {
        guard let o = Layers.moved(layerOrder, key: key, move, present: presentLayers, studies: studies) else { return false }
        layerOrder = o == Layers.present(studies: studies, hasAverages: !movingAverages.isEmpty, compares: compareSymbols) ? [] : o
        return true
    }

    /// Hidden chart legend items (averages, volume, compares), saved in UserDefaults "chart.hidden".
    var hiddenSeries: Set<String> = Set(LocalPrefs.shared.strings("chart.hidden"))
    func toggleHidden(_ key: String) {
        noteUserChange()
        if hiddenSeries.contains(key) { hiddenSeries.remove(key) } else { hiddenSeries.insert(key) }
        LocalPrefs.shared.set(Array(hiddenSeries), forKey: "chart.hidden")
    }

    /// Collapsed sections, keyed "<list id>|<section name>".
    var collapsedSections: Set<String> = Set(LocalPrefs.shared.strings("watchlist.collapsed"))
    func isCollapsed(_ section: String) -> Bool { collapsedSections.contains("\(currentList?.id.uuidString ?? "")|\(section)") }
    func toggleCollapsed(_ section: String) {
        let k = "\(currentList?.id.uuidString ?? "")|\(section)"
        if collapsedSections.contains(k) { collapsedSections.remove(k) } else { collapsedSections.insert(k) }
        LocalPrefs.shared.set(Array(collapsedSections), forKey: "watchlist.collapsed")
    }

    /// Symbol / Last / Chg% column widths.
    nonisolated static var defaultColWidths: [CGFloat] { Defaults.colWidths.map { CGFloat($0) } }
    var colWidths: [CGFloat] = LocalPrefs.shared.doubles("watchlist.colWidths").map { CGFloat($0) }
    /// Watchlist panel width (measured by the view); the columns are fitted to it.
    var watchlistWidth: CGFloat = 280
    /// Saved divider position, or nil on first run (then the watchlist gets ~24% of the window).
    private(set) var savedWatchlistWidth: CGFloat? { didSet { scheduleUISave() } }
    func setWatchlistWidth(_ w: CGFloat) { savedWatchlistWidth = w }
    /// Column widths fitted to the panel: Last and Chg% keep their saved widths (shrinking to fit when the panel is
    /// narrow), and Symbol takes whatever is left.
    var fittedColWidths: [CGFloat] {
        let avail = max(150, watchlistWidth - 2 * watchInset - 12)      // 12: list scroller gutter
        var w1 = colWidths[1], w2 = colWidths[2]
        let minSymbol: CGFloat = 78
        if avail - w1 - w2 < minSymbol {
            let k = max(0.6, (avail - minSymbol) / (w1 + w2))
            w1 = max(56, (w1 * k).rounded()); w2 = max(50, (w2 * k).rounded())
        }
        return [max(40, avail - w1 - w2), w1, w2]
    }
    func setColWidth(_ i: Int, _ w: CGFloat?) {
        colWidths[i] = max(36, w ?? Store.defaultColWidths[i])
        LocalPrefs.shared.set(colWidths.map(Double.init), forKey: "watchlist.colWidths")
    }

    func moveSymbols(from: IndexSet, to: Int) { applyListEdit(["op": "moveRows", "from": Array(from), "to": to]) }

    func addList(_ name: String) { applyListEdit(["op": "addList", "name": name, "id": UUID().uuidString]) }

    /// Reorders the list strip; the order is saved with the lists.
    func moveList(_ id: UUID, by delta: Int) { applyListEdit(["op": "moveList", "id": id.uuidString, "by": delta]) }

    func renameList(_ id: UUID, to name: String) { applyListEdit(["op": "renameList", "id": id.uuidString, "name": name]) }

    func deleteList(_ id: UUID) { applyListEdit(["op": "deleteList", "id": id.uuidString]) }

    func deleteCurrentList() { applyListEdit(["op": "deleteCurrentList"]) }
}

enum Keychain {
    static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Chartizer",
                                kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func write(_ key: String, _ value: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Chartizer",
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Ticker search for the type-anywhere box: built-in instruments and the user's watchlists first, then
/// continuous futures (CL1!), then Yahoo search (stocks, ETFs, futures, indices, FX, crypto).
struct SearchHit: Identifiable, Hashable {
    let symbol: String; let name: String; let exchange: String; var kind: String = ""
    var id: String { symbol }
}

/// Where a symbol trades, as a short name with a country flag ("🇯🇵 Tokyo", "🇺🇸 NASDAQ").
/// `code` is Yahoo's exchange code when known; otherwise it's worked out from the symbol.
enum ExchangeName {
    private static let byCode: [String: (String, String)] = [
        "NMS": ("🇺🇸", "NASDAQ"), "NGM": ("🇺🇸", "NASDAQ"), "NCM": ("🇺🇸", "NASDAQ"), "NAS": ("🇺🇸", "NASDAQ"),
        "NYQ": ("🇺🇸", "NYSE"), "PCX": ("🇺🇸", "NYSE Arca"), "ASE": ("🇺🇸", "NYSE American"), "BTS": ("🇺🇸", "Cboe BZX"),
        "PNK": ("🇺🇸", "OTC"), "OQB": ("🇺🇸", "OTC"), "OQX": ("🇺🇸", "OTC"),
        "JPX": ("🇯🇵", "Tokyo"), "TYO": ("🇯🇵", "Tokyo"), "OSA": ("🇯🇵", "Osaka"),
        "TAI": ("🇹🇼", "Taiwan"), "TWO": ("🇹🇼", "Taipei Exchange"),
        "KSC": ("🇰🇷", "Korea"), "KOE": ("🇰🇷", "KOSDAQ"),
        "HKG": ("🇭🇰", "Hong Kong"), "SHH": ("🇨🇳", "Shanghai"), "SHZ": ("🇨🇳", "Shenzhen"),
        "LSE": ("🇬🇧", "London"), "IOB": ("🇬🇧", "London IOB"),
        "GER": ("🇩🇪", "Xetra"), "FRA": ("🇩🇪", "Frankfurt"), "XETRA": ("🇩🇪", "Xetra"), "STU": ("🇩🇪", "Stuttgart"),
        "PAR": ("🇫🇷", "Euronext Paris"), "AMS": ("🇳🇱", "Euronext Amsterdam"), "BRU": ("🇧🇪", "Euronext Brussels"),
        "MIL": ("🇮🇹", "Milan"), "MCE": ("🇪🇸", "Madrid"), "EBS": ("🇨🇭", "SIX Swiss"), "STO": ("🇸🇪", "Stockholm"),
        "CPH": ("🇩🇰", "Copenhagen"), "OSL": ("🇳🇴", "Oslo"), "HEL": ("🇫🇮", "Helsinki"),
        "TOR": ("🇨🇦", "Toronto"), "VAN": ("🇨🇦", "TSX Venture"), "CNQ": ("🇨🇦", "CSE"),
        "ASX": ("🇦🇺", "ASX"), "NZE": ("🇳🇿", "NZX"), "NSI": ("🇮🇳", "India NSE"), "BSE": ("🇮🇳", "India BSE"),
        "SES": ("🇸🇬", "Singapore"), "SAO": ("🇧🇷", "B3 São Paulo"), "MEX": ("🇲🇽", "Mexico"), "JNB": ("🇿🇦", "Johannesburg"),
        "TLV": ("🇮🇱", "Tel Aviv"), "SAU": ("🇸🇦", "Saudi"),
        "CME": ("🇺🇸", "CME"), "NYM": ("🇺🇸", "NYMEX"), "CMX": ("🇺🇸", "COMEX"), "CBT": ("🇺🇸", "CBOT"),
        "NYB": ("🇺🇸", "ICE US"), "ICE": ("🇺🇸", "ICE"), "CBO": ("🇺🇸", "Cboe"), "CCY": ("🌐", "FX"), "CCC": ("🌐", "Crypto"),
        "SNP": ("🇺🇸", "S&P"), "DJI": ("🇺🇸", "Dow Jones"), "WCB": ("🇺🇸", "Cboe"), "NIM": ("🇺🇸", "NASDAQ"),
    ]
    private static let bySuffix: [String: (String, String)] = [
        "T": ("🇯🇵", "Tokyo"), "TW": ("🇹🇼", "Taiwan"), "TWO": ("🇹🇼", "Taipei Exchange"), "KS": ("🇰🇷", "Korea"),
        "KQ": ("🇰🇷", "KOSDAQ"), "HK": ("🇭🇰", "Hong Kong"), "SS": ("🇨🇳", "Shanghai"), "SZ": ("🇨🇳", "Shenzhen"),
        "L": ("🇬🇧", "London"), "DE": ("🇩🇪", "Xetra"), "F": ("🇩🇪", "Frankfurt"), "PA": ("🇫🇷", "Euronext Paris"),
        "AS": ("🇳🇱", "Euronext Amsterdam"), "MI": ("🇮🇹", "Milan"), "MC": ("🇪🇸", "Madrid"), "SW": ("🇨🇭", "SIX Swiss"),
        "TO": ("🇨🇦", "Toronto"), "V": ("🇨🇦", "TSX Venture"), "AX": ("🇦🇺", "ASX"), "NS": ("🇮🇳", "India NSE"),
        "BO": ("🇮🇳", "India BSE"), "SI": ("🇸🇬", "Singapore"), "SA": ("🇧🇷", "B3 São Paulo"), "ST": ("🇸🇪", "Stockholm"),
        "CO": ("🇩🇰", "Copenhagen"), "OL": ("🇳🇴", "Oslo"), "HE": ("🇫🇮", "Helsinki"), "TA": ("🇮🇱", "Tel Aviv"),
    ]

    static func of(_ symbol: String, code: String? = nil, display: String? = nil) -> String {
        func fmt(_ p: (String, String)) -> String { p.0 + " " + p.1 }
        if let c = code?.uppercased(), let p = byCode[c] {
            if c == "CCC" || c == "CCY" { return fmt((p.0, display ?? p.1)) }
            return fmt(p)
        }
        if CapSeries.of(symbol) != nil { return "🌐 CoinMarketCap" }
        if let (exch, _, _) = SymbolMap.cryptoParts(symbol) {
            return "🌐 " + (exch.isEmpty ? "Crypto" : exch.capitalized.replacingOccurrences(of: "Okx", with: "OKX"))
        }
        if SymbolMap.dvolCurrency(symbol) != nil { return "🌐 Deribit" }
        if SymbolMap.fredSeries(symbol) != nil { return "🇺🇸 FRED" }
        if SymbolMap.cnbcSymbol(symbol) != nil { return "🌐 Bonds (CNBC)" }
        let y = SymbolMap.yahoo(symbol)
        // The exchange that lists the contract (CBOT, NYMEX, COMEX…), like a search hit carries.
        if let f = FuturesInfo.of(symbol) ?? (y.hasSuffix("=F") ? FuturesInfo.of(String(y.dropLast(2)) + "1!") : nil) {
            return "🇺🇸 " + f.exchange
        }
        if y.hasSuffix("=F") || symbol.hasSuffix("!") { return "🇺🇸 Futures" + (display.map { " · \($0)" } ?? "") }
        if y.hasSuffix("=X") { return "🌐 FX" }
        if let dot = y.lastIndex(of: "."), let p = bySuffix[String(y[y.index(after: dot)...])] { return fmt(p) }
        if let d = display, !d.isEmpty { return d }
        return y.hasPrefix("^") ? "Index" : ""
    }
}

/// Common instruments, matched by symbol, name or keywords ("crude", "2 year", "euro").
private let builtIn: [(String, String, String, String)] = [   // symbol, name, kind, extra keywords
    ("CL1!", "Crude Oil WTI Futures", "futures", "crude oil wti usoil"),
    ("CRYPTOCAP:TOTAL", "Crypto total market cap", "index", "crypto total market cap"),
    ("CRYPTOCAP:TOTAL2", "Crypto market cap excluding BTC", "index", "crypto total2 altcoins market cap"),
    ("CRYPTOCAP:TOTAL3", "Crypto market cap excluding BTC and ETH", "index", "crypto total3 altcoins market cap"),
    ("CRYPTOCAP:OTHERS", "Crypto market cap excluding the top 10", "index", "crypto others market cap"),
    ("CRYPTOCAP:BTC.D", "Bitcoin dominance, %", "index", "bitcoin btc dominance"),
    ("CRYPTOCAP:ETH.D", "Ether dominance, %", "index", "ether eth dominance"),
    ("CRYPTOCAP:USDT.D", "Tether dominance, %", "index", "tether usdt dominance stablecoin"),
    ("CRYPTOCAP:USDT + CRYPTOCAP:USDC", "USDT + USDC market cap", "index", "stablecoin usdt usdc market cap"),
    ("UKOIL", "Brent Crude Oil", "futures", "brent crude oil"),
    ("NG1!", "Natural Gas Futures", "futures", "natural gas natgas"),
    ("RB1!", "RBOB Gasoline Futures", "futures", "gasoline rbob"),
    ("GC1!", "Gold Futures", "futures", "gold xau"),
    ("SI1!", "Silver Futures", "futures", "silver xag"),
    ("HG1!", "Copper Futures", "futures", "copper"),
    ("PL1!", "Platinum Futures", "futures", "platinum"),
    ("ZC1!", "Corn Futures", "futures", "corn"),
    ("ZW1!", "Wheat Futures", "futures", "wheat"),
    ("ZS1!", "Soybean Futures", "futures", "soybeans soy"),
    ("KC1!", "Coffee Futures", "futures", "coffee"),
    ("LE1!", "Live Cattle Futures", "futures", "cattle"),
    ("ES1!", "E-mini S&P 500 Futures", "futures", "s&p sp500 spx es"),
    ("NQ1!", "E-mini Nasdaq-100 Futures", "futures", "nasdaq ndx nq"),
    ("YM1!", "E-mini Dow Futures", "futures", "dow"),
    ("RTY1!", "E-mini Russell 2000 Futures", "futures", "russell"),
    ("ZT1!", "2-Year T-Note Futures", "futures", "2 year treasury note"),
    ("ZN1!", "10-Year T-Note Futures", "futures", "10 year treasury note"),
    ("ZB1!", "30-Year T-Bond Futures", "futures", "30 year treasury bond"),
    ("VX1!", "VIX Futures", "futures", "vix volatility"),
    ("SPX", "S&P 500 Index", "index", "s&p sp500"),
    ("NDX", "Nasdaq-100 Index", "index", "nasdaq"),
    ("DJI", "Dow Jones Industrial Average", "index", "dow"),
    ("VIX", "CBOE Volatility Index", "index", "volatility"),
    ("DXY", "US Dollar Index", "index", "dollar"),
    ("US03MY", "US 3-Month Yield", "bond", "3 month 3m treasury bill"),
    ("US01Y", "US 1-Year Yield", "bond", "1 year 1y treasury"),
    ("US02Y", "US 2-Year Yield", "bond", "2 year 2y treasury"),
    ("US05Y", "US 5-Year Yield", "bond", "5 year 5y treasury"),
    ("US10Y", "US 10-Year Yield", "bond", "10 year 10y treasury"),
    ("US20Y", "US 20-Year Yield", "bond", "20 year 20y treasury"),
    ("US30Y", "US 30-Year Yield", "bond", "30 year 30y treasury"),
    ("DE10Y", "Germany 10-Year Yield", "bond", "bund germany"),
    ("JP10Y", "Japan 10-Year Yield", "bond", "jgb japan"),
    ("GB10Y", "UK 10-Year Gilt Yield", "bond", "gilt uk"),
    ("CN10Y", "China 10-Year Yield", "bond", "china"),
    ("EURUSD=X", "Euro / US Dollar", "FX", "euro eur eurusd"),
    ("USDJPY=X", "US Dollar / Japanese Yen", "FX", "yen jpy usdjpy"),
    ("GBPUSD=X", "British Pound / US Dollar", "FX", "pound sterling gbp gbpusd cable"),
    ("COINBASE:BTCUSD", "Bitcoin / US Dollar", "crypto", "bitcoin btc"),
    ("COINBASE:ETHUSD", "Ethereum / US Dollar", "crypto", "ethereum eth"),
    ("COINBASE:SOLUSD", "Solana / US Dollar", "crypto", "solana sol"),
]

/// Name of a built-in instrument (search table), e.g. US10Y → "US 10-Year Yield".
func builtInName(_ s: String) -> String? {
    let u = s.uppercased()
    return builtIn.first { $0.0.uppercased() == u || SymbolMap.display($0.0).uppercased() == u }?.1
}

func instrumentKind(_ s: String) -> String {
    if SymbolMap.cryptoProduct(s) != nil { return "crypto" }
    if SymbolMap.cnbcSymbol(s) != nil { return "bond" }
    if s.hasSuffix("1!") || s.hasSuffix("2!") || s.hasSuffix("=F") || FuturesInfo.of(s) != nil { return "futures" }
    if s.hasSuffix("=X") { return "FX" }
    if SymbolMap.yahoo(s).hasPrefix("^") { return "index" }
    if SymbolMap.fredSeries(s) != nil { return "econ" }
    return ""
}

/// The instant part of a search: built-in instruments, the watchlists and the crypto directory, with no network.
/// Shown as soon as a key is typed; `searchSymbols` adds the online results after.
func searchSymbolsLocal(_ q: String, watchlistSymbols: [String] = []) -> [SearchHit] {
    let raw = q.trimmingCharacters(in: .whitespaces)
    guard !raw.isEmpty else { return [] }
    let lq = raw.lowercased()
    var out: [SearchHit] = []
    var seen = Set<String>()
    func add(_ h: SearchHit) { if seen.insert(h.symbol).inserted { out.append(h) } }
    for (sym, name, kind, words) in builtIn {
        let disp = SymbolMap.display(sym).lowercased()
        if disp.hasPrefix(lq) || sym.lowercased().hasPrefix(lq) || (lq.count >= 2 && (name.lowercased().contains(lq) || words.contains(lq))) {
            add(SearchHit(symbol: sym, name: name, exchange: ExchangeName.of(sym), kind: kind))
        }
    }
    for s in watchlistSymbols where !s.hasPrefix("###") && SymbolMap.display(s).lowercased().hasPrefix(lq) {
        add(SearchHit(symbol: s, name: CapSeries.of(s)?.name ?? SymbolNames.shared.describe(s)?.name ?? SymbolNames.shared.legendLabel(s) ?? "",
                      exchange: ExchangeName.of(s), kind: instrumentKind(s)))
    }
    return out
}

func searchSymbols(_ q: String, watchlistSymbols: [String] = []) async -> [SearchHit] {
    let raw = q.trimmingCharacters(in: .whitespaces)
    guard !raw.isEmpty else { return [] }
    let lq = raw.lowercased(), uq = raw.uppercased()
    var out: [SearchHit] = []
    func add(_ h: SearchHit) {
        // A watchlist symbol whose name isn't known yet takes the name a later source gives it.
        if let i = out.firstIndex(where: { $0.symbol == h.symbol }) {
            if out[i].name.isEmpty, !h.name.isEmpty { out[i] = SearchHit(symbol: out[i].symbol, name: h.name, exchange: h.exchange, kind: out[i].kind.isEmpty ? h.kind : out[i].kind) }
        } else { out.append(h) }
    }

    // 1. Built-in instruments.
    for (sym, name, kind, words) in builtIn {
        let disp = SymbolMap.display(sym).lowercased()
        if disp.hasPrefix(lq) || sym.lowercased().hasPrefix(lq) || (lq.count >= 2 && (name.lowercased().contains(lq) || words.contains(lq))) {
            add(SearchHit(symbol: sym, name: name, exchange: ExchangeName.of(sym), kind: kind))
        }
    }
    // 2. Continuous futures typed as root + 1!/2! (CL1!, 6E1!, BTC1!).
    if uq.range(of: "^[A-Z0-9]{1,4}[12]!$", options: .regularExpression) != nil, !out.contains(where: { $0.symbol == uq }) {
        let y = SymbolMap.yahoo(uq)
        if let u = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(y.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? y)?range=5d&interval=1d") {
            var req = URLRequest(url: u, timeoutInterval: 6); req.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
            if let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let res = ((o["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first {
                let meta = res["meta"] as? [String: Any]
                out.insert(SearchHit(symbol: uq, name: (meta?["shortName"] as? String) ?? "\(uq.dropLast(2)) continuous futures",
                                     exchange: ExchangeName.of(uq, code: meta?["exchangeName"] as? String), kind: "futures"), at: 0)
            }
        }
    }
    // 3. Symbols already in the watchlists.
    for s in watchlistSymbols where !s.hasPrefix("###") && SymbolMap.display(s).lowercased().hasPrefix(lq) {
        add(SearchHit(symbol: s, name: CapSeries.of(s)?.name ?? SymbolNames.shared.describe(s)?.name ?? SymbolNames.shared.legendLabel(s) ?? "",
                      exchange: ExchangeName.of(s), kind: instrumentKind(s)))
    }
    // 3b. Crypto: every exchange that lists the coin, best first (Coinbase, Kraken, Binance, OKX).
    for p in CryptoDirectory.shared.search(raw) {
        add(SearchHit(symbol: p.symbol, name: "\(p.base) / \(p.quote == "USD" ? "US Dollar" : p.quote)\(p.perp ? " perpetual" : "")",
                      exchange: "🌐 " + p.venue.title, kind: p.perp ? "perp" : "crypto"))
    }
    // 4. Yahoo search: every instrument type.
    guard Expr.parse(raw) == nil, var c = URLComponents(string: "https://query2.finance.yahoo.com/v1/finance/search") else { return out }
    c.queryItems = [.init(name: "q", value: raw.replacingOccurrences(of: "!", with: "")),
                    .init(name: "quotesCount", value: "20"), .init(name: "newsCount", value: "0")]
    var req = URLRequest(url: c.url!)
    req.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
    guard let res = try? await URLSession.shared.data(for: req),
          let obj = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
          let quotes = obj["quotes"] as? [[String: Any]] else { return out }
    for q in quotes {
        guard let s = q["symbol"] as? String else { continue }
        let type = (q["quoteType"] as? String) ?? ""
        if type == "OPTION" { continue }   // option contracts can't be charted here
        var sym = s, kind = ""
        switch type {
        case "CRYPTOCURRENCY": sym = "COINBASE:" + s.replacingOccurrences(of: "-", with: ""); kind = "crypto"
        case "FUTURE": kind = "futures"; if s.hasSuffix("=F") { sym = String(s.dropLast(2)) + "1!" }
        case "INDEX": kind = "index"
        case "CURRENCY": kind = "FX"
        case "ETF": kind = "ETF"
        case "MUTUALFUND": kind = "fund"
        case "EQUITY": kind = "stock"
        default: kind = type.lowercased()
        }
        var name = (q["shortname"] as? String) ?? (q["longname"] as? String) ?? ""
        // "Micro Gold Futures,Feb-2027": the continuous 1! symbol has no fixed month; drop it.
        if kind == "futures", let r = name.range(of: #",\s*[A-Z][a-z]{2}-\d{2,4}$"#, options: .regularExpression) {
            name.removeSubrange(r)
        }
        add(SearchHit(symbol: sym, name: name,
                      exchange: ExchangeName.of(s, code: q["exchange"] as? String, display: q["exchDisp"] as? String), kind: kind))
    }
    return out
}

/// One symbol's live quote, observed individually by the views that show it.
@MainActor @Observable
final class QuoteCell {
    var quote: Quote?
    /// Bumped on each price change (at most 4×/s) so views can flash green/red.
    private(set) var flash = TickFlash()
    @ObservationIgnored private var lastFlash = Date.distantPast

    func tick(up: Bool) {
        guard TickFlash.enabled, Date().timeIntervalSince(lastFlash) >= 0.25 else { return }
        lastFlash = Date()
        flash = TickFlash(seq: flash.seq &+ 1, up: up)
    }
}

struct TickFlash: Equatable {
    var seq = 0
    var up = true
    static var enabled: Bool { LocalPrefs.shared.bool("flashTicks") }
    var color: Color { up ? Color(hex: "#089981") : Color(hex: "#F23645") }
}

/// Background flash on a price tick: full, half, gone over ~0.36s. Three discrete steps instead of a per-frame
/// animation: a smooth fade re-rendered every display frame and cost ~10% CPU with a busy crypto list.
struct FlashBackground: ViewModifier {
    let flash: TickFlash
    var strength = 0.35
    /// A capsule (inside the toolbar's glass capsule), else a rounded rectangle like the selection highlight.
    var pill = false
    @StateVar private var level = 0.0
    func body(content: Content) -> some View {
        content
            .background {
                if pill {
                    Capsule().fill(flash.color.opacity(strength * level)).padding(.horizontal, -7).padding(.vertical, -3)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(flash.color.opacity(strength * level))
                        .padding(.horizontal, -4).padding(.vertical, -2)
                }
            }
            .task(id: flash.seq) {
                guard flash.seq > 0 else { return }
                level = 1
                try? await Task.sleep(for: .milliseconds(180)); if Task.isCancelled { return }
                level = 0.45
                try? await Task.sleep(for: .milliseconds(180)); if Task.isCancelled { return }
                level = 0
            }
    }
}

extension View {
    func tickFlash(_ f: TickFlash, strength: Double = 0.35, pill: Bool = false) -> some View {
        modifier(FlashBackground(flash: f, strength: strength, pill: pill))
    }
}
