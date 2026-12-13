import Foundation

// Crypto market-cap series: TOTAL, TOTAL2, TOTAL3, OTHERS, dominance (BTC.D, ETH.D, USDT.D, USDC.D, OTHERS.D)
// and single-coin market caps (CRYPTOCAP:BTC, ETH, USDT, USDC).
// Sources, all free and keyless:
//   CoinMarketCap web data: total market cap with BTC/ETH dominance, daily since April 2013, hourly for 90 days,
//                           5-minute for the last week, and the latest value.
//   DefiLlama stablecoins:  USDT and USDC circulating supply (= market cap), daily since 2017.
//   CoinGecko:              top coins by market cap (for OTHERS and live USDT/USDC).
// Responses are cached on disk; each endpoint is asked at most about once a minute.

enum CapSeries: String, CaseIterable {
    case total = "TOTAL", total2 = "TOTAL2", total3 = "TOTAL3", others = "OTHERS"
    case btcD = "BTC.D", ethD = "ETH.D", usdtD = "USDT.D", usdcD = "USDC.D", othersD = "OTHERS.D"
    case btc = "BTC", eth = "ETH", usdt = "USDT", usdc = "USDC"

    var isDominance: Bool { rawValue.hasSuffix(".D") }
    var name: String {
        switch self {
        case .total: "Crypto total market cap"; case .total2: "Crypto market cap excluding BTC"
        case .total3: "Crypto market cap excluding BTC and ETH"; case .others: "Crypto market cap excluding the top 10"
        case .btcD: "Bitcoin dominance, %"; case .ethD: "Ether dominance, %"; case .usdtD: "Tether dominance, %"
        case .usdcD: "USD Coin dominance, %"; case .othersD: "Dominance of coins outside the top 10, %"
        case .btc: "Bitcoin market cap"; case .eth: "Ether market cap"; case .usdt: "Tether market cap"; case .usdc: "USD Coin market cap"
        }
    }

    /// "CRYPTOCAP:TOTAL", "CRYPTOCAP:BTC.D", or the bare dominance / TOTAL names.
    static func of(_ raw: String) -> CapSeries? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.optString("cap", raw) { return r.flatMap(CapSeries.init(rawValue:)) }
        #endif
        let u = raw.uppercased().trimmingCharacters(in: .whitespaces)
        if u.hasPrefix("CRYPTOCAP:") { return CapSeries(rawValue: String(u.dropFirst(10))) }
        if let s = CapSeries(rawValue: u), s.isDominance || [.total, .total2, .total3].contains(s) { return s }
        return nil
    }
}

