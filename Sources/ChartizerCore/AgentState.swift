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
    var magnetMode: Bool? = nil
    /// Brokerage data sources: order and the ones switched off.
    var dataSources: ([BrokerID], Set<BrokerID>)? = nil
    var theme: String? = nil
}

extension Store {
    func snapshotForAgent() {
        agentUndo.append(AgentSnapshot(layout: captureLayout(name: "", includeSymbol: false), symbol: selectedSymbol, compares: compareSymbols,
                                       drawings: drawings, watchlists: watchlists, selectedList: selectedListID,
                                       windows: { captureLiveCell(); return chartWindows }(),
                                       strategy: options.strategy, savedStrategies: options.saved, zoomBars: zoomBars,
                                       chainView: (options.columns, options.strikeCount, options.allStrikes),
                                       cryptoFeeds: (LocalPrefs.shared.object(forKey: "crypto.feeds") as? [String: String]) ?? [:],
                                       magnetMode: MagnetState.shared.mode,
                                       dataSources: (BrokerHub.shared.order, BrokerHub.shared.disabled), theme: chartTheme))
        if agentUndo.count > 30 { agentUndo.removeFirst() }
    }

    @discardableResult func undoAgentChange() -> Bool {
        guard let s = agentUndo.popLast() else { return false }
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
        if zoomBars != s.zoomBars { zoomBars = s.zoomBars }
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
        if let t = s.theme, chartTheme != t { chartTheme = t }
        if let (c, n, all) = s.chainView {
            if options.columns != c { options.columns = c }
            if options.strikeCount != n { options.strikeCount = n }
            if options.allStrikes != all { options.allStrikes = all }
        }
        if options.saved != s.savedStrategies { options.saved = s.savedStrategies; options.persist() }
        agentToast = nil
        return true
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
