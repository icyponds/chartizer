import Foundation

// Crypto from several exchanges' free public market data (no keys):
// Coinbase → Kraken → Binance (public data mirror) → OKX → Hyperliquid. A symbol with an exchange prefix (KRAKEN:KASUSD)
// goes to that exchange when it lists the pair; otherwise the first exchange that has it wins, USD first, else USDT.
// Perpetuals carry a ".P" suffix (HYPERLIQUID:HYPEUSD.P, OKX:BTCUSDT.P). Daily and longer charts on the default feed
// are stitched: older bars from whichever exchange has the longest history are put in front, when the two agree
// within 1% where they meet. A feed picked for a symbol (Feed menu, set_feed) is used alone.
// (Bybit's API and Binance futures block US connections, so they aren't used.)

enum CryptoVenue: String, CaseIterable, Codable, Sendable {
    case coinbase = "COINBASE", kraken = "KRAKEN", binance = "BINANCE", okx = "OKX", hyperliquid = "HYPERLIQUID"
    var title: String {
        switch self { case .coinbase: "Coinbase"; case .kraken: "Kraken"; case .binance: "Binance"; case .okx: "OKX"; case .hyperliquid: "Hyperliquid" }
    }
}

/// A resolved market: venue + base/quote, plus that venue's own ids.
struct CryptoPair: Hashable, Sendable {
    let venue: CryptoVenue
    let base: String
    let quote: String
    let rest: String        // id for REST calls: BTC-USD, XXBTZUSD, BTCUSDT, BTC-USDT
    let ws: String          // id on the venue's websocket: BTC-USD, BTC/USD, btcusdt, BTC-USDT, HYPE / @107 (Hyperliquid)
    var perp = false
    var key: String { "\(venue.rawValue):\(ws)" }
    var label: String { "\(venue.title) · \(base)/\(quote) · \(perp ? "perp" : "spot")" }
    /// The symbol that names exactly this market: HYPERLIQUID:HYPEUSD.P, KRAKEN:BTCUSD.
    var symbol: String { "\(venue.rawValue):\(base)\(quote)\(perp ? ".P" : "")" }
}

/// What each venue lists, downloaded once a day by chartizer-data (crypto.rs, cached in Platform.cacheDir) and read
/// synchronously here (Store, symbol routing) from the lists in memory; refreshed in the background. The routing rule,
/// the Feed menu's markets and search hits are the core's (chartizer_core::crypto::Directory, core/chartizer-ffi/src/
/// swift_crypto.rs); the feed picked per symbol stays in prefs.json here.
final class CryptoDirectory: @unchecked Sendable {
    static let shared = CryptoDirectory()
    static let changed = Notification.Name("CryptoDirectoryChanged")

    private let lock = NSLock()
    /// Answers already given ("o|raw" / "d|raw" → market), dropped when the lists or a feed choice change.
    private var memo: [String: CryptoPair?] = [:]
    private var refreshTask: Task<Void, Never>?

    private init() { _ = RustData.ready; startRefresh(wait: true) }

    var isLoaded: Bool { (RustCore.call("cryptoLoaded", [:])?["loaded"] as? Bool) ?? false }

    /// Waits for a market-list download in progress, if any (a symbol missing from an older cached list may be new).
    func awaitRefresh() async {
        await lock.withLock { refreshTask }?.value
        _ = try? await RustData.call("cryptoEnsure", ["wait": true])
    }

    /// Waits for the first download when there is no cached list yet.
    func ensureLoaded() async {
        if isLoaded { return }
        await lock.withLock { refreshTask }?.value
        if !isLoaded, let r = try? await RustData.call("cryptoEnsure", [:]), r["changed"] as? Bool == true { listsChanged() }
    }

    private func startRefresh(wait: Bool) {
        lock.withLock {
            guard refreshTask == nil else { return }
            refreshTask = Task.detached(priority: .utility) { [weak self] in
                let r = try? await RustData.call("cryptoEnsure", ["wait": wait])
                guard let self else { return }
                self.lock.withLock { self.refreshTask = nil }
                if r?["changed"] as? Bool == true { self.listsChanged() }
            }
        }
    }

