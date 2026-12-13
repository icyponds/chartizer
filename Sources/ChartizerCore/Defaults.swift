import Foundation

/// Every setting's shipped default, in one place. What the user changes is saved locally in
/// ~/Library/Application Support/Chartizer/ (settings.json, prefs.json, layouts.json, watchlists.json),
/// never in the repository. "Reset to defaults" goes back to these values.
enum Defaults {
    static let symbol = "SPY"
    /// Brokerage data sources, first to last (each used only once connected).
    static let dataSources = ["ibkr", "schwab", "etrade", "tastytrade", "tradier", "alpaca"]
    /// Orders shipped by earlier versions: someone still on one of these never chose an order, so they get today's.
    static let formerDataSources = [["etrade", "tastytrade", "schwab", "tradier", "alpaca", "ibkr"],
                                    ["etrade", "tastytrade", "schwab", "tradier", "alpaca"]]
    /// The Settings window opens on this section the first time (then on the last one shown).
    static let settingsSection = "general"
    static let interval: Interval = .w1
    static var movingAverages: [MovingAverage] {
        [MovingAverage(kind: .ema, length: 20, colorHex: "#7FE85A"),
         MovingAverage(kind: .ema, length: 50, colorHex: "#EE8E3C"),
         MovingAverage(kind: .ema, length: 100, colorHex: "#80EFF2"),
         MovingAverage(kind: .ema, length: 200, colorHex: "#8E8E8E"),
         MovingAverage(kind: .sma, length: 20, colorHex: "#3A8A26"),
         MovingAverage(kind: .sma, length: 50, colorHex: "#DD3333"),
         MovingAverage(kind: .sma, length: 100, colorHex: "#14147F"),
         MovingAverage(kind: .sma, length: 200, colorHex: "#111111")]
    }
    static let studies: [Study] = []
    static let chartStyle = ChartStyle()
    static let locked = false, logScale = false, percentScale = false, inverted = false, autoScale = true
    static let extendedHours = true
    static let flashTicks = true
    /// Chart grid (Grid.swift): one chart per window. With several, all start on one shared timeframe and only the
    /// crosshair is synced; changing the timeframe of the active chart gives that chart its own timeframe
    /// (`interval: true` would change every chart instead).
    static let gridSync = (symbol: false, interval: false, crosshair: true, time: false)
    static let showWatchlist = true
    /// Plain name under futures symbols in the watchlist ("Corn · Dec 2026").
    static let showFuturesNames = true
    /// Options (Options.swift): risk-free rate when the T-bill yield can't be loaded, strikes shown on each side
    /// of the money, and the chain's columns (each side; puts mirror calls).
    static let optionRate = 0.04
    static let optionStrikes = 15
    /// The chain shows every listed strike instead of ± optionStrikes around the money.
    static let optionAllStrikes = false
    /// Options chain: hide strikes listed on one side only (index weeklies list many calls-only / puts-only strikes).
    static let optionTwoSidedOnly = true
    /// Options panel (Mac): width of the strategy builder beside the chain.
    static let optionStrategyWidth: Double = 430
    /// Sync watchlists, layouts, strategies and settings through iCloud Drive (off until turned on in Settings).
    static let iCloudSync = false
    /// Chain columns on a phone, each side.
    static let optionColumnsPhone: [OptionColumn] = [.delta, .bid, .ask]
    /// The phone's "Greeks" view of the chain, each side.
    static let optionColumnsPhoneGreeks: [OptionColumn] = [.gamma, .theta, .vega, .delta]
    /// The chain opens on the expiry nearest this many days out.
    static let optionDays = 30.0
    static let optionColumns: [OptionColumn] = [.volume, .openInterest, .iv, .delta, .gamma, .theta, .vega, .bid, .ask]
    /// Local AI control server for the chartizer-mcp bridge (Control.swift). Off until the user turns it on.
    static let aiControl = false
    /// Magnet mode for drawing (snap to high/low/open/close); ⌘ flips it while held.
    static let magnetMode = false
    /// Chart theme (Theme.swift): Paper is black and white candles on white.
    static let chartTheme = "paper"
    /// Appearance: follow the system's light / dark mode, with a chart theme for each.
    static let appearance = AppearanceMode.system
    static let lightTheme = "paper"
    static let darkTheme = "paper-dark"
    /// The drawing-tools strip shown in full (not folded to one button).
    static let toolRailCollapsed = false
    /// Pre/post-market and overnight shading: "" = the theme's warm gray, else a hex color; opacity in percent
    /// (overnight is a little stronger).
    static let extHoursColor = ""
    static let extHoursOpacity = 8.0
    /// Visual order on the price chart (Layers.swift): empty is the shipped order.
    static let layerOrder: [String] = []
    /// Time zone of the chart's times: the symbol's exchange (crypto in UTC). See ChartTimeZone.
    static let chartTimeZone = "exchange"
    /// Also show this device's zone under the chart's on intraday time axes.
    static let showLocalTime = true
    /// Empty bars left between the last candle and the price axis when a chart opens or goes back to the latest bar.
    static let rightMargin = 6
    /// A new portfolio's starting value (base currency).
    static let portfolioStartValue = 10_000.0
    /// Net dollar volume: crypto venues left out by default (none: the outlier filter does the cleaning).
    static let excludedVenues: [String] = []
    /// Watchlist share of the window width until the user drags the divider.
    static let watchlistFraction = 0.24
    static var favoriteIntervals: [Interval] { Interval.defaultFavorites }
    static let financialsTab = "Earnings"
    static let curveOverlays = "1M"
}