actor CryptoCapProvider {
    static let shared = CryptoCapProvider()

    /// One point of the global data: total market cap and BTC / ETH dominance (percent).
    struct G: Codable { var t: Double; var total: Double; var btcD: Double; var ethD: Double }
    struct P: Codable { var t: Double; var v: Double }

    private let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Chartizer/cryptocap")
    private var mem: [String: (Date, Data)] = [:]
    private var inflight: [String: Task<Data, Error>] = [:]

    // MARK: Fetching with disk cache

    /// Cached GET: memory, then disk if younger than `ttl`, else the network (falling back to stale disk on errors).
    private func get(_ key: String, _ url: URL, ttl: TimeInterval) async throws -> Data {
        if let (t, d) = mem[key], Date().timeIntervalSince(t) < ttl { return d }
        let file = dir.appendingPathComponent(key + ".json")
        if let a = try? FileManager.default.attributesOfItem(atPath: file.path), let m = a[.modificationDate] as? Date,
           Date().timeIntervalSince(m) < ttl, let d = try? Data(contentsOf: file) {
            mem[key] = (m, d); return d
        }
        if let t = inflight[key] { return try await t.value }
        let task = Task<Data, Error> {
            var r = URLRequest(url: url, timeoutInterval: 20)
            r.setValue("Mozilla/5.0 (Macintosh) Chartizer", forHTTPHeaderField: "User-Agent")
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            let (d, resp) = try await URLSession.shared.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw DataError.badResponse("HTTP error from \(url.host ?? "")") }
            return d
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        do {
            let d = try await task.value
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? d.write(to: file, options: .atomic)
            mem[key] = (Date(), d)
            return d
        } catch {
            if let d = try? Data(contentsOf: file) { return d }
            throw error
        }
    }

    private func json(_ d: Data) -> Any? { try? JSONSerialization.jsonObject(with: d) }
    private func n(_ a: Any?) -> Double? { (a as? NSNumber)?.doubleValue ?? (a as? String).flatMap(Double.init) }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    // MARK: CoinMarketCap global history

    private func cmc(_ interval: String, from: Double, to: Double, key: String, ttl: TimeInterval) async throws -> [G] {
        let url = URL(string: "https://api.coinmarketcap.com/data-api/v3/global-metrics/quotes/historical?format=chart&interval=\(interval)&timeStart=\(Int(from))&timeEnd=\(Int(to))")!
        let d = try await get(key, url, ttl: ttl)
        let quotes = ((json(d) as? [String: Any])?["data"] as? [String: Any])?["quotes"] as? [[String: Any]] ?? []
        return quotes.compactMap { q in
            guard let ts = q["timestamp"] as? String, let date = Self.iso.date(from: ts),
                  let usd = (q["quote"] as? [[String: Any]])?.first, let total = n(usd["totalMarketCap"]), total > 0,
                  let btcD = n(q["btcDominance"]), btcD > 0 else { return nil }    // a few samples lack the dominance
            return G(t: date.timeIntervalSince1970, total: total, btcD: btcD, ethD: n(q["ethDominance"]) ?? 0)
        }
    }

    /// Daily points since 2013 (the API returns at most 2,200 points per call, so it's fetched in chunks;
    /// finished chunks are kept for a week, the current one for 10 minutes).
    private func daily() async throws -> [G] {
        let start = 1_367_107_200.0, chunk = 2000.0 * 86400, now = Date().timeIntervalSince1970
        var out: [G] = []
        var a = start, k = 0
        while a < now {
            let b = min(a + chunk, now), last = b >= now
            let part = try await cmc("1d", from: a, to: last ? now : b, key: "cmc-1d-\(k)\(last ? "-live" : "")", ttl: last ? 600 : 7 * 86400)
            out += part
            a = b; k += 1
        }
        var seen = Set<Double>()
        return out.filter { seen.insert($0.t).inserted }.sorted { $0.t < $1.t }
    }

    /// Intraday samples at one resolution, over `days` back, in fixed chunks of at most 2,000 points (so cache keys
    /// stay stable: finished chunks are kept for a day, the current one for a minute).
    private func intraday(_ res: String, minutes: Double, days: Double) async throws -> [G] {
        let now = Date().timeIntervalSince1970, chunk = 2000 * minutes * 60
        var out: [G] = []
        var k = Int(((now - days * 86400) / chunk).rounded(.down))
        while Double(k) * chunk < now {
            let a = Double(k) * chunk, b = a + chunk, live = b >= now
            let part = try await cmc(res, from: a, to: live ? now : b, key: "cmc-\(res)-\(k)\(live ? "-live" : "")",
                                     ttl: live ? 60 : 86400)
            out += part
            k += 1
        }
        var seen = Set<Double>()
        return out.filter { seen.insert($0.t).inserted }.sorted { $0.t < $1.t }
    }

    private func latest() async throws -> (G, prevTotal: Double?, prevBtcD: Double?, prevEthD: Double?) {
        let d = try await get("cmc-latest", URL(string: "https://api.coinmarketcap.com/data-api/v3/global-metrics/quotes/latest")!, ttl: 60)
        guard let o = (json(d) as? [String: Any])?["data"] as? [String: Any],
              let q = (o["quotes"] as? [[String: Any]])?.first, let total = n(q["totalMarketCap"]) else {
            throw DataError.badResponse("No CoinMarketCap global data")
        }
        let t = (q["last_updated"] as? String).flatMap { Self.iso.date(from: $0) }?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        return (G(t: t, total: total, btcD: n(o["btcDominance"]) ?? 0, ethD: n(o["ethDominance"]) ?? 0),
                n(q["totalMarketCapYesterday"]), n(o["btcDominanceYesterday"]), n(o["ethDominanceYesterday"]))
    }

    // MARK: Stablecoins (DefiLlama) and top coins (CoinGecko)

    private func stable(_ s: CapSeries) async throws -> [P] {
        let id = s == .usdt ? 1 : 2
        let d = try await get("llama-\(id)", URL(string: "https://stablecoins.llama.fi/stablecoin/\(id)")!, ttl: 3600)
        let toks = (json(d) as? [String: Any])?["tokens"] as? [[String: Any]] ?? []
        let pts = toks.compactMap { t -> P? in
            guard let ts = n(t["date"]), let v = n((t["circulating"] as? [String: Any])?["peggedUSD"]), v > 0 else { return nil }
            return P(t: ts, v: v)
        }
        // DefiLlama's first weeks are placeholders (USDT shows ~$110K in early 2018): start where the supply is real.
        let peak = pts.map(\.v).max() ?? 0
        return Array(pts.drop { $0.v < peak * 0.001 })
    }

    /// Top coins by market cap from CoinGecko: [(symbol, market cap)], and CoinGecko's total.
    private func geckoTop() async throws -> (top: [(String, Double)], total: Double) {
        let m = try await get("cg-markets", URL(string: "https://api.coingecko.com/api/v3/coins/markets?vs_currency=usd&order=market_cap_desc&per_page=20&page=1")!, ttl: 60)
        let g = try await get("cg-global", URL(string: "https://api.coingecko.com/api/v3/global")!, ttl: 60)
        let rows = (json(m) as? [[String: Any]]) ?? []
        let top = rows.compactMap { r -> (String, Double)? in
            guard let s = r["symbol"] as? String, let c = n(r["market_cap"]) else { return nil }
            return (s.uppercased(), c)
        }
        let total = n((((json(g) as? [String: Any])?["data"] as? [String: Any])?["total_market_cap"] as? [String: Any])?["usd"]) ?? 0
        guard !top.isEmpty, total > 0 else { throw DataError.badResponse("No CoinGecko market data") }
        return (top, total)
    }

    /// OTHERS has no free history: every value seen is kept locally, so its chart grows from first use.
    private func othersHistory(adding v: Double?) -> [P] {
        let file = dir.appendingPathComponent("others-recorded.json")
        var pts = (try? JSONDecoder().decode([P].self, from: Data(contentsOf: file))) ?? []
        if let v {
            let now = Date().timeIntervalSince1970
            if (pts.last.map { now - $0.t > 240 } ?? true) {
                pts.append(P(t: now, v: v))
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? JSONEncoder().encode(pts).write(to: file, options: .atomic)
            }
        }
        return pts
    }

    private func othersNow() async throws -> (others: Double, total: Double) {
        let (top, total) = try await geckoTop()
        let others = total - top.prefix(10).reduce(0) { $0 + $1.1 }
        _ = othersHistory(adding: others)
        return (others, total)
    }

    // MARK: Series

    private func value(_ s: CapSeries, _ g: G) -> Double? {
        switch s {
        case .total: g.total
        case .total2: g.total * (1 - g.btcD / 100)
        case .total3: g.total * (1 - (g.btcD + g.ethD) / 100)
        case .btcD: g.btcD
        case .ethD: g.ethD
        case .btc: g.total * g.btcD / 100
        case .eth: g.total * g.ethD / 100
        default: nil
        }
    }

    /// Points (time, value) of a series at the resolution that suits `interval`.
    private func points(_ s: CapSeries, _ interval: Interval) async throws -> [P] {
        let m = interval.minutes
        switch s {
        case .total, .total2, .total3, .btcD, .ethD, .btc, .eth:
            // One resolution per timeframe, so there is no seam between sources: 5-minute samples (30 days) for
            // charts under 15 minutes, 15-minute (60 days) up to 45 minutes, hourly (1 year) for hours, daily since 2013.
            let g: [G]
            switch m {
            case nil: g = try await daily()
            case let m? where m < 15: g = try await intraday("5m", minutes: 5, days: 30)
            case let m? where m < 60: g = try await intraday("15m", minutes: 15, days: 60)
            default: g = try await intraday("1h", minutes: 60, days: 365)
            }
            var pts = g.compactMap { x in value(s, x).map { P(t: x.t, v: $0) } }
            if let l = try? await latest(), let v = value(s, l.0), l.0.t > (pts.last?.t ?? 0) { pts.append(P(t: l.0.t, v: v)) }
            return pts
        case .usdt, .usdc:
            var pts = try await stable(s)
            if let (top, _) = try? await geckoTop(), let live = top.first(where: { $0.0 == s.rawValue })?.1 {
                pts.append(P(t: Date().timeIntervalSince1970, v: live))
            }
            return pts
        case .usdtD, .usdcD:
            // Stablecoin supply (daily) over the total market cap of the same day.
            let st = try await stable(s == .usdtD ? .usdt : .usdc)
            let g = try await daily()
            var byDay: [Int: Double] = [:]
            for x in st { byDay[Int(x.t / 86400)] = x.v }
            var pts = g.compactMap { x in byDay[Int(x.t / 86400)].map { P(t: x.t, v: $0 / x.total * 100) } }
            if let (top, total) = try? await geckoTop(), let live = top.first(where: { $0.0 == (s == .usdtD ? "USDT" : "USDC") })?.1 {
                pts.append(P(t: Date().timeIntervalSince1970, v: live / total * 100))
            }
            return pts
        case .others, .othersD:
            let now = try? await othersNow()
            let hist = othersHistory(adding: nil)
            if s == .others { return hist }
            // Dominance needs the matching total; use CoinGecko's live total for the latest point only.
            guard let now else { return [] }
            return [P(t: Date().timeIntervalSince1970, v: now.others / now.total * 100)]
        }
    }

    func bars(_ s: CapSeries, interval: Interval) async throws -> [Bar] {
        let pts = try await points(s, interval)
        guard !pts.isEmpty else { throw DataError.badResponse("No data yet for \(s.rawValue)") }
        return resample(candlesFromSamples(pts.map { (Date(timeIntervalSince1970: $0.t), $0.v) }), to: interval,
                        timeZone: TimeZone(identifier: "UTC")!)
    }

    /// Latest value with the change over 24 hours.
    func quote(_ s: CapSeries) async throws -> Quote {
        switch s {
        case .total, .total2, .total3, .btcD, .ethD, .btc, .eth:
            let l = try await latest()
            guard let v = value(s, l.0) else { throw DataError.badResponse("") }
            let y = G(t: 0, total: l.prevTotal ?? l.0.total, btcD: l.prevBtcD ?? l.0.btcD, ethD: l.prevEthD ?? l.0.ethD)
            return Quote(price: v, previousClose: value(s, y) ?? v)
        default:
            let pts = try await points(s, .d1)
            guard let last = pts.last else { throw DataError.badResponse("") }
            let prev = pts.last { last.t - $0.t >= 86400 * 0.9 }?.v ?? pts.dropLast().last?.v ?? last.v
            return Quote(price: last.v, previousClose: prev)
        }
    }
}
