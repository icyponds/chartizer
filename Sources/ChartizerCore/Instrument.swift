import Foundation

// One description of what a symbol is, whatever source it comes from.
//
// Chartizer's own symbols (AAPL, TSX:SHOP, ZC1!, ZCZ6, EURUSD, COINBASE:BTCUSD, BINANCE:BTCUSDT.P, FRED:SOFR,
// AAPL261218C00200000) are parsed into an `Instrument` by grammar rules, not looked up. Each data source has a
// `SymbolTranslator` that turns an Instrument into that source's symbol and back, also by rules. Where a rule can't
// decide (a broker's internal contract id), `SymbolResolver` asks the source's own lookup API and caches the answer.
// The only tables are facts no rule gives: a futures root's home exchange and name (SymbolNames.swift), and a few
// shortcuts (SPX, GOLD) users type.

enum AssetClass: String, Codable, Sendable, CaseIterable {
    case equity, index, fx, future, option, crypto, rate, econ
}


struct Instrument: Hashable, Codable, Sendable {
    var assetClass: AssetClass
    /// Ticker, futures root, option underlying, crypto base asset, currency pair or series id.
    var root: String
    /// Exchange as Chartizer names it (NASDAQ, TSX, CME, CBOT, COINBASE…); nil when not given.
    var venue: String?
    /// Quote currency (crypto: USD, USDT…; FX: the second currency).
    var currency: String?

    // Futures: either the Nth nearest contract or a dated one.
    var continuous: Int?
    var contractMonth: Int?
    var contractYear: Int?

    // Options (OCC): expiry as yyyy-MM-dd, right, strike.
    var expiry: String?
    var right: OptionRight?
    var strike: Double?

    /// Crypto perpetual futures market.
    var perp = false

    /// The canonical Chartizer symbol for this instrument.
    var symbol: String {
        switch assetClass {
        case .future:
            if let n = continuous { return "\(root)\(n)!" }
            if let m = contractMonth, let y = contractYear { return "\(root)\(Instrument.monthLetters[m - 1])\(y % 10)" }
            return "\(root)1!"
        case .option: return OCC.symbol(self, padded: false) ?? root
        case .crypto: return "\(venue.map { "\($0):" } ?? "")\(root)\(currency ?? "USD")\(perp ? ".P" : "")"
        case .fx: return root + (currency ?? "")
        case .econ: return "FRED:\(root)"
        case .equity, .index, .rate:
            guard let v = venue, !Instrument.homeVenues.contains(v) else { return root }
            return "\(v):\(root)"
        }
    }

    static let monthLetters = Array("FGHJKMNQUVXZ")
    /// Venues that need no prefix (US listings).
    static let homeVenues: Set<String> = ["NASDAQ", "NYSE", "AMEX", "ARCA", "BATS", "CBOE", "US"]
    private static let currencies: Set<String> = ["USD", "EUR", "JPY", "GBP", "CHF", "CAD", "AUD", "NZD", "CNY", "CNH", "HKD", "SGD",
                                                  "SEK", "NOK", "DKK", "MXN", "ZAR", "TRY", "INR", "KRW", "BRL", "PLN", "ILS", "TWD", "THB"]
    static let indexShortcuts: Set<String> = ["SPX", "NDX", "DJI", "VIX", "RUT", "IXIC", "DXY", "NIKKEI", "NI225", "KOSPI", "MOVE"]

