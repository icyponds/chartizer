import Foundation

struct Bar: Sendable {
    let time: Date
    let open: Double
    let high: Double
    let low: Double
    let close: Double
    let volume: Double
}

struct ChartEvent: Sendable {
    enum Kind: Sendable { case dividend, earnings }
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
    var extChangePercent: Double? { ext.map { price == 0 ? 0 : ($0 - price) / price * 100 } }
}

/// US stock session for a bar time: regular 9:30–16:00 ET, pre 4:00–9:30, post 16:00–20:00, else overnight.
enum USSession { case regular, pre, post, overnight
    static func of(_ t: Date) -> USSession {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
        let c = cal.dateComponents([.hour, .minute], from: t)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        switch m {
        case 570..<960: return .regular
        case 240..<570: return .pre
        case 960..<1200: return .post
        default: return .overnight
        }
    }
}

extension SymbolMap {
    /// US-listed stock or ETF on Yahoo (has pre/post-market sessions), as opposed to futures, indices, FX, crypto, bonds.
    /// A company (stock/ETF on Yahoo) that can have earnings, i.e. not an index, future, FX pair, crypto, bond, macro series or formula.
    static func hasFinancials(_ raw: String) -> Bool {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.flag("hasFinancials", raw) { return r }
        #endif
        guard cryptoProduct(raw) == nil, CapSeries.of(raw) == nil, cnbcSymbol(raw) == nil, fredSeries(raw) == nil, dvolCurrency(raw) == nil,
              Expr.parse(raw) == nil, !raw.hasSuffix("!"), FuturesInfo.of(raw) == nil else { return false }
        let y = yahoo(raw)
        return !y.hasPrefix("^") && !y.hasSuffix("=F") && !y.hasSuffix("=X") && !y.contains("-USD")
    }

    static func hasExtendedSession(_ raw: String) -> Bool {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.flag("hasExtended", raw) { return r }
        #endif
        guard cryptoProduct(raw) == nil, CapSeries.of(raw) == nil, cnbcSymbol(raw) == nil, fredSeries(raw) == nil, dvolCurrency(raw) == nil,
              Expr.parse(raw) == nil else { return false }
        let y = yahoo(raw)
        return !y.hasPrefix("^") && !y.hasSuffix("=F") && !y.hasSuffix("=X") && !y.contains(".")
    }
}

/// Timeframe range (seconds left out). Raw values are what the toolbar shows.
enum Interval: String, CaseIterable, Identifiable, Codable {
    case m1 = "1m", m2 = "2m", m3 = "3m", m5 = "5m", m10 = "10m", m15 = "15m", m30 = "30m", m45 = "45m"
    case h1 = "1h", h2 = "2h", h3 = "3h", h4 = "4h", h6 = "6h", h8 = "8h", h12 = "12h"
    case d1 = "D", d2 = "2D", d3 = "3D", w1 = "W", w2 = "2W", mo1 = "M", mo3 = "3M", mo6 = "6M", mo12 = "12M"
    var id: String { rawValue }

    /// Default starred timeframes (the default favorites).
    static let defaultFavorites: [Interval] = [.m5, .m15, .h1, .h4, .d1, .w1, .mo1, .mo3, .mo6, .mo12]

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
    func base(from supported: [Int]) -> Int {
        guard let m = minutes else { return supported.max() ?? 1 }
        return supported.filter { m % $0 == 0 }.max() ?? 1
    }
}

/// Bars from a series of snapshots (a value at each time, no ranges): each sample becomes a bar that opens at the
/// previous sample and closes at its own, so resampled candles show the real move instead of flat dots.
func candlesFromSamples(_ pts: [(Date, Double)]) -> [Bar] {
    #if RUST_CORE
    if RustCore.enabled, let r = RustCore.candlesFromSamples(pts) { return r }
    #endif
    var out: [Bar] = []
    out.reserveCapacity(pts.count)
    var prev: Double?
    for (t, v) in pts where v.isFinite {
        let o = prev ?? v
        out.append(Bar(time: t, open: o, high: max(o, v), low: min(o, v), close: v, volume: 0))
        prev = v
    }
    return out
}