/// Small app preferences (flash, favourites, column widths, popover tabs…) in prefs.json.
/// Same calls as UserDefaults, so it can stand in for it.
final class LocalPrefs: @unchecked Sendable {
    static let shared = LocalPrefs()
    static var url: URL { LocalWatchlists.url.deletingLastPathComponent().appendingPathComponent("prefs.json") }
    private let lock = NSLock()
    private var dict: [String: Any] = [:]

    private init() {
        if let d = try? Data(contentsOf: Self.url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            dict = o
        } else {
            // First run with this file: bring over what earlier versions kept in the app's preferences.
            for k in ["chart.eth", "tf.favorites", "chart.hidden", "watchlist.collapsed", "watchlist.colWidths",
                      "flashTicks", "aiControl", "secContact", "fin.tab", "curve.overlays"] {
                if let v = UserDefaults.standard.object(forKey: k) { dict[k] = v }
            }
            if !dict.isEmpty { write() }
        }
    }

    func object(forKey k: String) -> Any? { lock.lock(); defer { lock.unlock() }; return dict[k] }
    func string(forKey k: String) -> String? { object(forKey: k) as? String }
    func stringArray(forKey k: String) -> [String]? { object(forKey: k) as? [String] }
    func array(forKey k: String) -> [Any]? { object(forKey: k) as? [Any] }
    func bool(_ k: String, default d: Bool) -> Bool { object(forKey: k) as? Bool ?? d }

    func set(_ v: Any?, forKey k: String) {
        lock.lock(); dict[k] = v; lock.unlock()
        write()
    }

    /// Re-reads prefs.json (after a sync brought in another device's changes).
    func reload() {
        guard let d = try? Data(contentsOf: Self.url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        lock.lock(); dict = o; lock.unlock()
    }

    /// Forget every preference (back to Defaults).
    func reset() {
        lock.lock(); dict = [:]; lock.unlock()
        try? FileManager.default.removeItem(at: Self.url)
    }

    private func write() {
        lock.lock(); let snapshot = dict; lock.unlock()
        guard JSONSerialization.isValidJSONObject(snapshot),
              let d = try? JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: Self.url, options: .atomic)
    }
}

/// Horizontal inset of watchlist rows.
let watchInset: CGFloat = 10
