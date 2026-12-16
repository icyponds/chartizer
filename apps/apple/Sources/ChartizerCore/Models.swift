import Foundation

struct Bar: Sendable, Equatable {
    let time: Date
    let open: Double
    let high: Double
    let low: Double
    let close: Double
    let volume: Double
}

struct ChartEvent: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case dividend, earnings }
    let time: Date
    let kind: Kind
    let value: Double?      // dividend amount or reported EPS
    let estimate: Double?   // EPS estimate (earnings only)
}

struct Quote: Sendable, Equatable {
    let price: Double
    let previousClose: Double
    var change: Double { price - previousClose }
    var changePercent: Double { previousClose == 0 ? 0 : change / previousClose * 100 }
    /// Pre-market / after-hours price (stocks), and which session it's from ("pre" / "post").
    var ext: Double? = nil
    var extLabel: String? = nil
    /// When `price` and `ext` were traded (seconds since 1970), and the session of the source's newest price, as the
    /// source says (the core's Quote: E*TRADE's quoteStatus, Yahoo's trading periods); nil when it doesn't say.
    var time: Double? = nil
    var extTime: Double? = nil
    var session: String? = nil
    var extChangePercent: Double? { ext.map { price == 0 ? 0 : ($0 - price) / price * 100 } }
}

/// US stock session for a bar time: regular 9:30–16:00 ET, pre 4:00–9:30, post 16:00–20:00, else overnight.
enum USSession { case regular, pre, post, overnight
    static func of(_ t: Date) -> USSession {
        switch RustCore.usSession(t) { case 0: .regular; case 1: .pre; case 2: .post; default: .overnight }
    }
}

extension SymbolMap {
    /// US-listed stock or ETF on Yahoo (has pre/post-market sessions), as opposed to futures, indices, FX, crypto, bonds.
    /// A company (stock/ETF on Yahoo) that can have earnings, i.e. not an index, future, FX pair, crypto, bond, macro series or formula.
    static func hasFinancials(_ raw: String) -> Bool { RustCore.flag("hasFinancials", raw) ?? false }

    static func hasExtendedSession(_ raw: String) -> Bool { RustCore.flag("hasExtended", raw) ?? false }
}

/// Timeframe range (seconds left out). Raw values are what the toolbar shows.
enum Interval: String, CaseIterable, Identifiable, Codable {
    case m1 = "1m", m2 = "2m", m3 = "3m", m5 = "5m", m10 = "10m", m15 = "15m", m30 = "30m", m45 = "45m"
    case h1 = "1h", h2 = "2h", h3 = "3h", h4 = "4h", h6 = "6h", h8 = "8h", h12 = "12h"
    case d1 = "D", d2 = "2D", d3 = "3D", w1 = "W", w2 = "2W", mo1 = "M", mo3 = "3M", mo6 = "6M", mo12 = "12M"
    var id: String { rawValue }

    /// Groups for the timeframe picker, as a dropdown.
    static let groups: [(String, [Interval])] = [
        ("Minutes", [.m1, .m2, .m3, .m5, .m10, .m15, .m30, .m45]),
        ("Hours", [.h1, .h2, .h3, .h4, .h6, .h8, .h12]),
        ("Days", [.d1, .d2, .d3]),
        ("Weeks", [.w1, .w2]),
        ("Months", [.mo1, .mo3, .mo6, .mo12]),
    ]

    /// Long name for the picker ("6 hours").
    var longName: String {
        if let m = minutes { return m < 60 ? "\(m) minute\(m == 1 ? "" : "s")" : "\(m / 60) hour\(m == 60 ? "" : "s")" }
        if let d = days { return "\(d) day\(d == 1 ? "" : "s")" }
        if let w = weeks { return "\(w) week\(w == 1 ? "" : "s")" }
        switch months ?? 1 {
        case 3: return "3 months (quarterly)"
        case 6: return "6 months (half-year)"
        case 12: return "12 months (1 year)"
        case let n: return "\(n) month\(n == 1 ? "" : "s")"
        }
    }