    /// Parse a Chartizer symbol. Formulas (AAPL/MSFT) aren't instruments: nil.
    static func parse(_ raw: String) -> Instrument? {
        let u = raw.uppercased().trimmingCharacters(in: .whitespaces)
        guard !u.isEmpty, u.rangeOfCharacter(from: CharacterSet(charactersIn: "/*+ ()")) == nil else { return nil }
        let parts = u.split(separator: ":")
        let venue = parts.count > 1 ? String(parts[0]) : nil
        let body = String(parts.last ?? "")

        if let series = SymbolMap.fredSeries(u) { return Instrument(assetClass: .econ, root: series, venue: "FRED") }
        if SymbolMap.cnbcSymbol(u) != nil { return Instrument(assetClass: .rate, root: body, venue: venue) }
        if let (ex, base, quote) = SymbolMap.cryptoParts(u) {
            return Instrument(assetClass: .crypto, root: base, venue: ex.isEmpty ? nil : ex, currency: quote, perp: SymbolMap.isPerp(u))
        }
        if let o = OCC.parse(body) { return o }
        if let f = FuturesInfo.of(u) {
            var i = Instrument(assetClass: .future, root: f.root, venue: f.exchange)
            if let c = f.contract { i.contractMonth = c.month; i.contractYear = c.year } else { i.continuous = f.nth ?? 1 }
            return i
        }
        // Market-cap series (CRYPTOCAP:TOTAL) are indices of the crypto market.
        if CapSeries.of(u) != nil { return Instrument(assetClass: .index, root: body, venue: venue) }
        // Aliases of a continuous future or an index (GOLD, USOIL → GC=F, CL=F; NAS100 → ^NDX): what they chart,
        // so a broker is never asked for the stock that shares the ticker (GOLD on NYSE).
        let y = SymbolMap.yahoo(u)
        if y.hasSuffix("=F"), let f = FuturesInfo.of(String(y.dropLast(2)) + "1!") {
            var i = Instrument(assetClass: .future, root: f.root, venue: f.exchange); i.continuous = 1
            return i
        }
        if y.hasPrefix("^"), !body.hasPrefix("^"), !indexShortcuts.contains(body) {
            return Instrument(assetClass: .index, root: String(y.dropFirst()), venue: venue)
        }
        if body.count == 6, currencies.contains(String(body.prefix(3))), currencies.contains(String(body.suffix(3))),
           venue == nil || ["FX", "OANDA", "FX_IDC", "FOREXCOM"].contains(venue!) {
            return Instrument(assetClass: .fx, root: String(body.prefix(3)), venue: nil, currency: String(body.suffix(3)))
        }
        if body.hasPrefix("^") || indexShortcuts.contains(body) {
            return Instrument(assetClass: .index, root: body.hasPrefix("^") ? String(body.dropFirst()) : body, venue: venue)
        }
        return Instrument(assetClass: .equity, root: body, venue: venue)
    }
}

// MARK: - OCC option symbols

/// The OCC option symbol: underlying (up to 6, space-padded in the 21-character form), yymmdd, C/P, strike × 1000
/// in 8 digits. AAPL261218C00200000 = AAPL Dec 18 2026 200 call.
enum OCC {
    static func parse(_ s0: String) -> Instrument? {
        let s = s0.replacingOccurrences(of: " ", with: "").uppercased()
        guard s.count >= 16, s.count <= 21 else { return nil }
        let strikePart = s.suffix(8), rightChar = s.dropLast(8).last, datePart = s.dropLast(9).suffix(6)
        let under = String(s.dropLast(15))
        guard !under.isEmpty, under.allSatisfy({ $0.isLetter || $0 == "." }), let k = Int(strikePart),
              datePart.allSatisfy(\.isNumber), let r = rightChar.flatMap({ OptionRight(rawValue: String($0)) }) else { return nil }
        let d = Array(datePart)
        let expiry = "20\(String(d[0...1]))-\(String(d[2...3]))-\(String(d[4...5]))"
        return Instrument(assetClass: .option, root: under, expiry: expiry, right: r, strike: Double(k) / 1000)
    }

    static func symbol(_ i: Instrument, padded: Bool) -> String? {
        guard i.assetClass == .option, let e = i.expiry, let r = i.right, let k = i.strike else { return nil }
        let ymd = e.replacingOccurrences(of: "-", with: "").dropFirst(2)
        let under = padded ? i.root.padding(toLength: 6, withPad: " ", startingAt: 0) : i.root
        return "\(under)\(ymd)\(r.rawValue)\(String(format: "%08d", Int((k * 1000).rounded())))"
    }
}

// MARK: - Translators

/// A data source's symbols, both ways, by rules. nil: the source doesn't carry it (or a lookup is needed: see
/// `needsLookup`).
protocol SymbolTranslator: Sendable {
    var provider: String { get }
    func symbol(for i: Instrument) -> String?
    func instrument(from s: String) -> Instrument?
    /// True when the source identifies this instrument by an id only its own lookup API gives (IBKR conids).
    func needsLookup(_ i: Instrument) -> Bool
}

