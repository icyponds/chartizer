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

/// Daily-cached list of what each venue lists. Read synchronously (Store, symbol routing), refreshed in the background.
final class CryptoDirectory: @unchecked Sendable {
    static let shared = CryptoDirectory()
    static let changed = Notification.Name("CryptoDirectoryChanged")

    /// venue → "BASE/QUOTE" → (rest id, ws id)
    private struct Snapshot: Codable { var fetched: Date; var markets: [String: [String: [String]]] }
    private var snap: Snapshot?
    private let lock = NSLock()
    private var refreshTask: Task<Void, Never>?

    private var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chartizer/crypto-markets.json")
    }

    private init() {
        if let d = try? Data(contentsOf: cacheURL), let s = try? JSONDecoder().decode(Snapshot.self, from: d) { snap = s }
        // A list from before Hyperliquid and perpetuals were added is refreshed at once.
        if snap == nil || Date().timeIntervalSince(snap!.fetched) > 86400 || snap?.markets[CryptoVenue.hyperliquid.rawValue] == nil
            || snap?.markets[CryptoVenue.hyperliquid.rawValue]?["XYZ100/USD.P"] == nil { startRefresh() }
    }

    var isLoaded: Bool { lock.withLock { snap != nil } }

    /// Waits for a market-list download in progress, if any (a symbol missing from an older cached list may be new).
    func awaitRefresh() async { await lock.withLock { refreshTask }?.value }

    /// Waits for the first download when there is no cached list yet.
    func ensureLoaded() async {
        if isLoaded { return }
        await lock.withLock { refreshTask }?.value
    }

    private func startRefresh() {
        lock.withLock {
            guard refreshTask == nil else { return }
            refreshTask = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                async let cb = Self.fetchCoinbase(), kr = Self.fetchKraken(), bn = Self.fetchBinance(), ok = Self.fetchOKX()
                async let hl = Self.fetchHyperliquid()
                let (a, b, c, d, e) = await (cb, kr, bn, ok, hl)
                var m: [String: [String: [String]]] = [:]
                let old = self.lock.withLock { self.snap?.markets } ?? [:]
                // Keep yesterday's list for a venue whose download failed.
                m[CryptoVenue.coinbase.rawValue] = a.isEmpty ? old[CryptoVenue.coinbase.rawValue] : a
                m[CryptoVenue.kraken.rawValue] = b.isEmpty ? old[CryptoVenue.kraken.rawValue] : b
                m[CryptoVenue.binance.rawValue] = c.isEmpty ? old[CryptoVenue.binance.rawValue] : c
                m[CryptoVenue.okx.rawValue] = d.isEmpty ? old[CryptoVenue.okx.rawValue] : d
                m[CryptoVenue.hyperliquid.rawValue] = e.isEmpty ? old[CryptoVenue.hyperliquid.rawValue] : e
                if m.values.allSatisfy({ $0.isEmpty }) { self.lock.withLock { self.refreshTask = nil }; return }
                let s = Snapshot(fetched: Date(), markets: m)
                self.lock.withLock { self.snap = s; self.refreshTask = nil }
                try? FileManager.default.createDirectory(at: self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let d = try? JSONEncoder().encode(s) { try? d.write(to: self.cacheURL, options: .atomic) }
                await MainActor.run { NotificationCenter.default.post(name: Self.changed, object: nil) }
            }
        }
    }

    private func market(_ v: CryptoVenue, _ base: String, _ quote: String, perp: Bool = false) -> CryptoPair? {
        guard let ids = lock.withLock({ snap?.markets[v.rawValue]?["\(base)/\(quote)\(perp ? ".P" : "")"] }), ids.count == 2 else { return nil }
        return CryptoPair(venue: v, base: base, quote: quote, rest: ids[0], ws: ids[1], perp: perp)
    }

    // MARK: Feed choice per symbol (prefs.json "crypto.feeds", synced)

    /// The market picked for a symbol in the Feed menu, if any (otherwise the default: its exchange, stitched).
    func feed(for raw: String) -> String? { (LocalPrefs.shared.object(forKey: "crypto.feeds") as? [String: String])?[raw.uppercased()] }

    func setFeed(_ feed: String?, for raw: String) {
        var m = (LocalPrefs.shared.object(forKey: "crypto.feeds") as? [String: String]) ?? [:]
        m[raw.uppercased()] = feed?.uppercased()
        LocalPrefs.shared.set(m.isEmpty ? nil : m, forKey: "crypto.feeds")
    }

    /// Every market for this coin on each exchange, read from the exchanges' own market lists: spot in every quote
    /// currency (USD, USDC, USDT, EUR, BTC…) and perpetuals. Per exchange: dollar quotes first, then the rest.
    func feeds(for raw: String) -> [CryptoPair] {
        guard let (_, base, _) = SymbolMap.cryptoParts(raw), isLoaded else { return [] }
        let all = lock.withLock { snap?.markets } ?? [:]
        let rank = ["USD": 0, "USDC": 1, "USDT": 2, "USDH": 3, "USDE": 4, "EUR": 5, "BTC": 6, "ETH": 7]
        var out: [CryptoPair] = []
        for v in CryptoVenue.allCases {
            var spot: [CryptoPair] = [], perps: [CryptoPair] = []
            for (k, ids) in all[v.rawValue] ?? [:] where ids.count == 2 && k.hasPrefix("\(base)/") {
                let perp = k.hasSuffix(".P")
                let q = String(k.dropFirst(base.count + 1).dropLast(perp ? 2 : 0))
                // Quotes a symbol can name (KRAKEN:BTCEUR, BINANCE:ETHBTC); others (USDH, USDE…) can't be picked.
                guard SymbolMap.cryptoQuotes.contains(q) else { continue }
                let p = CryptoPair(venue: v, base: base, quote: q, rest: ids[0], ws: ids[1], perp: perp)
                if perp { perps.append(p) } else { spot.append(p) }
            }
            let order: (CryptoPair, CryptoPair) -> Bool = { (rank[$0.quote] ?? 99, $0.quote) < (rank[$1.quote] ?? 99, $1.quote) }
            out += spot.sorted(by: order) + perps.sorted(by: order)
        }
        return out
    }

    private func venueKnown(_ v: CryptoVenue) -> Bool { lock.withLock { !(snap?.markets[v.rawValue]?.isEmpty ?? true) } }

    /// Where to get this symbol: "COINBASE:BTCUSD", "KRAKEN:KASUSD", "BINANCE:TRXUSDT", "BTC-USD", "CRYPTO:HYPEUSD".
    func resolve(_ raw: String) -> CryptoPair? { resolve(raw, override: true) }

    /// For live prices (websocket, polling): also an index name whose feed is a perpetual (NAS100 on Hyperliquid).
    func resolveLive(_ raw: String) -> CryptoPair? {
        if let e = IndexCFD.effective(raw) { return SymbolMap.cryptoProduct(e) != nil ? resolve(e) : nil }
        return resolve(raw)
    }

    func resolve(_ raw0: String, override: Bool) -> CryptoPair? {
        let raw = override ? (feed(for: raw0) ?? raw0) : raw0
        guard let (exch, base, quote) = SymbolMap.cryptoParts(raw) else { return nil }
        if SymbolMap.isPerp(raw) {
            guard isLoaded else { return nil }
            let venues: [CryptoVenue] = CryptoVenue(rawValue: exch).map { [$0] } ?? [.hyperliquid, .okx]
            for v in venues { for q in Array(NSOrderedSet(array: [quote, "USD", "USDT", "USDC"])) as! [String] {
                if let p = market(v, base, q, perp: true) { return p }
            } }
            return nil
        }
        let usdLike = ["USD", "USDT", "USDC"].contains(quote)
        func quotes(for v: CryptoVenue) -> [String] {
            guard usdLike else { return [quote] }
            return Array(NSOrderedSet(array: [quote, "USD", "USDT", "USDC"])) as! [String]
        }
        if !isLoaded {
            // Before the first market list arrives, behave like the original Coinbase-only app.
            return CryptoPair(venue: .coinbase, base: base, quote: usdLike ? "USD" : quote,
                              rest: "\(base)-\(usdLike ? "USD" : quote)", ws: "\(base)-\(usdLike ? "USD" : quote)")
        }
        if let v = CryptoVenue(rawValue: exch) {
            for q in quotes(for: v) { if let p = market(v, base, q) { return p } }
            if !venueKnown(v) { return nil }
        }
        // Auto: USD markets first, then USDT, in venue order.
        let order: [CryptoVenue] = [.coinbase, .kraken, .binance, .okx, .hyperliquid]
        let qs = usdLike ? ["USD", "USDT", "USDC"] : [quote]
        for q in qs { for v in order { if let p = market(v, base, q) { return p } } }
        return nil
    }

    /// Search: venues that list this coin, best first (one hit per venue, USD preferred over USDT).
    func search(_ query: String) -> [CryptoPair] {
        let b = query.uppercased().replacingOccurrences(of: "/", with: "")
        guard b.count >= 2, b.count <= 12, isLoaded else { return [] }
        var bases = [b]
        for q in ["USDT", "USDC", "USD"] where b.hasSuffix(q) && b.count > q.count { bases.insert(String(b.dropLast(q.count)), at: 0); break }
        var out: [CryptoPair] = []
        for base in bases {
            for v in CryptoVenue.allCases {
                for q in ["USD", "USDT", "USDC"] { if let p = market(v, base, q) { out.append(p); break } }
            }
            for v in [CryptoVenue.hyperliquid, .okx] {
                for q in ["USD", "USDT", "USDC"] { if let p = market(v, base, q, perp: true) { out.append(p); break } }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    // MARK: Market lists

    private static func get(_ url: String) async -> Any? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 30)
        req.setValue("Chartizer/0.1", forHTTPHeaderField: "User-Agent")
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    private static func fetchCoinbase() async -> [String: [String]] {
        var m: [String: [String]] = [:]
        for p in (await get("https://api.exchange.coinbase.com/products") as? [[String: Any]]) ?? [] {
            guard let id = p["id"] as? String, let b = p["base_currency"] as? String, let q = p["quote_currency"] as? String,
                  (p["status"] as? String) == "online", (p["trading_disabled"] as? Bool) != true else { continue }
            m["\(b)/\(q)"] = [id, id]
        }
        return m
    }

    private static func fetchKraken() async -> [String: [String]] {
        var m: [String: [String]] = [:]
        let fix = ["XBT": "BTC", "XDG": "DOGE"]
        let res = ((await get("https://api.kraken.com/0/public/AssetPairs") as? [String: Any])?["result"] as? [String: Any]) ?? [:]
        for (key, any) in res {
            guard let p = any as? [String: Any], let wsname = p["wsname"] as? String, (p["status"] as? String ?? "online") == "online" else { continue }
            let parts = wsname.split(separator: "/").map { fix[String($0)] ?? String($0) }
            guard parts.count == 2 else { continue }
            m["\(parts[0])/\(parts[1])"] = [key, "\(parts[0])/\(parts[1])"]
        }
        return m
    }

    private static func fetchBinance() async -> [String: [String]] {
        var m: [String: [String]] = [:]
        let o = await get("https://data-api.binance.vision/api/v3/exchangeInfo?permissions=SPOT&symbolStatus=TRADING") as? [String: Any]
        for s in (o?["symbols"] as? [[String: Any]]) ?? [] {
            guard let id = s["symbol"] as? String, let b = s["baseAsset"] as? String, let q = s["quoteAsset"] as? String else { continue }
            m["\(b)/\(q)"] = [id, id.lowercased()]
        }
        return m
    }

    private static func fetchOKX() async -> [String: [String]] {
        var m: [String: [String]] = [:]
        let o = await get("https://www.okx.com/api/v5/public/instruments?instType=SPOT") as? [String: Any]
        for s in (o?["data"] as? [[String: Any]]) ?? [] {
            guard let id = s["instId"] as? String, let b = s["baseCcy"] as? String, let q = s["quoteCcy"] as? String,
                  (s["state"] as? String) == "live" else { continue }
            m["\(b)/\(q)"] = [id, id]
        }
        // Perpetual swaps, linear (USDT- or USDC-settled): BTC-USDT-SWAP.
        let w = await get("https://www.okx.com/api/v5/public/instruments?instType=SWAP") as? [String: Any]
        for s in (w?["data"] as? [[String: Any]]) ?? [] {
            guard let id = s["instId"] as? String, (s["state"] as? String) == "live", (s["ctType"] as? String) == "linear",
                  let fam = s["instFamily"] as? String else { continue }
            let p = fam.split(separator: "-").map(String.init)
            guard p.count == 2 else { continue }
            m["\(p[0])/\(p[1]).P"] = [id, id]
        }
        return m
    }

    /// Hyperliquid: spot pairs ("@107" is HYPE/USDC; wrapped coins such as UBTC count as BTC) and perpetuals
    /// (USDC-margined, shown as USD).
    private static func fetchHyperliquid() async -> [String: [String]] {
        var m: [String: [String]] = [:]
        if let o = await hlPost(["type": "spotMeta"]) as? [String: Any], let tokens = o["tokens"] as? [[String: Any]],
           let uni = o["universe"] as? [[String: Any]] {
            var names: [Int: String] = [:]
            for t in tokens { if let i = t["index"] as? Int, let n = t["name"] as? String { names[i] = n } }
            let unwrap = ["UBTC": "BTC", "UETH": "ETH", "USOL": "SOL", "UFART": "FARTCOIN", "UPUMP": "PUMP", "USDT0": "USDT"]
            for u in uni {
                guard let name = u["name"] as? String, let tk = u["tokens"] as? [Int], tk.count == 2,
                      let b0 = names[tk[0]], let q0 = names[tk[1]] else { continue }
                let b = unwrap[b0] ?? b0, q = unwrap[q0] ?? q0
                // Every quote currency; where a wrapped and a native token give the same pair, the first (oldest) wins.
                guard m["\(b)/\(q)"] == nil else { continue }
                m["\(b)/\(q)"] = [name, name]
            }
        }
        if let o = await hlPost(["type": "meta"]) as? [String: Any], let uni = o["universe"] as? [[String: Any]] {
            for u in uni where (u["isDelisted"] as? Bool) != true {
                guard let n = u["name"] as? String else { continue }
                m["\(n)/USD.P"] = [n, n]
            }
        }
        // Stock-index perpetuals from HIP-3 deployers (IndexCFD's sources), only these: listing every builder market
        // would put TSLA, NVDA … perps in crypto search.
        for (coin, base) in IndexCFD.hip3Perps { m["\(base)/USD.P"] = [coin, coin] }
        return m
    }

    static func hlPost(_ body: [String: Any]) async -> Any? {
        var req = URLRequest(url: URL(string: "https://api.hyperliquid.xyz/info")!, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
}

// MARK: - REST: bars and quotes per venue

struct MultiCryptoProvider: DataProvider {
    private let coinbase = CoinbaseProvider()
    private static let utc = TimeZone(identifier: "UTC")!

    private func pair(_ s: String) async -> CryptoPair? {
        await CryptoDirectory.shared.ensureLoaded()
        if let p = CryptoDirectory.shared.resolve(s) { return p }
        await CryptoDirectory.shared.awaitRefresh()
        return CryptoDirectory.shared.resolve(s)
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        guard let p = await pair(symbol) else {
            throw DataError.badResponse("\(SymbolMap.display(symbol)) isn't listed on Coinbase, Kraken, Binance, OKX or Hyperliquid")
        }
        let main = try await marketBars(p, interval)
        // The default feed of a spot symbol, on daily and longer charts: older history from the exchange that has the
        // most, joined where the two agree.
        guard !interval.isIntraday, !p.perp, CryptoDirectory.shared.feed(for: symbol) == nil, let first = main.first else {
            CryptoSources.shared.record(symbol, sources: [p.label], seams: [])
            return main
        }
        // Only dollar markets join (a EUR or BTC price isn't the same series).
        let others = CryptoDirectory.shared.feeds(for: symbol).filter {
            !$0.perp && $0 != p && $0.venue != p.venue && ["USD", "USDC", "USDT"].contains($0.quote)
        }
        var best: (CryptoPair, [Bar])?
        await withTaskGroup(of: (CryptoPair, [Bar]?).self) { g in
            for o in others { g.addTask { (o, try? await self.marketBars(o, .d1)) } }
            for await (o, bars) in g {
                guard let bars, let f = bars.first, f.time < first.time.addingTimeInterval(-86400 * 7) else { continue }
                if best == nil || f.time < best!.1.first!.time { best = (o, bars) }
            }
        }
        guard let (o, older) = best else {
            CryptoSources.shared.record(symbol, sources: [p.label], seams: [])
            return main
        }
        // The seam: the other exchange's close on the main feed's first day must be within 1%.
        let day = Calendar.utc.startOfDay(for: first.time)
        guard let twin = older.last(where: { Calendar.utc.startOfDay(for: $0.time) <= day }), twin.close > 0,
              abs(twin.close / first.close - 1) < 0.01 || abs(twin.close / first.open - 1) < 0.01 else {
            CryptoSources.shared.record(symbol, sources: [p.label], seams: [], note: "\(o.label) has older bars but differs by more than 1% where they meet")
            return main
        }
        let prefix = resample(older.filter { $0.time < day }, to: interval, timeZone: Self.utc).filter { $0.time < first.time }
        CryptoSources.shared.record(symbol, sources: [o.label, p.label],
                                    seams: [["at": day, "from": o.label, "to": p.label, "gap_pct": (twin.close / first.close - 1) * 100]])
        return prefix + main
    }

    /// One market's bars, any interval.
    func marketBars(_ p: CryptoPair, _ interval: Interval) async throws -> [Bar] {
        let raw: [Bar]
        switch p.venue {
        case .coinbase: return try await coinbase.bars(product: p.rest, interval: interval)
        case .kraken: raw = try await krakenBars(p, interval)
        case .binance: raw = try await binanceBars(p, interval)
        case .okx: raw = try await okxBars(p, interval)
        case .hyperliquid: raw = try await hyperliquidBars(p, interval)
        }
        return resample(raw, to: interval, timeZone: Self.utc)
    }

    /// Hyperliquid keeps the latest 5000 candles per interval.
    private func hyperliquidBars(_ p: CryptoPair, _ interval: Interval) async throws -> [Bar] {
        let m = interval.isIntraday ? interval.base(from: [1, 5, 15, 60, 240]) : 1440
        let name = [1: "1m", 5: "5m", 15: "15m", 60: "1h", 240: "4h", 1440: "1d"][m] ?? "1d"
        let end = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
        let start = end - Int64(m) * 60_000 * 5000
        guard let a = await CryptoDirectory.hlPost(["type": "candleSnapshot",
                                                    "req": ["coin": p.rest, "interval": name, "startTime": start, "endTime": end]]) as? [[String: Any]] else {
            throw DataError.badResponse("No data from Hyperliquid for \(p.label)")
        }
        return a.compactMap { k in
            guard let t = num(k["t"]), let o = num(k["o"]), let h = num(k["h"]), let l = num(k["l"]), let c = num(k["c"]) else { return nil }
            return Bar(time: Date(timeIntervalSince1970: t / 1000), open: o, high: h, low: l, close: c, volume: num(k["v"]) ?? 0)
        }
    }

    func quotes(symbols: [String]) async throws -> [String: Quote] {
        var byVenue: [CryptoVenue: [(String, CryptoPair)]] = [:]
        for s in symbols { if let p = await pair(s) { byVenue[p.venue, default: []].append((s, p)) } }
        var out: [String: Quote] = [:]
        if let cb = byVenue[.coinbase] {
            let q = (try? await coinbase.quotes(products: cb.map { ($0.0, $0.1.rest) })) ?? [:]
            out.merge(q) { a, _ in a }
        }
        await withTaskGroup(of: (String, Quote?).self) { g in
            let venues: [CryptoVenue] = [.kraken, .binance, .okx, .hyperliquid]
            let pairs = venues.flatMap { byVenue[$0] ?? [] }
            for (s, p) in pairs {
                g.addTask { (s, await quote(p)) }
            }
            for await (s, q) in g { if let q { out[s] = q } }
        }
        return out
    }

    /// Last price and the 00:00 UTC open (the usual daily change for crypto).
    private func quote(_ p: CryptoPair) async -> Quote? {
        switch p.venue {
        case .coinbase: return nil
        case .kraken:
            guard let r = (try? await json("https://api.kraken.com/0/public/Ticker?pair=\(p.rest)") as? [String: Any])?["result"] as? [String: Any],
                  let t = r.values.first as? [String: Any], let last = num((t["c"] as? [Any])?.first) else { return nil }
            return Quote(price: last, previousClose: num(t["o"]) ?? last)
        case .binance:
            guard let a = try? await json("https://data-api.binance.vision/api/v3/klines?symbol=\(p.rest)&interval=1d&limit=1") as? [[Any]],
                  let k = a.last, k.count > 4, let o = num(k[1]), let c = num(k[4]) else { return nil }
            return Quote(price: c, previousClose: o)
        case .okx:
            guard let d = ((try? await json("https://www.okx.com/api/v5/market/ticker?instId=\(p.rest)") as? [String: Any])?["data"] as? [[String: Any]])?.first,
                  let last = num(d["last"]) else { return nil }
            return Quote(price: last, previousClose: num(d["sodUtc0"]) ?? last)
        case .hyperliquid:
            // Hyperliquid's daily change is over the last 24 hours.
            guard let c = await HyperliquidContexts.shared.context(p), let last = num(c["midPx"]) ?? num(c["markPx"]) else { return nil }
            return Quote(price: last, previousClose: num(c["prevDayPx"]) ?? last)
        }
    }

    /// Funding and open interest of a perpetual (Hyperliquid: hourly funding; OKX: 8-hour).
    func perpStats(_ p: CryptoPair) async -> [String: Any]? {
        guard p.perp else { return nil }
        switch p.venue {
        case .hyperliquid:
            guard let c = await HyperliquidContexts.shared.context(p) else { return nil }
            let oi = (num(c["openInterest"]) ?? 0) * (num(c["markPx"]) ?? 0)
            return ["funding_rate": num(c["funding"]) ?? 0, "funding_period": "1h", "open_interest_usd": oi, "mark": num(c["markPx"]) ?? 0]
        case .okx:
            let f = ((try? await json("https://www.okx.com/api/v5/public/funding-rate?instId=\(p.rest)") as? [String: Any])?["data"] as? [[String: Any]])?.first
            let o = ((try? await json("https://www.okx.com/api/v5/public/open-interest?instId=\(p.rest)") as? [String: Any])?["data"] as? [[String: Any]])?.first
            return ["funding_rate": num(f?["fundingRate"]) ?? 0, "funding_period": "8h", "open_interest_usd": num(o?["oiUsd"]) ?? 0]
        default: return nil
        }
    }

    private func json(_ url: String) async throws -> Any {
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
        req.setValue("Chartizer/0.1", forHTTPHeaderField: "User-Agent")
        let (d, r) = try await URLSession.shared.data(for: req)
        if let h = r as? HTTPURLResponse, h.statusCode != 200 { throw DataError.badResponse("HTTP \(h.statusCode) from \(req.url?.host ?? "")") }
        return try JSONSerialization.jsonObject(with: d)
    }

    private func num(_ a: Any?) -> Double? {
        if let d = a as? Double { return d }
        if let n = a as? NSNumber { return n.doubleValue }
        if let s = a as? String { return Double(s) }
        return nil
    }

    /// Kraken keeps the latest 720 candles per interval.
    private func krakenBars(_ p: CryptoPair, _ interval: Interval) async throws -> [Bar] {
        let m = interval.isIntraday ? interval.base(from: [1, 5, 15, 30, 60, 240]) : 1440
        guard let r = (try await json("https://api.kraken.com/0/public/OHLC?pair=\(p.rest)&interval=\(m)") as? [String: Any])?["result"] as? [String: Any],
              let rows = r.first(where: { $0.key != "last" })?.value as? [[Any]] else { return [] }
        return rows.compactMap { k in
            guard k.count >= 7, let t = num(k[0]), let o = num(k[1]), let h = num(k[2]), let l = num(k[3]), let c = num(k[4]) else { return nil }
            return Bar(time: Date(timeIntervalSince1970: t), open: o, high: h, low: l, close: c, volume: num(k[6]) ?? 0)
        }
    }

    private func binanceBars(_ p: CryptoPair, _ interval: Interval) async throws -> [Bar] {
        let m = interval.isIntraday ? interval.base(from: [1, 5, 15, 60, 240]) : 1440
        let name = [1: "1m", 5: "5m", 15: "15m", 60: "1h", 240: "4h", 1440: "1d"][m] ?? "1d"
        let pages = m == 1440 ? 4 : 2
        var end: Int64? = nil
        var out: [Bar] = []
        for _ in 0..<pages {
            var url = "https://data-api.binance.vision/api/v3/klines?symbol=\(p.rest)&interval=\(name)&limit=1000"
            if let end { url += "&endTime=\(end)" }
            guard let a = try await json(url) as? [[Any]], !a.isEmpty else { break }
            let page: [Bar] = a.compactMap { k in
                guard k.count >= 6, let t = num(k[0]), let o = num(k[1]), let h = num(k[2]), let l = num(k[3]), let c = num(k[4]) else { return nil }
                return Bar(time: Date(timeIntervalSince1970: t / 1000), open: o, high: h, low: l, close: c, volume: num(k[5]) ?? 0)
            }
            out = page + out
            guard a.count == 1000, let first = page.first else { break }
            end = Int64(first.time.timeIntervalSince1970 * 1000) - 1
        }
        return out
    }

    private func okxBars(_ p: CryptoPair, _ interval: Interval) async throws -> [Bar] {
        let m = interval.isIntraday ? interval.base(from: [1, 5, 15, 60, 240]) : 1440
        let name = [1: "1m", 5: "5m", 15: "15m", 60: "1H", 240: "4H", 1440: "1Dutc"][m] ?? "1Dutc"
        var after: String? = nil
        var out: [Bar] = []
        for _ in 0..<(m == 1440 ? 12 : 10) {        // 100 candles per page, newest first
            var url = "https://www.okx.com/api/v5/market/history-candles?instId=\(p.rest)&bar=\(name)&limit=100"
            if let after { url += "&after=\(after)" }
            guard let rows = (try await json(url) as? [String: Any])?["data"] as? [[Any]], !rows.isEmpty else { break }
            let page: [Bar] = rows.compactMap { k in
                guard k.count >= 6, let t = num(k[0]), let o = num(k[1]), let h = num(k[2]), let l = num(k[3]), let c = num(k[4]) else { return nil }
                return Bar(time: Date(timeIntervalSince1970: t / 1000), open: o, high: h, low: l, close: c, volume: num(k[5]) ?? 0)
            }.reversed()
            out = page + out
            guard rows.count == 100, let last = rows.last?.first as? String else { break }
            after = last
        }
        return out
    }
}

/// Hyperliquid's market contexts (price, 24h-ago price, funding, open interest), one request for every market,
/// kept for 5 seconds.
actor HyperliquidContexts {
    static let shared = HyperliquidContexts()
    private var perp: (Date, [String: [String: Any]])?
    private var spot: (Date, [String: [String: Any]])?

    func context(_ p: CryptoPair) async -> [String: Any]? {
        if p.perp {
            if perp == nil || Date().timeIntervalSince(perp!.0) > 5 {
                var all = await load("metaAndAssetCtxs", key: "universe")
                for dex in Set(IndexCFD.hip3Perps.map { String($0.0.split(separator: ":")[0]) }) {
                    all.merge(await load("metaAndAssetCtxs", key: "universe", dex: dex)) { a, _ in a }
                }
                perp = (Date(), all)
            }
            return perp?.1[p.rest]
        }
        if spot == nil || Date().timeIntervalSince(spot!.0) > 5 { spot = (Date(), await load("spotMetaAndAssetCtxs", key: "universe")) }
        return spot?.1[p.rest]
    }

    private func load(_ type: String, key: String, dex: String? = nil) async -> [String: [String: Any]] {
        var body: [String: Any] = ["type": type]
        if let dex { body["dex"] = dex }
        guard let a = await CryptoDirectory.hlPost(body) as? [Any], a.count == 2,
              let uni = (a[0] as? [String: Any])?[key] as? [[String: Any]], let ctx = a[1] as? [[String: Any]] else { return [:] }
        var out: [String: [String: Any]] = [:]
        // Spot contexts are a longer list than the spot universe, in another order, and name their market ("coin":
        // "@107"): match on that. Pairing them by position gave HYPE/USDT the price of USDT0/USDC (1.00).
        // Perp contexts carry no name and follow the universe's order.
        if ctx.first?["coin"] != nil {
            for c in ctx { if let n = c["coin"] as? String { out[n] = c } }
        } else {
            for (u, c) in zip(uni, ctx) { if let n = u["name"] as? String { out[n] = c } }
        }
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
