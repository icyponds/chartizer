import SwiftUI

// Saved chart layouts: timeframe, chart type and style, indicators (with pane order and heights), moving averages,
// what's hidden, the scale toggles, and optionally the symbol and compares. Kept in layouts.json next to the
// other local settings; "Default" is built in (the shipped defaults) and can't be overwritten.

struct ChartLayout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var interval: Interval
    var chartStyle: ChartStyle
    var studies: [Study]
    var movingAverages: [MovingAverage]
    var hidden: [String]
    var logScale: Bool, percentScale: Bool, inverted: Bool, autoScale: Bool, extendedHours: Bool
    /// Saved only when "Include symbol" is on.
    var symbol: String?
    var compares: [String]?
    /// The window's whole chart grid, when it had more than one chart (Grid.swift).
    var grid: GridSnapshot?
    /// Visual order on the price chart, back to front (Layers.swift); nil or empty: the shipped order.
    var layers: [String]? = nil

    static let defaultID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static var builtInDefault: ChartLayout {
        ChartLayout(id: defaultID, name: "Default", interval: Defaults.interval, chartStyle: Defaults.chartStyle,
                    studies: Defaults.studies, movingAverages: Defaults.movingAverages, hidden: [],
                    logScale: Defaults.logScale, percentScale: Defaults.percentScale, inverted: Defaults.inverted,
                    autoScale: Defaults.autoScale, extendedHours: Defaults.extendedHours)
    }

    private static func sansIDs(_ m: [MovingAverage]) -> [MovingAverage] { m.map { var x = $0; x.id = ChartLayout.defaultID; return x } }
    private static func sansIDs(_ s: [Study]) -> [Study] { s.map { var x = $0; x.id = ChartLayout.defaultID; return x } }

    /// Same chart setup, ignoring id and name (for the "modified" dot).
    func sameSetup(as o: ChartLayout) -> Bool {
        // Compared without ids: the built-in Default makes its moving averages afresh (new ids) each time it's read,
        // which kept it marked changed although nothing was.
        interval == o.interval && chartStyle == o.chartStyle && Self.sansIDs(studies) == Self.sansIDs(o.studies)
            && Self.sansIDs(movingAverages) == Self.sansIDs(o.movingAverages)
            && Set(hidden) == Set(o.hidden) && logScale == o.logScale && percentScale == o.percentScale && inverted == o.inverted
            && autoScale == o.autoScale && extendedHours == o.extendedHours && (layers ?? []) == (o.layers ?? [])
            && (symbol == nil || symbol == o.symbol) && (compares == nil || compares == o.compares)
    }
}

enum LayoutFile {
    struct Contents: Codable { var layouts: [ChartLayout]; var current: UUID?; var includeSymbol: Bool? }
    static var url: URL { LocalWatchlists.url.deletingLastPathComponent().appendingPathComponent("layouts.json") }
    static func load() -> Contents? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } }
    static func save(_ c: Contents) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(c) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }
}

extension Store {
    var allLayouts: [ChartLayout] { [ChartLayout.builtInDefault] + layouts }
    var currentLayout: ChartLayout { allLayouts.first { $0.id == currentLayoutID } ?? .builtInDefault }
    var layoutModified: Bool { !captureLayout(name: "", includeSymbol: false).sameSetup(as: currentLayout) }

    func captureLayout(name: String, includeSymbol: Bool) -> ChartLayout {
        ChartLayout(name: name, interval: interval, chartStyle: chartStyle, studies: studies, movingAverages: movingAverages,
                    hidden: Array(hiddenSeries).sorted(), logScale: logScale, percentScale: percentScale, inverted: inverted,
                    autoScale: autoScale, extendedHours: extendedHours,
                    symbol: includeSymbol ? selectedSymbol : nil, compares: includeSymbol ? compareSymbols : nil,
                    layers: layerOrder.isEmpty ? nil : layerOrder)
    }

    func applyLayout(_ l: ChartLayout) {
        if let g = l.grid {
            applyGrid(g, keepSymbols: l.symbol == nil)
        } else if let w = windowIndex(liveWindow), chartWindows[w].cells.count > 1 {
            // A one-chart layout on a grid: back to one chart, the active one.
            setPreset(.single)
        }
        chartStyle = l.chartStyle; studies = l.studies; movingAverages = l.movingAverages
        hiddenSeries = Set(l.hidden); LocalPrefs.shared.set(l.hidden, forKey: "chart.hidden")
        layerOrder = l.layers ?? []
        logScale = l.logScale; percentScale = l.percentScale; inverted = l.inverted; autoScale = l.autoScale
        extendedHours = l.extendedHours
        if let s = l.symbol { selectedSymbol = s }
        if let c = l.compares { compareSymbols = c; compareBars = [:]; Task { await loadCompares() } }
        interval = l.interval
        currentLayoutID = l.id
        saveLayouts()
    }

