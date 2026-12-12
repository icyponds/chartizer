import Foundation
import Observation
import Security
import AppKit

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
    var watchlists: [Watchlist] = [] { didSet { save() } }
    var selectedListID: UUID? { didSet { save(); Task { await refreshQuotes() } } }
    var selectedSymbol: String? { didSet { if oldValue != selectedSymbol { save(); Task { await loadBars() } } } }
    var interval: Interval = .w1 { didSet { if oldValue != interval { save(); Task { await loadBars() } } } }
    var movingAverages: [MovingAverage] = [] { didSet { save() } }
    var provider: ProviderKind = .yahoo { didSet { save(); Task { await reloadAll() } } }

    var quotes: [String: Quote] = [:]
    var bars: [Bar] = []
    var events: [ChartEvent] = []
    var barsSymbol: String?
    var error: String?
    var loading = false
    var lastUpdate: Date?

    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lastFullBarLoad = Date.distantPast

    var currentList: Watchlist? { watchlists.first { $0.id == selectedListID } ?? watchlists.first }

    init() {
        if let data = UserDefaults.standard.data(forKey: "settings.v3"),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            watchlists = s.watchlists
            selectedListID = s.selectedListID
            selectedSymbol = s.selectedSymbol
            interval = s.interval
            movingAverages = s.movingAverages
            provider = s.provider
        } else {
            let main = Watchlist(name: "Main", symbols: ["SPY", "QQQ", "AAPL", "MSFT", "NVDA"])
            watchlists = [main]
            selectedListID = main.id
            selectedSymbol = "SPY"
            interval = .w1
            // Default "3 EMAs & MAs" setup.
            movingAverages = [
                MovingAverage(kind: .ema, length: 20, colorHex: "#7FE85A"),
                MovingAverage(kind: .ema, length: 50, colorHex: "#EE8E3C"),
                MovingAverage(kind: .ema, length: 100, colorHex: "#80EFF2"),
                MovingAverage(kind: .ema, length: 200, colorHex: "#8E8E8E"),
                MovingAverage(kind: .sma, length: 20, colorHex: "#3A8A26"),
                MovingAverage(kind: .sma, length: 50, colorHex: "#DD3333"),
                MovingAverage(kind: .sma, length: 100, colorHex: "#14147F"),
                MovingAverage(kind: .sma, length: 200, colorHex: "#111111"),
            ]
        }
        // One-time: load the default watchlists, keeping any list made in the app (except the placeholder "Main").
        if !UserDefaults.standard.bool(forKey: "seeded.tvlists.v1") {
            let mine = watchlists.filter { $0.name != "Main" && !TVWatchlists.all.map(\.name).contains($0.name) }
            watchlists = TVWatchlists.all + mine
            selectedListID = watchlists[0].id
            if selectedSymbol == "SPY" { selectedSymbol = "SPX" }
            UserDefaults.standard.set(true, forKey: "seeded.tvlists.v1")
        }
        loaded = true
        save()
        startTimer()
        Task { await reloadAll() }
    }

    private func save() {
        guard loaded else { return }
        let s = Settings(watchlists: watchlists, selectedListID: selectedListID, selectedSymbol: selectedSymbol,
                         interval: interval, movingAverages: movingAverages, provider: provider)
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: "settings.v3") }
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

    private var dataProvider: DataProvider {
        // Crypto -> Coinbase, "AAPL/COST"-style expressions, stocks -> Yahoo (or Tradier when chosen).
        if provider == .tradier, !tradierToken.isEmpty { return RoutedProvider(stocks: TradierProvider(token: tradierToken)) }
        return RoutedProvider(stocks: YahooProvider())
    }

    // MARK: Chart UI state used by App/ChartView (missing from the v2 Store.swift)
    var searchText = ""
    var showSearch = false
    var searchForCompare = false
    var activeTool: DrawingTool?
    var locked = false
    var logScale = false
    var percentScale = false
    var inverted = false
    var autoScale = true
    /// Starred timeframes shown in the top bar, saved in UserDefaults "tf.favorites".
    var favoriteIntervals: [Interval] = {
        let raw = UserDefaults.standard.stringArray(forKey: "tf.favorites")
        return raw.map { r in Interval.allCases.filter { r.contains($0.rawValue) } } ?? Interval.defaultFavorites
    }()
    func toggleFavorite(_ iv: Interval) {
        var set = Set(favoriteIntervals)
        if set.contains(iv) { set.remove(iv) } else { set.insert(iv) }
        favoriteIntervals = Interval.allCases.filter(set.contains)
        UserDefaults.standard.set(favoriteIntervals.map(\.rawValue), forKey: "tf.favorites")
    }
    var drawings: [String: [Drawing]] = [:]   // by symbol
    var compareSymbols: [String] = [] { didSet { if oldValue != compareSymbols { Task { await loadCompares() } } } }
    var compareBars: [String: [Bar]] = [:]

    func addCompare(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: " ", with: "")
        guard !s.isEmpty, s != selectedSymbol, !compareSymbols.contains(s) else { return }
        compareSymbols.append(s)
        if !percentScale { percentScale = true }   // comparing switches to % scale
    }

    func loadCompares() async {
        let syms = compareSymbols, iv = interval, dp = dataProvider
        var out: [String: [Bar]] = [:]
        for s in syms { out[s] = (try? await dp.bars(symbol: s, interval: iv)) ?? [] }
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
            let b = try await dataProvider.bars(symbol: sym, interval: interval)
            guard sym == selectedSymbol else { return }   // user moved on
            if newSymbol { events = [] }
            bars = b
            barsSymbol = sym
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
        guard !syms.isEmpty else { return }
        do {
            let q = try await dataProvider.quotes(symbols: syms)
            quotes.merge(q) { _, new in new }
            lastUpdate = Date()
            patchLastBar()
        } catch {
            self.error = error.localizedDescription
        }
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
                let active = NSApp?.isActive ?? true
                try? await Task.sleep(for: .seconds(active ? 5 : 30))
                guard let self else { return }
                await self.refreshQuotes()
                // Intraday bars: full refresh each minute so new candles appear.
                if self.interval.isIntraday, Date().timeIntervalSince(self.lastFullBarLoad) > 60 {
                    await self.loadBars()
                }
            }
        }
    }

    // MARK: Watchlist editing

    func addSymbol(_ raw: String) {
        let s = raw.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: " ", with: "")
        guard !s.isEmpty, let i = watchlists.firstIndex(where: { $0.id == currentList?.id }),
              !watchlists[i].symbols.contains(s) else { return }
        watchlists[i].symbols.append(s)
        selectedSymbol = s
        Task { await refreshQuotes() }
    }

    func removeSymbol(_ s: String) {
        guard let i = watchlists.firstIndex(where: { $0.id == currentList?.id }) else { return }
        watchlists[i].symbols.removeAll { $0 == s }
    }

    func moveSymbols(from: IndexSet, to: Int) {
        guard let i = watchlists.firstIndex(where: { $0.id == currentList?.id }) else { return }
        watchlists[i].symbols.move(fromOffsets: from, toOffset: to)
    }

    func addList(_ name: String) {
        let w = Watchlist(name: name.isEmpty ? "New list" : name, symbols: [])
        watchlists.append(w)
        selectedListID = w.id
    }

    func deleteCurrentList() {
        guard watchlists.count > 1, let id = currentList?.id else { return }
        watchlists.removeAll { $0.id == id }
        selectedListID = watchlists.first?.id
    }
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

