import SwiftUI

// Agent-facing state shared by every platform: panel/card requests, the change toast and the undo snapshots.
// The commands and the socket server that use them are macOS-only (Sources/Chartizer/Control.swift).

struct PanelRequest: Equatable { let name: String; let id = UUID() }
/// An agent's request to open (or close) the card of an event bubble on the live chart.
struct EventCardRequest: Equatable { var date: Date; var kind: EventDetailView.Kind?; var hide = false; let id = UUID() }
/// An agent's request to scroll the live chart: by `bars` (positive shows older bars), or back to the latest.
struct PanRequest: Equatable { var bars: Double; var latest = false; let id = UUID() }
struct AgentToast: Equatable { let text: String; let id = UUID() }

/// Chart state saved before each agent change, so the toast's Undo (and the `undo` tool) can put it back.
struct AgentSnapshot {
    let layout: ChartLayout
    let symbol: String?
    let compares: [String]
    let drawings: [String: [Drawing]]
    let watchlists: [Watchlist]
    let selectedList: UUID?
    let windows: [ChartWindowState]
    let strategy: OptionStrategy
    let savedStrategies: [OptionStrategy]
    let zoomBars: [String: Double]
    /// Options chain view: columns, strikes each side, all strikes.
    var chainView: ([OptionColumn], Int, Bool)? = nil
    /// Crypto data source picked per symbol (Feed menu).
    var cryptoFeeds: [String: String]? = nil
    var indexFeeds: [String: String]? = nil
    var customThemes: [CustomTheme]? = nil
    var magnetMode: Bool? = nil
    /// Brokerage data sources: order and the ones switched off.
    var dataSources: ([BrokerID], Set<BrokerID>)? = nil
    /// Appearance, light theme, dark theme.
    var theme: (AppearanceMode, String, String)? = nil
    var extHours: (String, Double)? = nil
    var timeZone: String? = nil
    var showLocalTime: Bool? = nil
    var rightMargin: Int? = nil
    var portfolios: [Portfolio]? = nil
    /// Saved layouts and which one is current (save / rename / delete layout).
    var savedLayouts: ([ChartLayout], UUID)? = nil
    /// Settings → General and Sync: flash prices, futures names, iCloud sync.
    var general: (flash: Bool, futuresNames: Bool, sync: Bool)? = nil
}

extension Store {
    func snapshotForAgent() {
        agentUndo.append(makeSnapshot())
        if agentUndo.count > 30 { agentUndo.removeFirst() }
    }

    func makeSnapshot() -> AgentSnapshot {
        var snap = AgentSnapshot(layout: captureLayout(name: "", includeSymbol: false), symbol: selectedSymbol, compares: compareSymbols,
                                       drawings: drawings, watchlists: watchlists, selectedList: selectedListID,
                                       windows: { captureLiveCell(); return chartWindows }(),
                                       strategy: options.strategy, savedStrategies: options.saved, zoomBars: zoomBars,
                                       chainView: (options.columns, options.strikeCount, options.allStrikes),
                                       cryptoFeeds: (LocalPrefs.shared.object(forKey: "crypto.feeds") as? [String: String]) ?? [:],
                                       magnetMode: MagnetState.shared.mode,
                                       dataSources: (BrokerHub.shared.order, BrokerHub.shared.disabled), theme: (appearance, lightTheme, darkTheme),
                                       extHours: (extHoursColor, extHoursOpacity), timeZone: chartTimeZone, showLocalTime: showLocalTime, rightMargin: rightMargin,
                                       portfolios: portfolios,
                                       general: (LocalPrefs.shared.bool("flashTicks", default: Defaults.flashTicks), showFuturesNames, CloudSync.shared.enabled))
        snap.indexFeeds = (LocalPrefs.shared.object(forKey: "index.feeds") as? [String: String]) ?? [:]
        snap.customThemes = CustomThemes.shared.families
        snap.savedLayouts = (layouts, currentLayoutID)
        return snap
    }

    @discardableResult func undoAgentChange() -> Bool {
        guard let s = agentUndo.popLast() else { return false }
        restore(s)
        agentToast = nil
        return true
    }

    // MARK: Undo / redo of the person's own changes (watchlists, indicators, drawings, compares, style)

    /// Before a change: keep the state as it was, once per burst (a drag or a typed value is one step).
    func noteUserChange() {
        guard loadedForUndo, !restoringUndo else { return }
        if Date().timeIntervalSince(lastUserChange) > 1 {
            userUndo.append(makeSnapshot())
            if userUndo.count > 50 { userUndo.removeFirst() }
            userRedo = []
            undoVersion += 1
        }
        lastUserChange = Date()
    }

    var canUndo: Bool { _ = undoVersion; return !userUndo.isEmpty }
    var canRedo: Bool { _ = undoVersion; return !userRedo.isEmpty }

    func undoUserChange() {
        guard let s = userUndo.popLast() else { return }
        userRedo.append(makeSnapshot())
        restoring { restore(s) }
    }

    func redoUserChange() {
        guard let s = userRedo.popLast() else { return }
        userUndo.append(makeSnapshot())
        restoring { restore(s) }
    }