extension SymbolTranslator {
    func needsLookup(_ i: Instrument) -> Bool { false }
}

/// Futures contract code with an N-digit year: ES + Z + 26.
private func futuresCode(_ i: Instrument, yearDigits: Int) -> String? {
    guard let m = i.contractMonth, let y = i.contractYear else { return nil }
    let yy = yearDigits == 1 ? y % 10 : y % 100
    return "\(i.root)\(Instrument.monthLetters[m - 1])\(String(format: "%0\(yearDigits)d", yy))"
}

/// Parses a dated futures code (ESZ26, ESZ6) given the root's known length.
private func parseFutures(_ s: String) -> Instrument? {
    guard let f = FuturesInfo.of(s), let c = f.contract else { return nil }
    return Instrument(assetClass: .future, root: f.root, venue: f.exchange, contractMonth: c.month, contractYear: c.year)
}

/// Yahoo Finance: suffix per exchange, =F / =X, ^ indices; dated futures ROOT+M+YY.SUFFIX. Delegates to the rules
/// in SymbolMap.yahoo, which the app already uses for every Yahoo request.
struct YahooTranslator: SymbolTranslator {
    let provider = "Yahoo"
    func symbol(for i: Instrument) -> String? {
        switch i.assetClass {
        case .econ, .rate, .crypto: return i.assetClass == .crypto ? "\(i.root)-\(i.currency == "USDT" || i.currency == "USDC" ? "USD" : i.currency ?? "USD")" : nil
        case .option: return OCC.symbol(i, padded: false)
        default: return SymbolMap.yahoo(i.symbol)
        }
    }
    private static let suffixVenue = ["TO": "TSX", "L": "LSE", "HK": "HKEX", "SS": "SSE", "SZ": "SZSE", "KS": "KRX", "T": "TSE",
                                      "PA": "EURONEXT", "MI": "MIL", "DE": "XETR"]
    func instrument(from s0: String) -> Instrument? {
        let s = s0.uppercased()
        if s.hasSuffix("=X") { return Instrument.parse(String(s.dropLast(2))) }
        if s.hasSuffix("=F") { return Instrument.parse(String(s.dropLast(2)) + "1!") }
        if let o = OCC.parse(s) { return o }
        if let dot = s.lastIndex(of: ".") {
            let base = String(s[..<dot]), sfx = String(s[s.index(after: dot)...])
            if let f = parseFutures(base), ["CBT", "CME", "NYM", "CMX", "NYB", "MGE"].contains(sfx) { return f }
            if let v = Self.suffixVenue[sfx] {
                let root = v == "HKEX" ? String(base.drop { $0 == "0" }) : (v == "TSX" ? base.replacingOccurrences(of: "-", with: ".") : base)
                return Instrument(assetClass: .equity, root: root, venue: v)
            }
        }
        let reverseIndex = ["^GSPC": "SPX", "^NDX": "NDX", "^DJI": "DJI", "^VIX": "VIX", "^RUT": "RUT", "^IXIC": "IXIC", "DX-Y.NYB": "DXY"]
        if let r = reverseIndex[s] { return Instrument(assetClass: .index, root: r) }
        if s.hasPrefix("^") { return Instrument(assetClass: .index, root: String(s.dropFirst())) }
        if s.contains("-"), let c = Instrument.parse(s), c.assetClass == .crypto { return c }
        return Instrument(assetClass: .equity, root: s.replacingOccurrences(of: "-", with: "."))
    }
}