    /// Overwrites the current layout (not the built-in default).
    func saveCurrentLayout() {
        guard let i = layouts.firstIndex(where: { $0.id == currentLayoutID }) else { return }
        let old = layouts[i]
        var l = captureLayout(name: old.name, includeSymbol: old.symbol != nil || layoutIncludesSymbol)
        l.id = old.id
        l.grid = multiGridSnapshot()
        layouts[i] = l
        saveLayouts()
    }

    func saveLayoutAs(_ name: String) {
        var l = captureLayout(name: name, includeSymbol: layoutIncludesSymbol)
        l.grid = multiGridSnapshot()
        layouts.append(l)
        currentLayoutID = l.id
        saveLayouts()
    }

    func renameLayout(_ id: UUID, to name: String) {
        if let i = layouts.firstIndex(where: { $0.id == id }) { layouts[i].name = name; saveLayouts() }
    }

    func deleteLayout(_ id: UUID) {
        layouts.removeAll { $0.id == id }
        if currentLayoutID == id { currentLayoutID = ChartLayout.defaultID }
        saveLayouts()
    }

    /// The live window's grid, if it has more than one chart.
    func multiGridSnapshot() -> GridSnapshot? {
        guard let g = gridSnapshot(), g.cells.count > 1 else { return nil }
        return g
    }

    func saveLayouts() {
        LayoutFile.save(.init(layouts: layouts, current: currentLayoutID, includeSymbol: layoutIncludesSymbol))
    }

    func loadLayouts() {
        guard let c = LayoutFile.load() else { return }
        layouts = c.layouts
        currentLayoutID = c.current ?? ChartLayout.defaultID
        layoutIncludesSymbol = c.includeSymbol ?? false
    }
}

/// "Layout" menu in the top bar: switch, save, save as, rename, delete.
struct LayoutMenu: View {
    @Environment(Store.self) private var store
    /// Icon only (narrow top bar).
    var compact = false
    @StateVar private var nameEdit: NameEdit?
    struct NameEdit: Identifiable { let id = UUID(); let rename: UUID?; let name: String }

    var body: some View {
        let cur = store.currentLayout
        let builtIn = cur.id == ChartLayout.defaultID
        Menu {
            ForEach(store.allLayouts) { l in
                MenuChoice(l.name, selected: l.id == cur.id) { store.applyLayout(l) }
            }
            Divider()
            Button("Save layout") { builtIn ? (nameEdit = NameEdit(rename: nil, name: "")) : store.saveCurrentLayout() }
                .keyboardShortcut("s", modifiers: [.command])
            Button("Save as…") { nameEdit = NameEdit(rename: nil, name: builtIn ? "" : cur.name + " copy") }
            Button("Rename…") { nameEdit = NameEdit(rename: cur.id, name: cur.name) }.disabled(builtIn)
            Button("Revert changes") { store.applyLayout(cur) }.disabled(!store.layoutModified)
            Button("Delete \"\(cur.name)\"", role: .destructive) { store.deleteLayout(cur.id) }.disabled(builtIn)
            Divider()
            Toggle("Include symbol and compares", isOn: Binding(get: { store.layoutIncludesSymbol },
                                                                 set: { store.layoutIncludesSymbol = $0; store.saveLayouts() }))
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "rectangle.3.group")
                if !compact { Text(cur.name).lineLimit(1) }
                if store.layoutModified { Circle().fill(Color.secondary).frame(width: 5, height: 5).tip("Changed since saved") }
            }
        }
        .borderlessMenu().fixedSize()
        .tip("Chart layouts: indicators, chart type, timeframe and options")
        .sheet(item: $nameEdit) { e in
            SectionNameSheet(title: e.rename == nil ? "Save layout as" : "Rename layout", name: e.name, placeholder: "Layout name") { n in
                if let id = e.rename { store.renameLayout(id, to: n) } else { store.saveLayoutAs(n) }
            }
        }
    }
}