/// Groups bars into this timeframe's buckets. Intraday buckets start at each day's first bar
/// (09:30 for US stocks, 00:00 UTC for crypto). Safe to apply to bars already at the target size.
func resample(_ bars: [Bar], to interval: Interval, timeZone: TimeZone = TimeZone(identifier: "America/New_York")!) -> [Bar] {
    guard bars.count > 1 else { return bars }
    #if RUST_CORE
    if RustCore.enabled, let r = RustCore.resample(bars, to: interval, timeZone: timeZone) { return r }
    #endif
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    var iso = Calendar(identifier: .iso8601)
    iso.timeZone = cal.timeZone
    var dayStart: (Date, Date)? = nil     // (calendar day, first bar time of that day)
    func key(_ t: Date) -> Int {
        if let mins = interval.minutes {
            let day = cal.startOfDay(for: t)
            if dayStart?.0 != day { dayStart = (day, t) }
            let since = Int(t.timeIntervalSince(dayStart!.1) / 60)
            return Int(day.timeIntervalSince1970 / 60) + since / mins
        }
        if interval.weeks != nil { return Int(iso.dateInterval(of: .weekOfYear, for: t)!.start.timeIntervalSince1970) }
        if interval.days != nil { return Int(cal.startOfDay(for: t).timeIntervalSince1970) }
        switch interval {
        default:
            let c = cal.dateComponents([.year, .month], from: t)
            return c.year! * 100 + (c.month! - 1) / (interval.months ?? 1)
        }
    }
    var out: [Bar] = []
    out.reserveCapacity(bars.count)
    var chunk: [Bar] = []
    var current = Int.min
    // 2D/3D/2W: every n sessions (or weeks) make one bar, counting only periods that have data.
    let every = interval.days ?? interval.weeks ?? 1
    var lastBase = Int.min, ordinal = -1
    for b in bars {
        var k = key(b.time)
        if every > 1 {
            if k != lastBase { lastBase = k; ordinal += 1 }
            k = ordinal / every
        }
        if k != current, !chunk.isEmpty { out += aggregate(chunk, size: chunk.count); chunk.removeAll(keepingCapacity: true) }
        current = k
        chunk.append(b)
    }
    if !chunk.isEmpty { out += aggregate(chunk, size: chunk.count) }
    return out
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

/// Simple moving average; returns NaN until enough bars exist.
func sma(_ values: [Double], _ n: Int) -> [Double] {
    guard n > 0 else { return [] }
    var out = [Double](repeating: .nan, count: values.count)
    var sum = 0.0
    for i in values.indices {
        sum += values[i]
        if i >= n { sum -= values[i - n] }
        if i >= n - 1 { out[i] = sum / Double(n) }
    }
    return out
}

/// Exponential moving average seeded with the SMA of the first n values.
func ema(_ values: [Double], _ n: Int) -> [Double] {
    guard n > 0, values.count >= n else { return [Double](repeating: .nan, count: values.count) }
    var out = [Double](repeating: .nan, count: values.count)
    let k = 2.0 / Double(n + 1)
    var prev = values[0..<n].reduce(0, +) / Double(n)
    out[n - 1] = prev
    for i in n..<values.count {
        prev = values[i] * k + prev * (1 - k)
        out[i] = prev
    }
    return out
}

/// Combines consecutive bars into groups of `size` (used to make 1h bars from 15m bars).
func aggregate(_ bars: [Bar], size: Int) -> [Bar] {
    guard size > 1 else { return bars }
    #if RUST_CORE
    if RustCore.enabled, let r = RustCore.aggregate(bars, size: size) { return r }
    #endif
    var out: [Bar] = []
    out.reserveCapacity(bars.count / size + 1)
    var i = 0
    while i < bars.count {
        let chunk = bars[i..<min(i + size, bars.count)]
        out.append(Bar(time: chunk.first!.time, open: chunk.first!.open,
                       high: chunk.map(\.high).max()!, low: chunk.map(\.low).min()!,
                       close: chunk.last!.close, volume: chunk.reduce(0) { $0 + $1.volume }))
        i += size
    }
    return out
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

    static let cryptoExchanges: Set<String> = ["COINBASE", "BINANCE", "BINANCEUS", "KRAKEN", "BITSTAMP", "GEMINI", "CRYPTO", "BITFINEX",
                                               "OKX", "BYBIT", "KUCOIN", "MEXC", "GATEIO", "BITGET", "HTX", "CRYPTOCOM", "HYPERLIQUID"]

    /// Exchange prefix, base and quote of a crypto symbol ("KRAKEN:KASUSD" -> KRAKEN, KAS, USD; "BTC-USD" -> "", BTC, USD).
    /// A perpetual futures market: a ".P" suffix (HYPERLIQUID:HYPEUSD.P, OKX:BTCUSDT.P).
    static func isPerp(_ raw: String) -> Bool { raw.uppercased().hasSuffix(".P") }

    static func cryptoParts(_ raw: String) -> (String, String, String)? {
        let r = raw.uppercased()
        let parts = (r.hasSuffix(".P") ? String(r.dropLast(2)) : r).split(separator: ":")
        let exch = parts.count > 1 ? String(parts[0]) : ""
        let sym = String(parts.last ?? "")
        if sym.contains("-") {
            let p = sym.split(separator: "-").map(String.init)
            return p.count == 2 && cryptoQuotes.contains(p[1]) ? (exch, p[0], p[1]) : nil
        }
        guard cryptoExchanges.contains(exch) else { return nil }
        for q in ["USDT", "USDC", "USD", "EUR", "BTC"] where sym.hasSuffix(q) && sym.count > q.count {
            return (exch, String(sym.dropLast(q.count)), q)
        }
        return nil
    }

    /// "BASE-QUOTE" (stablecoins shown as USD) if the symbol is crypto, else nil. Where it's fetched from is
    /// CryptoDirectory.resolve's job.
    static func cryptoProduct(_ raw: String) -> String? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.optString("cryptoProduct", raw) { return r }
        #endif
        guard let (_, b, q) = cryptoParts(raw) else { return nil }
        return "\(b)-\(q == "USDT" || q == "USDC" ? "USD" : q)"
    }

    /// Yahoo ticker for a stock / ETF / index symbol.
    static func yahoo(_ raw: String) -> String {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.string("yahoo", raw) { return r }
        #endif
        let parts = raw.uppercased().split(separator: ":")
        let exch = parts.count > 1 ? String(parts[0]) : ""
        var sym = String(parts.last ?? "")
        let indices = ["SPX": "^GSPC", "NDX": "^NDX", "DJI": "^DJI", "VIX": "^VIX", "RUT": "^RUT", "IXIC": "^IXIC",
                       "DXY": "DX-Y.NYB", "US10Y": "^TNX", "TNX": "^TNX"]
        if let i = indices[sym], ["SP", "TVC", "CBOE", "NASDAQ", "DJ", "RUSSELL", "INDEX", ""].contains(exch) {
            return i
        }
        if let a = yahooAlias[sym], exch.isEmpty || ["TVC", "CME", "CME_MINI", "CBOT", "COMEX", "NYMEX", "CBOE", "OANDA", "FX", "CAPITALCOM", "INDEX", "PEPPERSTONE", "TOCOM", "KRX"].contains(exch) { return a }
        switch exch {
        case "TSX": return sym.replacingOccurrences(of: ".", with: "-") + ".TO"
        case "LSE": return sym + ".L"
        case "HKEX": return String(repeating: "0", count: max(0, 4 - sym.count)) + sym + ".HK"
        case "SSE": return sym + ".SS"
        case "SZSE": return sym + ".SZ"
        case "KRX": return sym + ".KS"
        case "TSE": return sym + ".T"
        case "EURONEXT": return sym + ".PA"
        case "MIL": return sym + ".MI"
        case "XETR": return sym + ".DE"
        default: break
        }
        if sym.hasSuffix("1!") { return String(sym.dropLast(2)) + "=F" }   // continuous futures: CL1! -> CL=F
        if let c = FuturesInfo.yahooContract(sym) { return c }             // ZCZ6 -> ZCZ26.CBT, CL2! -> CLG27.NYM
        // Currency pairs: EURUSD, FX:GBPJPY -> EURUSD=X.
        let ccy: Set<String> = ["USD", "EUR", "JPY", "GBP", "CHF", "CAD", "AUD", "NZD", "CNY", "CNH", "HKD", "SGD", "SEK", "NOK",
                                "DKK", "MXN", "ZAR", "TRY", "INR", "KRW", "BRL", "PLN", "ILS", "TWD", "THB"]
        if sym.count == 6, ccy.contains(String(sym.prefix(3))), ccy.contains(String(sym.suffix(3))) { return sym + "=X" }
        // BRK.B -> BRK-B, but keep Yahoo exchange suffixes from search results (0700.HK, 005930.KS, MC.PA).
        // One-letter Yahoo exchange suffixes stay (7203.T Tokyo, VOD.L London, SAP.F Frankfurt, ABC.V TSX Venture).
        if let dot = sym.lastIndex(of: "."), sym[sym.index(after: dot)...].count == 1,
           !["T", "L", "F", "V"].contains(String(sym[sym.index(after: dot)...])) {
            sym = sym.replacingOccurrences(of: ".", with: "-")
        }
        return sym
    }

    /// Display symbols that map to a different Yahoo ticker.
    static let yahooAlias: [String: String] = [
        "SPX500": "^GSPC", "NAS100": "^NDX", "US30": "^DJI", "NIKKEI": "^N225", "NI225": "^N225", "KOSPI": "^KS11",
        "MOVE": "^MOVE", "US03MY": "^IRX", "US05Y": "^FVX", "US30Y": "^TYX", "VX1!": "^VIX",
        "GOLD": "GC=F", "SILVER": "SI=F", "USOIL": "CL=F", "UKOIL": "BZ=F", "SPOTBRENT": "BZ=F", "NATURALGAS": "NG=F",
        "SOYBEAN": "ZS=F", "CORN": "ZC=F", "WHEAT": "ZW=F", "COPPER": "HG=F", "PLATINUM": "PL=F",
    ]

    /// Series that come from FRED (St. Louis Fed) rather than Yahoo. Daily, weekly or monthly only.
    static let fredAlias: [String: String] = [
        "US01Y": "DGS1", "US02Y": "DGS2", "US20Y": "DGS20",
        // FRED only has monthly long-term yields for other countries.
        "DE10Y": "IRLTLT01DEM156N", "JP10Y": "IRLTLT01JPM156N", "GB10Y": "IRLTLT01GBM156N",
        "IT10Y": "IRLTLT01ITM156N", "FR10Y": "IRLTLT01FRM156N",
    ]

    static func fredSeries(_ raw: String) -> String? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.optString("fred", raw) { return r }
        #endif
        let parts = raw.uppercased().split(separator: ":")
        if parts.count == 2, parts[0] == "FRED" || parts[0] == "ECONOMICS" { return String(parts[1]) }
        return parts.count == 1 ? fredAlias[String(parts[0])] : nil
    }

    /// CNBC symbol for government bond yields (real OHLC, unlike FRED's daily closes).
    static let cnbcUS: [String: String] = [
        "US01MY": "US1M", "US1M": "US1M", "US03MY": "US3M", "US3M": "US3M", "US06MY": "US6M", "US6M": "US6M",
        "US01Y": "US1Y", "US1Y": "US1Y", "US02Y": "US2Y", "US2Y": "US2Y", "US05Y": "US5Y", "US5Y": "US5Y",
        "US07Y": "US7Y", "US7Y": "US7Y", "US10Y": "US10Y", "TNX": "US10Y", "US20Y": "US20Y", "US30Y": "US30Y",
    ]
    static func cnbcSymbol(_ raw: String) -> String? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.optString("cnbc", raw) { return r }
        #endif
        let parts = raw.uppercased().split(separator: ":")
        let exch = parts.count > 1 ? String(parts[0]) : ""
        guard ["", "TVC", "CNBC", "BONDS"].contains(exch), let sym = parts.last.map(String.init) else { return nil }
        if let s = cnbcUS[sym] { return s }
        let foreign = ["DE", "GB", "JP", "FR", "IT", "CA", "AU", "CN"]
        if sym.count == 5, sym.hasSuffix("10Y"), foreign.contains(String(sym.prefix(2))) { return "\(sym)-\(sym.prefix(2))" }
        return nil
    }

    /// Deribit volatility index currency for DVOL symbols.
    static func dvolCurrency(_ raw: String) -> String? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.optString("dvol", raw) { return r }
        #endif
        let u = raw.uppercased()
        if u == "DERIBIT:DVOL" || u == "DVOL" { return "BTC" }
        if u == "DERIBIT:ETHDVOL" || u == "ETHDVOL" { return "ETH" }
        return nil
    }

    /// Symbols with no free data source yet (computed crypto market caps, China 10Y).
    static func unsupported(_ raw: String) -> Bool {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.flag("unsupported", raw) { return r }
        #endif
        let u = raw.uppercased()
        return u.hasPrefix("CRYPTOCAP:") && CapSeries.of(u) == nil
    }

    /// Short name for display.
    static func display(_ raw: String) -> String {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.string("display", raw) { return r }
        #endif
        guard raw.contains(":") else { return raw }
        if raw.uppercased().hasPrefix(Portfolio.geoPrefix) { return String(raw.dropFirst(Portfolio.geoPrefix.count)) + " (geometric)" }
        // Strip every exchange prefix, so "FRED:SOFR - FRED:IORB" shows as "SOFR - IORB".
        return raw.replacingOccurrences(of: #"[A-Za-z_]+:"#, with: "", options: .regularExpression)
    }
}

/// Elapsed calendar time between two bars, for the range tool: days only on daily and longer timeframes ("92d"),
/// the two largest units on intraday ones ("3d 4h", "4h 15m", "45m").
enum Elapsed {
    static func format(_ seconds: TimeInterval, intraday: Bool) -> String {
        let s = Int(abs(seconds).rounded())
        if !intraday { return "\(Int((Double(s) / 86400).rounded()))d" }
        let units = [(s / 86400, "d"), (s % 86400 / 3600, "h"), (s % 3600 / 60, "m")]
        let parts = units.drop { $0.0 == 0 }.prefix(2).filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }
        return parts.isEmpty ? "0m" : parts.joined(separator: " ")
    }
}
