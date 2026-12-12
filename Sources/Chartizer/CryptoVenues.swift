import Foundation

// Crypto from several exchanges' free public market data (no keys):
// Coinbase → Kraken → Binance (public data mirror) → OKX. A symbol with an exchange prefix (KRAKEN:KASUSD) goes to that
// exchange when it lists the pair; otherwise the first exchange that has it wins, USD first, else USDT.
// (Bybit's API blocks US connections, so it isn't used.)

enum CryptoVenue: String, CaseIterable, Codable, Sendable {
    case coinbase = "COINBASE", kraken = "KRAKEN", binance = "BINANCE", okx = "OKX"
    var title: String { switch self { case .coinbase: "Coinbase"; case .kraken: "Kraken"; case .binance: "Binance"; case .okx: "OKX" } }
}

/// A resolved market: venue + base/quote, plus that venue's own ids.
struct CryptoPair: Hashable, Sendable {
    let venue: CryptoVenue
    let base: String
    let quote: String
    let rest: String        // id for REST calls: BTC-USD, XXBTZUSD, BTCUSDT, BTC-USDT
    let ws: String          // id on the venue's websocket: BTC-USD, BTC/USD, btcusdt, BTC-USDT
    var key: String { "\(venue.rawValue):\(ws)" }
    var label: String { "\(venue.title) \(base)/\(quote)" }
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
        if snap == nil || Date().timeIntervalSince(snap!.fetched) > 86400 { startRefresh() }
    }

    var isLoaded: Bool { lock.withLock { snap != nil } }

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
                let (a, b, c, d) = await (cb, kr, bn, ok)
                var m: [String: [String: [String]]] = [:]
                let old = self.lock.withLock { self.snap?.markets } ?? [:]
                // Keep yesterday's list for a venue whose download failed.
                m[CryptoVenue.coinbase.rawValue] = a.isEmpty ? old[CryptoVenue.coinbase.rawValue] : a
                m[CryptoVenue.kraken.rawValue] = b.isEmpty ? old[CryptoVenue.kraken.rawValue] : b
                m[CryptoVenue.binance.rawValue] = c.isEmpty ? old[CryptoVenue.binance.rawValue] : c
                m[CryptoVenue.okx.rawValue] = d.isEmpty ? old[CryptoVenue.okx.rawValue] : d
                if m.values.allSatisfy({ $0.isEmpty }) { self.lock.withLock { self.refreshTask = nil }; return }
                let s = Snapshot(fetched: Date(), markets: m)
                self.lock.withLock { self.snap = s; self.refreshTask = nil }
                try? FileManager.default.createDirectory(at: self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let d = try? JSONEncoder().encode(s) { try? d.write(to: self.cacheURL, options: .atomic) }
                await MainActor.run { NotificationCenter.default.post(name: Self.changed, object: nil) }
            }
        }
    }

    private func market(_ v: CryptoVenue, _ base: String, _ quote: String) -> CryptoPair? {
        guard let ids = lock.withLock({ snap?.markets[v.rawValue]?["\(base)/\(quote)"] }), ids.count == 2 else { return nil }
        return CryptoPair(venue: v, base: base, quote: quote, rest: ids[0], ws: ids[1])
    }

    private func venueKnown(_ v: CryptoVenue) -> Bool { lock.withLock { !(snap?.markets[v.rawValue]?.isEmpty ?? true) } }

    /// Where to get this symbol: "COINBASE:BTCUSD", "KRAKEN:KASUSD", "BINANCE:TRXUSDT", "BTC-USD", "CRYPTO:HYPEUSD".
    func resolve(_ raw: String) -> CryptoPair? {
        guard let (exch, base, quote) = SymbolMap.cryptoParts(raw) else { return nil }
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
        let order: [CryptoVenue] = [.coinbase, .kraken, .binance, .okx]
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
            for v in [CryptoVenue.coinbase, .kraken, .binance, .okx] {
                for q in ["USD", "USDT", "USDC"] { if let p = market(v, base, q) { out.append(p); break } }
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
        return m
    }
}

// MARK: - REST: bars and quotes per venue

struct MultiCryptoProvider: DataProvider {
    private let coinbase = CoinbaseProvider()
    private static let utc = TimeZone(identifier: "UTC")!

    private func pair(_ s: String) async -> CryptoPair? {
        await CryptoDirectory.shared.ensureLoaded()
        return CryptoDirectory.shared.resolve(s)
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        guard let p = await pair(symbol) else {
            throw DataError.badResponse("\(SymbolMap.display(symbol)) isn't listed on Coinbase, Kraken, Binance or OKX")
        }
        let raw: [Bar]
        switch p.venue {
        case .coinbase: return try await coinbase.bars(product: p.rest, interval: interval)
        case .kraken: raw = try await krakenBars(p, interval)
        case .binance: raw = try await binanceBars(p, interval)
        case .okx: raw = try await okxBars(p, interval)
        }
        return resample(raw, to: interval, timeZone: Self.utc)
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
            for (s, p) in (byVenue[.kraken] ?? []) + (byVenue[.binance] ?? []) + (byVenue[.okx] ?? []) {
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