    /// Minutes per bar for intraday timeframes, nil otherwise.
    var minutes: Int? {
        switch self {
        case .m1: 1; case .m2: 2; case .m3: 3; case .m5: 5; case .m10: 10; case .m15: 15; case .m30: 30; case .m45: 45
        case .h1: 60; case .h2: 120; case .h3: 180; case .h4: 240; case .h6: 360; case .h8: 480; case .h12: 720
        default: nil
        }
    }
    var days: Int? { switch self { case .d1: 1; case .d2: 2; case .d3: 3; default: nil } }
    var weeks: Int? { switch self { case .w1: 1; case .w2: 2; default: nil } }
    var months: Int? {
        switch self { case .mo1: 1; case .mo3: 3; case .mo6: 6; case .mo12: 12; default: nil }
    }
    var isIntraday: Bool { minutes != nil }

    /// Largest base resolution (in minutes) from `supported` that divides this timeframe evenly.
    func base(from supported: [Int]) -> Int { RustCore.intervalBase(self, supported) ?? 1 }
}

/// Bars from a series of snapshots (a value at each time, no ranges): each sample becomes a bar that opens at the
/// previous sample and closes at its own, so resampled candles show the real move instead of flat dots.
func candlesFromSamples(_ pts: [(Date, Double)]) -> [Bar] { RustCore.candlesFromSamples(pts) ?? [] }

/// Groups bars into this timeframe's buckets. Intraday buckets start at each day's first bar
/// (09:30 for US stocks, 00:00 UTC for crypto). Safe to apply to bars already at the target size.
func resample(_ bars: [Bar], to interval: Interval, timeZone: TimeZone = TimeZone(identifier: "America/New_York")!) -> [Bar] {
    guard bars.count > 1 else { return bars }
    return RustCore.resample(bars, to: interval, timeZone: timeZone) ?? bars
}

struct Watchlist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var symbols: [String]

    /// The "Portfolios" list: every saved portfolio, kept up to date by the app (one fixed id, so synced devices
    /// share it). Read-only in the watchlist; portfolios are edited in the Portfolios panel.
    static let portfoliosID = UUID(uuidString: "0F0F0F0F-0000-4000-8000-00000000F0F0")!
    var isPortfolios: Bool { id == Self.portfoliosID }
}

struct MovingAverage: Codable, Identifiable, Hashable {
    /// SMMA is Wilder's smoothing (RMA).
    enum Kind: String, Codable, CaseIterable { case sma = "SMA", ema = "EMA", wma = "WMA", hma = "HMA", vwma = "VWMA", smma = "SMMA", dema = "DEMA", tema = "TEMA" }
    var id = UUID()
    var kind: Kind
    var length: Int
    var colorHex: String
    // Optional so settings saved before they existed still load (nil = close, no offset, 1.2 pt, solid).
    var source: PriceSource? = nil
    var offset: Int? = nil
    var width: Double? = nil
    var dashed: Bool? = nil

    var label: String { "\(kind.rawValue) \(length)" + ((source ?? .close) == .close ? "" : " \(source!.rawValue)") + (offset.map { $0 == 0 ? "" : " \($0 > 0 ? "+" : "")\($0)" } ?? "") }
}

/// Combines consecutive bars into groups of `size` (used to make 1h bars from 15m bars).
func aggregate(_ bars: [Bar], size: Int) -> [Bar] {
    guard size > 1 else { return bars }
    return RustCore.aggregate(bars, size: size) ?? bars
}

// MARK: - Drawings

struct ChartPoint: Codable, Hashable {
    var time: Date
    var price: Double
}

enum DrawingTool: String, Codable, CaseIterable, Identifiable {
    // Default favorites first, in favorites-bar order.
    case horizontalRay = "Horizontal ray"
    case trendLine = "Trend line"
    case parallelChannel = "Parallel channel"
    case priceRange = "Date & price range"
    case longPosition = "Long position"
    case shortPosition = "Short position"
    case fibRetracement = "Fib retracement"
    // Extras
    case horizontalLine = "Horizontal line"
    case verticalLine = "Vertical line"
    case ray = "Ray"
    case rectangle = "Rectangle"