/// Charles Schwab Trader API: equities as listed (share classes are confirmed by Schwab's instruments lookup),
/// indices "$SPX", futures "/ESZ26" ("/ES" for the front month), options OCC with the underlying padded to 6.
struct SchwabTranslator: SymbolTranslator {
    let provider = "Schwab"
    func symbol(for i: Instrument) -> String? {
        switch i.assetClass {
        case .equity: return Instrument.homeVenues.contains(i.venue ?? "US") ? i.root : nil
        case .index: return "$\(i.root)"
        case .future:
            if i.continuous == 1 { return "/\(i.root)" }
            return futuresCode(i, yearDigits: 2).map { "/\($0)" }
        case .option: return OCC.symbol(i, padded: true)
        default: return nil
        }
    }
    func instrument(from s: String) -> Instrument? {
        if s.hasPrefix("$") { return Instrument(assetClass: .index, root: String(s.dropFirst())) }
        if s.hasPrefix("/") {
            let b = String(s.dropFirst())
            return parseFutures(b) ?? FuturesInfo.roots[b].map { _ in Instrument(assetClass: .future, root: b, venue: FuturesInfo.roots[b]?.1, continuous: 1) }
        }
        if let o = OCC.parse(s) { return o }
        return (Instrument.parse(s) ?? Instrument(assetClass: .equity, root: s))
    }
}

/// tastytrade: equities as listed with "/" for share classes (BRK/B), futures "/ESZ6" (1-digit year), options OCC
/// padded to 6.
struct TastytradeTranslator: SymbolTranslator {
    let provider = "tastytrade"
    func symbol(for i: Instrument) -> String? {
        switch i.assetClass {
        case .equity: return Instrument.homeVenues.contains(i.venue ?? "US") ? i.root.replacingOccurrences(of: ".", with: "/") : nil
        case .future: return futuresCode(i, yearDigits: 1).map { "/\($0)" }
        case .option: return OCC.symbol(i, padded: true)
        case .crypto: return i.perp ? nil : "\(i.root)/\(i.currency == "USDT" || i.currency == "USDC" ? "USD" : i.currency ?? "USD")"
        default: return nil
        }
    }
    func instrument(from s: String) -> Instrument? {
        if s.hasPrefix("/") { return parseFutures(String(s.dropFirst())) }
        if let o = OCC.parse(s) { return o }
        if let slash = s.firstIndex(of: "/"), s.count - s.distance(from: s.startIndex, to: slash) == 4 {
            return Instrument(assetClass: .crypto, root: String(s[..<slash]), currency: String(s[s.index(after: slash)...]))
        }
        return Instrument(assetClass: .equity, root: s.replacingOccurrences(of: "/", with: "."))
    }
}

/// Tradier: US equities and indices as listed, options OCC without padding. No futures or crypto.
struct TradierTranslator: SymbolTranslator {
    let provider = "Tradier"
    func symbol(for i: Instrument) -> String? {
        switch i.assetClass {
        case .equity, .index: return Instrument.homeVenues.contains(i.venue ?? "US") ? i.root : nil
        case .option: return OCC.symbol(i, padded: false)
        default: return nil
        }
    }
    func instrument(from s: String) -> Instrument? { OCC.parse(s) ?? (Instrument.parse(s) ?? Instrument(assetClass: .equity, root: s)) }
}

/// E*TRADE: US equities as listed; options are requested by underlying + expiry + strike + type (the OCC fields), and
/// quoted as "AAPL:2026:12:18:CALL:200". No futures, no crypto.
struct ETradeTranslator: SymbolTranslator {
    let provider = "E*TRADE"
    func symbol(for i: Instrument) -> String? {
        switch i.assetClass {
        case .equity, .index: return Instrument.homeVenues.contains(i.venue ?? "US") ? i.root : nil
        case .option:
            guard let e = i.expiry, let r = i.right, let k = i.strike else { return nil }
            let ymd = e.split(separator: "-")
            return "\(i.root):\(ymd.joined(separator: ":")):\(r == .call ? "CALL" : "PUT"):\(Self.strike(k))"
        default: return nil
        }
    }
    static func strike(_ k: Double) -> String { k == k.rounded() ? String(Int(k)) : String(k) }
    func instrument(from s: String) -> Instrument? {
        let p = s.split(separator: ":").map(String.init)
        if p.count == 6, let k = Double(p[5]) {
            return Instrument(assetClass: .option, root: p[0], expiry: "\(p[1])-\(p[2])-\(p[3])", right: p[4] == "CALL" ? .call : .put, strike: k)
        }
        return (Instrument.parse(s) ?? Instrument(assetClass: .equity, root: s))
    }
}