    private func restoring(_ f: () -> Void) {
        restoringUndo = true
        f()
        restoringUndo = false
        lastUserChange = .distantPast
        undoVersion += 1
    }

    func restore(_ s: AgentSnapshot) {
        // Grids first (window frames stay where they are now), then the live chart's own setup.
        for w in s.windows {
            guard let i = windowIndex(w.id) else { continue }
            var restored = w; restored.frame = chartWindows[i].frame
            chartWindows[i] = restored
        }
        if let w = windowIndex(liveWindow), !chartWindows[w].cells.indices.contains(chartWindows[w].active) { chartWindows[w].active = 0 }
        var layout = s.layout; layout.symbol = s.symbol; layout.compares = s.compares
        applyCell(layout)
        extendedHours = s.layout.extendedHours
        scheduleGridSave()
        if selectedSymbol != s.symbol { selectedSymbol = s.symbol }
        if compareSymbols != s.compares { compareSymbols = s.compares }
        drawings = s.drawings
        if watchlists != s.watchlists { watchlists = s.watchlists }
        selectedListID = s.selectedList
        options.strategy = s.strategy
        if zoomBars != s.zoomBars { zoomBars = s.zoomBars; priceScaleVersion += 1 }
        if let t = s.customThemes, t != CustomThemes.shared.families {
            CustomThemes.shared.set(t)
            dropMissingCustomThemes()
        }
        if let f = s.indexFeeds, f != ((LocalPrefs.shared.object(forKey: "index.feeds") as? [String: String]) ?? [:]) {
            LocalPrefs.shared.set(f.isEmpty ? nil : f, forKey: "index.feeds")
            for sym in Set(f.keys).union(Set(watchlists.flatMap(\.symbols).map { $0.uppercased() })) where IndexCFD.family(sym) != nil {
                BarCache.shared.remove(symbol: sym)
            }
            cryptoFeedVersion += 1
            updateCryptoSubscriptions()
        }
        if let f = s.cryptoFeeds, f != ((LocalPrefs.shared.object(forKey: "crypto.feeds") as? [String: String]) ?? [:]) {
            LocalPrefs.shared.set(f.isEmpty ? nil : f, forKey: "crypto.feeds")
            for sym in Set(f.keys).union(Set(watchlists.flatMap(\.symbols).map { $0.uppercased() })) where SymbolMap.cryptoProduct(sym) != nil {
                BarCache.shared.remove(symbol: sym)
            }
            cryptoFeedVersion += 1
            updateCryptoSubscriptions()
            Task { await reloadAll() }
        }
        if let m = s.magnetMode, MagnetState.shared.mode != m { MagnetState.shared.mode = m }
        if let (o, off) = s.dataSources, BrokerHub.shared.order != o || BrokerHub.shared.disabled != off {
            BrokerHub.shared.order = o; BrokerHub.shared.disabled = off
        }
        if let z = s.timeZone, chartTimeZone != z { chartTimeZone = z }
        if let v = s.showLocalTime, showLocalTime != v { showLocalTime = v }
        if let v = s.rightMargin, rightMargin != v { rightMargin = v }
        if let g = s.general {
            if LocalPrefs.shared.bool("flashTicks", default: Defaults.flashTicks) != g.flash { LocalPrefs.shared.set(g.flash, forKey: "flashTicks") }
            if showFuturesNames != g.futuresNames { showFuturesNames = g.futuresNames }
            if CloudSync.shared.enabled != g.sync { CloudSync.shared.setEnabled(g.sync) }
        }
        if let v = s.portfolios, portfolios != v { portfolios = v }
        if let (ls, cur) = s.savedLayouts, layouts != ls || currentLayoutID != cur {
            layouts = ls; currentLayoutID = cur; saveLayouts()
        }
        if let (m, l, d) = s.theme {
            if lightTheme != l { lightTheme = l }
            if darkTheme != d { darkTheme = d }
            if appearance != m { appearance = m }
        }
        if let e = s.extHours, e.0 != extHoursColor || e.1 != extHoursOpacity { extHoursColor = e.0; extHoursOpacity = e.1 }
        if let (c, n, all) = s.chainView {
            if options.columns != c { options.columns = c }
            if options.strikeCount != n { options.strikeCount = n }
            if options.allStrikes != all { options.allStrikes = all }
        }
        if options.saved != s.savedStrategies { options.saved = s.savedStrategies; options.persist() }
    }
}

/// Toast at the bottom of the window after an agent's change, with Undo.
struct AgentToastView: View {
    @Environment(Store.self) private var store
    var body: some View {
        if let t = store.agentToast {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                Text(t.text).lineLimit(1)
                Button("Undo") { store.undoAgentChange() }.buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().stroke(Color.secondary.opacity(0.25)))
            .padding(.bottom, 34)
            .transition(.opacity)
            .task(id: t.id) {
                try? await Task.sleep(for: .seconds(4))
                if store.agentToast?.id == t.id { withAnimation { store.agentToast = nil } }
            }
        }
    }
}
