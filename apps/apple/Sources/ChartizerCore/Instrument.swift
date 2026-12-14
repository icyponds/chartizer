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
    var symbol: String { RustCore.instrumentSymbol(self) ?? root }

    /// Venues that need no prefix (US listings).
    static let homeVenues: Set<String> = ["NASDAQ", "NYSE", "AMEX", "ARCA", "BATS", "CBOE", "US"]

    /// Parse a Chartizer symbol. Formulas (AAPL/MSFT) aren't instruments: nil.
    static func parse(_ raw: String) -> Instrument? { RustCore.instrumentParse(raw) ?? nil }
}

// MARK: - OCC option symbols

/// The OCC option symbol: underlying (up to 6, space-padded in the 21-character form), yymmdd, C/P, strike × 1000
/// in 8 digits. AAPL261218C00200000 = AAPL Dec 18 2026 200 call.
enum OCC {
    static func parse(_ s: String) -> Instrument? { RustCore.occParse(s) ?? nil }
    static func symbol(_ i: Instrument, padded: Bool) -> String? { RustCore.occSymbol(i, padded: padded) ?? nil }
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

/// A source's rules, in the Rust core (instrument.rs): Yahoo (suffix per exchange, =F / =X, ^ indices, dated futures
/// ROOT+M+YY.SUFFIX), Schwab ($SPX, /ESZ26, OCC padded), tastytrade (BRK/B, /ESZ6, BTC/USD), Tradier, E*TRADE
/// (AAPL:2026:12:18:CALL:200), Alpaca (BTC/USD, OCC) and IBKR (numeric conids from its own search: SymbolResolver).
struct RuleTranslator: SymbolTranslator {
    let provider: String
    func symbol(for i: Instrument) -> String? { RustCore.translate(provider, "symbol", instrument: i) as? String }
    func instrument(from s: String) -> Instrument? { RustCore.instrument(RustCore.translate(provider, "instrument", symbol: s)) ?? nil }
    func needsLookup(_ i: Instrument) -> Bool { RustCore.translate(provider, "needsLookup", instrument: i) as? Bool ?? false }

    static let yahoo = RuleTranslator(provider: "Yahoo"), schwab = RuleTranslator(provider: "Schwab")
    static let etrade = RuleTranslator(provider: "E*TRADE"), tradier = RuleTranslator(provider: "Tradier")
    static let alpaca = RuleTranslator(provider: "Alpaca"), tastytrade = RuleTranslator(provider: "tastytrade")
}

/// Interactive Brokers: every contract is a numeric conid. The rules give the search key (symbol, security type,
/// exchange, month); the conid itself comes from IBKR's contract search and is cached by SymbolResolver.
struct IBKRTranslator: SymbolTranslator {
    let provider = "IBKR"
    private var rules: RuleTranslator { RuleTranslator(provider: provider) }
    func symbol(for i: Instrument) -> String? { rules.symbol(for: i) }
    func instrument(from s: String) -> Instrument? { rules.instrument(from: s) }
    func needsLookup(_ i: Instrument) -> Bool { rules.needsLookup(i) }
    /// Search parameters for /iserver/secdef/search and /trsrv/futures.
    func searchKey(_ i: Instrument) -> [String: String]? { RustCore.translate(provider, "searchKey", instrument: i) as? [String: String] }
}

enum SymbolTranslators {
    static let all: [any SymbolTranslator] = [RuleTranslator.yahoo, RuleTranslator.schwab, RuleTranslator.etrade, RuleTranslator.tradier,
                                              RuleTranslator.alpaca, RuleTranslator.tastytrade, IBKRTranslator()]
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