/// Ticker search via Yahoo's public search endpoint (names, exchanges) for the type-anywhere box.
struct SearchHit: Identifiable, Hashable { let symbol: String; let name: String; let exchange: String; var id: String { symbol } }

func searchSymbols(_ q: String) async -> [SearchHit] {
    guard q.count >= 1, Expr.parse(q) == nil,
          var c = URLComponents(string: "https://query2.finance.yahoo.com/v1/finance/search") else { return [] }
    c.queryItems = [.init(name: "q", value: q), .init(name: "quotesCount", value: "12"), .init(name: "newsCount", value: "0")]
    var req = URLRequest(url: c.url!)
    req.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
    guard let res = try? await URLSession.shared.data(for: req),
          let obj = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
          let quotes = obj["quotes"] as? [[String: Any]] else { return [] }
    return quotes.compactMap { q in
        guard let s = q["symbol"] as? String else { return nil }
        // Show crypto as exchange-prefixed symbols and send it to Coinbase.
        let sym = (q["quoteType"] as? String) == "CRYPTOCURRENCY" ? "COINBASE:" + s.replacingOccurrences(of: "-", with: "") : s
        return SearchHit(symbol: sym, name: (q["shortname"] as? String) ?? (q["longname"] as? String) ?? "",
                         exchange: (q["exchDisp"] as? String) ?? "")
    }
}