    private func listsChanged() {
        lock.withLock { memo = [:] }
        Task { @MainActor in NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    private static func pair(_ v: Any?) -> CryptoPair? {
        guard let o = v as? [String: Any], let venue = (o["venue"] as? String).flatMap(CryptoVenue.init(rawValue:)),
              let base = o["base"] as? String, let quote = o["quote"] as? String,
              let rest = o["rest"] as? String, let ws = o["ws"] as? String else { return nil }
        return CryptoPair(venue: venue, base: base, quote: quote, rest: rest, ws: ws, perp: (o["perp"] as? Bool) ?? false)
    }

    private static func pairs(_ fn: String, _ args: [String: Any]) -> [CryptoPair] {
        ((RustCore.call(fn, args)?["pairs"] as? [Any]) ?? []).compactMap(pair)
    }

    // MARK: Feed choice per symbol (prefs.json "crypto.feeds", synced)

    /// The market picked for a symbol in the Feed menu, if any (otherwise the default: its exchange, stitched).
    func feed(for raw: String) -> String? { LocalPrefs.shared.stringMap("crypto.feeds")[raw.uppercased()] }

    func setFeed(_ feed: String?, for raw: String) {
        var m = LocalPrefs.shared.stringMap("crypto.feeds")
        m[raw.uppercased()] = feed?.uppercased()
        LocalPrefs.shared.set(m.isEmpty ? nil : m, forKey: "crypto.feeds")
        lock.withLock { memo = [:] }
    }

    /// Every market for this coin on each exchange, read from the exchanges' own market lists: spot in every quote
    /// currency (USD, USDC, USDT, EUR, BTC…) and perpetuals. Per exchange: dollar quotes first, then the rest.
    func feeds(for raw: String) -> [CryptoPair] { Self.pairs("cryptoFeeds", ["raw": raw]) }

    /// Where to get this symbol: "COINBASE:BTCUSD", "KRAKEN:KASUSD", "BINANCE:TRXUSDT", "BTC-USD", "CRYPTO:HYPEUSD".
    func resolve(_ raw: String) -> CryptoPair? { resolve(raw, override: true) }

    /// For live prices (websocket, polling): also an index name whose feed is a perpetual (NAS100 on Hyperliquid).
    func resolveLive(_ raw: String) -> CryptoPair? {
        if let e = IndexCFD.effective(raw) { return SymbolMap.cryptoProduct(e) != nil ? resolve(e) : nil }
        return resolve(raw)
    }

    /// The market a symbol reads: the one picked for it (`override`), else its exchange's (or the first that lists it).
    func market(for raw0: String, override: Bool = true) -> String { override ? (feed(for: raw0) ?? raw0) : raw0 }

    func resolve(_ raw0: String, override: Bool) -> CryptoPair? {
        let raw = market(for: raw0, override: override)
        let key = (override ? "o|" : "d|") + raw
        if let hit = lock.withLock({ memo[key] }) { return hit }
        let p = Self.pair(RustCore.call("cryptoResolve", ["raw": raw])?["pair"])
        // Before the first list arrives everything goes to Coinbase: not worth remembering.
        if isLoaded { lock.withLock { memo[key] = .some(p) } }
        return p
    }

    /// Search: venues that list this coin, best first (one hit per venue, USD preferred over USDT).
    func search(_ query: String) -> [CryptoPair] { Self.pairs("cryptoSearch", ["query": query]) }
}

// MARK: - REST: bars and quotes per venue

struct MultiCryptoProvider: DataProvider {
    private func pair(_ s: String) async -> CryptoPair? {
        await CryptoDirectory.shared.ensureLoaded()
        if let p = CryptoDirectory.shared.resolve(s) { return p }
        await CryptoDirectory.shared.awaitRefresh()
        return CryptoDirectory.shared.resolve(s)
    }

    /// A symbol's bars from chartizer-data (crypto.rs): its exchange's, and on daily and longer charts of a spot
    /// symbol's default feed older history from the exchange that has the most, joined where the two agree within 1%.
    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        await CryptoDirectory.shared.ensureLoaded()
        let picked = CryptoDirectory.shared.feed(for: symbol)
        let r = try await RustData.call("cryptoBars", ["raw": picked ?? symbol, "interval": interval.rawValue, "picked": picked != nil])
        guard let bars = RustCore.bars(r["bars"]) else { throw DataError.badResponse("Unexpected response") }
        if let info = r["info"] as? [String: Any] {
            CryptoSources.shared.record(symbol, sources: (info["sources"] as? [String]) ?? [],
                                        seams: (info["seams"] as? [[String: Any]]) ?? [], note: info["note"] as? String)
        }
        return bars
    }

    /// Last price and the 00:00 UTC open (Hyperliquid: over the last 24 hours), per symbol, from chartizer-data.
    func quotes(symbols: [String]) async throws -> [String: Quote] {
        guard !symbols.isEmpty else { return [:] }
        await CryptoDirectory.shared.ensureLoaded()
        let jobs: [[String]] = symbols.map { [$0, CryptoDirectory.shared.market(for: $0)] }
        return RustData.quotes((try? await RustData.call("cryptoQuotes", ["symbols": jobs]))?["quotes"])
    }

    /// Funding and open interest of a perpetual (Hyperliquid: hourly funding; OKX: 8-hour).
    func perpStats(_ p: CryptoPair) async -> [String: Any]? {
        guard p.perp else { return nil }
        let a: [String: Any] = ["venue": p.venue.rawValue, "base": p.base, "quote": p.quote, "rest": p.rest, "perp": p.perp]
        guard let st = (try? await RustData.call("cryptoPerpStats", ["pair": a]))?["stats"] as? [String: Any] else { return nil }
        var out: [String: Any] = ["funding_rate": RustCore.num(st["funding_rate"]) ?? 0, "funding_period": (st["funding_period"] as? String) ?? "",
                                  "open_interest_usd": RustCore.num(st["open_interest_usd"]) ?? 0]
        if p.venue == .hyperliquid { out["mark"] = RustCore.num(st["mark"]) ?? 0 }
        return out
    }
}

/// Where each crypto chart's bars came from (exchanges and the seams between them), for describe_symbol.
final class CryptoSources: @unchecked Sendable {
    static let shared = CryptoSources()
    private let lock = NSLock()
    private var store: [String: [String: Any]] = [:]
    func info(_ symbol: String) -> [String: Any]? { lock.withLock { store[symbol.uppercased()] } }
    func record(_ symbol: String, sources: [String], seams: [[String: Any]], note: String? = nil) {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]
        var d: [String: Any] = ["sources": sources,
                                "seams": seams.map { m in m.mapValues { v -> Any in (v as? Date).map { f.string(from: $0) } ?? v } }]
        if let note { d["note"] = note }
        lock.withLock { store[symbol.uppercased()] = d }
    }
}

extension Calendar {
    static let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
}