    var id: String { rawValue }
    static let favorites: [DrawingTool] = [.horizontalRay, .trendLine, .parallelChannel, .priceRange,
                                           .longPosition, .shortPosition, .fibRetracement]
    var icon: String {
        switch self {
        case .horizontalRay: "arrow.right"
        case .trendLine: "line.diagonal"
        case .parallelChannel: "equal"
        case .priceRange: "arrow.up.and.down.square"
        case .longPosition: "arrow.up.forward.square"
        case .shortPosition: "arrow.down.forward.square"
        case .fibRetracement: "line.3.horizontal"
        case .horizontalLine: "minus"
        case .verticalLine: "line.3.horizontal.decrease"
        case .ray: "arrow.up.right"
        case .rectangle: "rectangle"
        }
    }
    /// Clicks needed to place the drawing.
    var clicks: Int {
        switch self {
        case .horizontalRay, .horizontalLine, .verticalLine: 1
        case .parallelChannel: 3
        default: 2
        }
    }
}

struct Drawing: Codable, Identifiable, Hashable {
    var id = UUID()
    var tool: DrawingTool
    var a: ChartPoint
    var b: ChartPoint
    var c: ChartPoint? = nil      // channel width point, or stop level for positions
    var colorHex = "#2962FF"
}

// MARK: - Symbols

/// Exchange-prefixed symbols ("NASDAQ:AAPL", "COINBASE:BTCUSD") -> what each data source expects.
enum SymbolMap {
    static let cryptoQuotes = ["USD", "USDT", "USDC", "EUR", "BTC"]

    /// A perpetual futures market: a ".P" suffix (HYPERLIQUID:HYPEUSD.P, OKX:BTCUSDT.P).
    static func isPerp(_ raw: String) -> Bool { RustCore.flag("isPerp", raw) ?? false }

    /// Exchange prefix, base and quote of a crypto symbol ("KRAKEN:KASUSD" -> KRAKEN, KAS, USD; "BTC-USD" -> "", BTC, USD).
    static func cryptoParts(_ raw: String) -> (String, String, String)? { RustCore.cryptoParts(raw) ?? nil }

    /// "BASE-QUOTE" (stablecoins shown as USD) if the symbol is crypto, else nil. Where it's fetched from is
    /// CryptoDirectory.resolve's job.
    static func cryptoProduct(_ raw: String) -> String? { RustCore.optString("cryptoProduct", raw) ?? nil }

    /// Yahoo ticker for a stock / ETF / index symbol.
    static func yahoo(_ raw: String) -> String { RustCore.string("yahoo", raw) ?? raw.uppercased() }

    /// Series that come from FRED (St. Louis Fed) rather than Yahoo. Daily, weekly or monthly only.
    static func fredSeries(_ raw: String) -> String? { RustCore.optString("fred", raw) ?? nil }

    /// CNBC symbol for government bond yields (real OHLC, unlike FRED's daily closes).
    static func cnbcSymbol(_ raw: String) -> String? { RustCore.optString("cnbc", raw) ?? nil }

    /// Deribit volatility index currency for DVOL symbols.
    static func dvolCurrency(_ raw: String) -> String? { RustCore.optString("dvol", raw) ?? nil }

    /// Symbols with no free data source yet (computed crypto market caps, China 10Y).
    static func unsupported(_ raw: String) -> Bool { RustCore.flag("unsupported", raw) ?? false }

    /// Short name for display.
    static func display(_ raw: String) -> String { RustCore.string("display", raw) ?? raw }
}

/// Elapsed calendar time between two bars, for the range tool: days only on daily and longer timeframes ("92d"),
/// the two largest units on intraday ones ("3d 4h", "4h 15m", "45m").
enum Elapsed {
    static func format(_ seconds: TimeInterval, intraday: Bool) -> String { RustCore.elapsed(seconds, intraday: intraday) ?? "" }
}