/// Alpaca: US equities with "." for share classes, crypto as "BTC/USD", options OCC without padding.
struct AlpacaTranslator: SymbolTranslator {
    let provider = "Alpaca"
    func symbol(for i: Instrument) -> String? {
        switch i.assetClass {
        case .equity: return Instrument.homeVenues.contains(i.venue ?? "US") ? i.root : nil
        case .option: return OCC.symbol(i, padded: false)
        case .crypto: return i.perp ? nil : "\(i.root)/\(i.currency ?? "USD")"
        default: return nil
        }
    }
    func instrument(from s: String) -> Instrument? {
        if let o = OCC.parse(s) { return o }
        if let slash = s.firstIndex(of: "/") {
            return Instrument(assetClass: .crypto, root: String(s[..<slash]), currency: String(s[s.index(after: slash)...]))
        }
        return (Instrument.parse(s) ?? Instrument(assetClass: .equity, root: s))
    }
}

/// Interactive Brokers: every contract is a numeric conid. The rules give the search key (symbol, security type,
/// exchange, month); the conid itself comes from IBKR's contract search and is cached by SymbolResolver.
struct IBKRTranslator: SymbolTranslator {
    let provider = "IBKR"
    func symbol(for i: Instrument) -> String? { nil }
    func instrument(from s: String) -> Instrument? { nil }
    func needsLookup(_ i: Instrument) -> Bool { [.equity, .index, .future, .option, .fx].contains(i.assetClass) }
    /// Search parameters for /iserver/secdef/search and /trsrv/futures.
    func searchKey(_ i: Instrument) -> [String: String]? {
        switch i.assetClass {
        case .equity: return ["symbol": i.root.replacingOccurrences(of: ".", with: " "), "secType": "STK"]
        case .index: return ["symbol": i.root, "secType": "IND"]
        case .future:
            var k = ["symbol": i.root, "secType": "FUT", "exchange": i.venue ?? ""]
            if let m = i.contractMonth, let y = i.contractYear { k["month"] = "\(DateFormatter.monYY(m, y))" }
            return k
        case .option:
            guard let e = i.expiry, let r = i.right, let s = i.strike else { return nil }
            return ["symbol": i.root, "secType": "OPT", "month": String(e.prefix(7)), "right": r.rawValue, "strike": String(s)]
        case .fx: return ["symbol": i.root, "secType": "CASH", "currency": i.currency ?? "USD"]
        default: return nil
        }
    }
}

private extension DateFormatter {
    /// IBKR month keys: "DEC26".
    static func monYY(_ m: Int, _ y: Int) -> String {
        let mons = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
        return "\(mons[m - 1])\(String(format: "%02d", y % 100))"
    }
}

enum SymbolTranslators {
    static let all: [any SymbolTranslator] = [YahooTranslator(), SchwabTranslator(), ETradeTranslator(), TradierTranslator(),
                                              AlpacaTranslator(), TastytradeTranslator(), IBKRTranslator()]
    static func named(_ p: String) -> (any SymbolTranslator)? { all.first { $0.provider.lowercased() == p.lowercased() } }
}

// MARK: - Resolution

/// Resolution order for a (provider, instrument): the cache, then the provider's rules, then the provider's own lookup
/// API (passed in by the adapter) to confirm or resolve; answers are cached for a day. nil means the provider doesn't
/// carry it, and the caller falls back to the next source.
actor SymbolResolver {
    static let shared = SymbolResolver()
    private var cache: [String: (String?, Date)] = [:]
    private(set) var log: [String] = []

    func resolve(_ i: Instrument, with t: any SymbolTranslator,
                 lookup: (@Sendable (Instrument, String?) async -> String?)? = nil) async -> String? {
        let key = "\(t.provider)|\(i.symbol)"
        if let (v, at) = cache[key], Date().timeIntervalSince(at) < 86400 { return v }
        let rule = t.symbol(for: i)
        var v = rule
        if let lookup, rule == nil ? t.needsLookup(i) : true {
            v = await lookup(i, rule) ?? (t.needsLookup(i) ? nil : rule)
        }
        cache[key] = (v, Date())
        if v == nil { log.append("\(t.provider) has no \(i.symbol)"); if log.count > 200 { log.removeFirst(50) } }
        return v
    }

    func forget() { cache = [:] }
}
