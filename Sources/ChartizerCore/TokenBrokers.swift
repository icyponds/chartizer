import Foundation

// Brokers that sign requests with a key the person pastes in (no browser sign-in): Tradier and Alpaca.
// Untested with a live account: written against each API's reference and recorded responses (BrokerTests).

private func nyDayFormatter() -> DateFormatter {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "America/New_York"); f.dateFormat = "yyyy-MM-dd"
    return f
}

// MARK: - Tradier

/// Tradier: a brokerage account's personal API token (Settings → API Access on tradier.com). Real-time quotes, daily and
/// intraday history, option chains with greeks (ORATS), symbol lookup.
struct TradierClient: BrokerAdapter {
    let broker = BrokerID.tradier
    let token: String
    let transport: any HTTPTransport
    private let base = "https://api.tradier.com/v1"

    init?(credentials: BrokerCredentials, transport: any HTTPTransport) {
        // Also picks up the token saved by earlier versions (Keychain item "tradier").
        guard let t = credentials["token"] ?? BrokerSecrets.store.read("tradier").flatMap({ $0.isEmpty ? nil : $0 }) else { return nil }
        token = t; self.transport = transport
    }

    private func get(_ path: String, _ q: [String: String]) async throws -> [String: Any] {
        var c = URLComponents(string: base + path)!
        c.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let o = try await transport.json(r) as? [String: Any] else { throw BrokerError.bad("Unexpected Tradier response") }
        return o
    }

    func quotes(_ symbols: [String]) async throws -> [String: Quote] {
        Self.parseQuotes(try await get("/markets/quotes", ["symbols": symbols.joined(separator: ",")]))
    }

    static func parseQuotes(_ o: [String: Any]) -> [String: Quote] {
        var out: [String: Quote] = [:]
        for q in brokerList((o["quotes"] as? [String: Any])?["quote"]) {
            guard let s = q["symbol"] as? String, let last = brokerNum(q["last"]) else { continue }
            out[s.uppercased()] = Quote(price: last, previousClose: brokerNum(q["prevclose"]) ?? last)
        }
        return out
    }

    func bars(_ symbol: String, interval: Interval) async throws -> [Bar] {
        let df = nyDayFormatter()
        if interval.isIntraday {
            let m = interval.base(from: [1, 5, 15])
            let start = Calendar.current.date(byAdding: .day, value: m == 1 ? -10 : -40, to: Date())!
            let o = try await get("/markets/timesales", ["symbol": symbol, "interval": "\(m)min", "start": df.string(from: start) + " 04:00",
                                                         "session_filter": "all"])
            let bars: [Bar] = brokerList((o["series"] as? [String: Any])?["data"]).compactMap { d in
                guard let t = brokerNum(d["timestamp"]), let op = brokerNum(d["open"]), let h = brokerNum(d["high"]),
                      let l = brokerNum(d["low"]), let c = brokerNum(d["close"]) else { return nil }
                return Bar(time: Date(timeIntervalSince1970: t), open: op, high: h, low: l, close: c, volume: brokerNum(d["volume"]) ?? 0)
            }
            return resample(bars, to: interval)
        }
        let start = Calendar.current.date(byAdding: .year, value: -30, to: Date())!
        let o = try await get("/markets/history", ["symbol": symbol, "interval": "daily", "start": df.string(from: start)])
        let bars: [Bar] = brokerList((o["history"] as? [String: Any])?["day"]).compactMap { d in
            guard let ds = d["date"] as? String, let t = df.date(from: ds), let op = brokerNum(d["open"]), let h = brokerNum(d["high"]),
                  let l = brokerNum(d["low"]), let c = brokerNum(d["close"]) else { return nil }
            return Bar(time: t, open: op, high: h, low: l, close: c, volume: brokerNum(d["volume"]) ?? 0)
        }
        return interval == .d1 ? bars : resample(bars, to: interval)
    }

    func optionChain(underlying: String, chartSymbol: String, expiry: Date?, rate: Double) async throws -> OptionChain {
        let df = nyDayFormatter()
        let e = try await get("/markets/options/expirations", ["symbol": underlying, "includeAllRoots": "true"])
        let days = ((e["expirations"] as? [String: Any])?["date"] as? [String]) ?? (((e["expirations"] as? [String: Any])?["date"] as? String).map { [$0] } ?? [])
        let expiries = days.compactMap { df.date(from: $0) }.map(OptionsProvider.closeOf(nyDay:)).sorted()
        guard let first = expiries.first(where: { $0 > Date() }) ?? expiries.first else { throw BrokerError.bad("Tradier lists no options for \(underlying)") }
        let target = expiry.flatMap { x in expiries.min { abs($0.timeIntervalSince(x)) < abs($1.timeIntervalSince(x)) } } ?? first
        let o = try await get("/markets/options/chains", ["symbol": underlying, "expiration": df.string(from: target), "greeks": "true"])
        let spot = try await quotes([underlying])[underlying.uppercased()]?.price ?? 0
        return Self.parseChain(o, chartSymbol: chartSymbol, expiries: expiries, expiry: target, spot: spot, rate: rate)
    }

    static func parseChain(_ o: [String: Any], chartSymbol: String, expiries: [Date], expiry: Date, spot: Double, rate: Double) -> OptionChain {
        var calls: [OptionContract] = [], puts: [OptionContract] = []
        for d in brokerList((o["options"] as? [String: Any])?["option"]) {
            guard let id = d["symbol"] as? String, let k = brokerNum(d["strike"]), let t = d["option_type"] as? String else { continue }
            let g = d["greeks"] as? [String: Any]
            let c = OptionContract(id: id, right: t == "call" ? .call : .put, strike: k, expiry: expiry, bid: brokerNum(d["bid"]),
                                   ask: brokerNum(d["ask"]), last: brokerNum(d["last"]), change: brokerNum(d["change"]),
                                   volume: brokerNum(d["volume"]).map { Int($0) }, openInterest: brokerNum(d["open_interest"]).map { Int($0) },
                                   sourceIV: brokerNum(g?["mid_iv"]) ?? brokerNum(g?["smv_vol"]))
            if c.right == .call { calls.append(c) } else { puts.append(c) }
        }
        return OptionChain(symbol: chartSymbol, underlying: spot, expiries: expiries, expiry: expiry,
                           calls: calls.sorted { $0.strike < $1.strike }, puts: puts.sorted { $0.strike < $1.strike },
                           source: "Tradier (real-time)", asOf: Date(), rate: rate, yield: 0, model: .bsm, multiplier: 100)
    }

    func search(_ query: String) async throws -> [SearchHit] {
        let o = try await get("/markets/lookup", ["q": query])
        return brokerList((o["securities"] as? [String: Any])?["security"]).compactMap { d in
            guard let s = d["symbol"] as? String else { return nil }
            return SearchHit(symbol: s, name: (d["description"] as? String) ?? "", exchange: (d["exchange"] as? String) ?? "Tradier",
                             kind: (d["type"] as? String) ?? "")
        }
    }
}

// MARK: - Alpaca

/// Alpaca market data: an API key id and secret (free account, no funding needed). The free plan's live data is IEX
/// only, labelled as such; a paid plan's SIP feed is used when the person says they have it.
struct AlpacaClient: BrokerAdapter {
    let broker = BrokerID.alpaca
    let keyID: String, secret: String
    let feed: String
    let transport: any HTTPTransport
    private let base = "https://data.alpaca.markets"

    init?(credentials: BrokerCredentials, transport: any HTTPTransport) {
        guard let k = credentials["keyID"], let s = credentials["secret"] else { return nil }
        keyID = k; secret = s; feed = credentials["feed"] == "sip" ? "sip" : "iex"; self.transport = transport
    }

    private func get(_ path: String, _ q: [String: String]) async throws -> [String: Any] {
        var c = URLComponents(string: base + path)!
        c.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var r = URLRequest(url: c.url!)
        r.setValue(keyID, forHTTPHeaderField: "APCA-API-KEY-ID")
        r.setValue(secret, forHTTPHeaderField: "APCA-API-SECRET-KEY")
        guard let o = try await transport.json(r) as? [String: Any] else { throw BrokerError.bad("Unexpected Alpaca response") }
        return o
    }

    func quotes(_ symbols: [String]) async throws -> [String: Quote] {
        Self.parseSnapshots(try await get("/v2/stocks/snapshots", ["symbols": symbols.joined(separator: ","), "feed": feed]))
    }

    /// {SYM: {latestTrade: {p}, dailyBar: {c}, prevDailyBar: {c}}}.
    static func parseSnapshots(_ o: [String: Any]) -> [String: Quote] {
        var out: [String: Quote] = [:]
        for (s, v) in o {
            guard let d = v as? [String: Any] else { continue }
            guard let last = brokerNum((d["latestTrade"] as? [String: Any])?["p"]) ?? brokerNum((d["dailyBar"] as? [String: Any])?["c"]) else { continue }
            out[s.uppercased()] = Quote(price: last, previousClose: brokerNum((d["prevDailyBar"] as? [String: Any])?["c"]) ?? last)
        }
        return out
    }

    func bars(_ symbol: String, interval: Interval) async throws -> [Bar] {
        let tf: String, years: Double
        if let m = interval.minutes, m < 60 { let b = interval.base(from: [1, 5, 15, 30]); tf = "\(b)Min"; years = b == 1 ? 0.04 : 0.3 }
        else if interval.isIntraday { tf = "1Hour"; years = 2 }
        else { tf = "1Day"; years = 30 }
        let start = Date().addingTimeInterval(-years * 365 * 86400)
        var q = ["timeframe": tf, "start": ISO8601DateFormatter().string(from: start), "limit": "10000", "adjustment": "all", "feed": feed]
        var out: [Bar] = []
        for _ in 0..<20 {
            let o = try await get("/v2/stocks/\(symbol)/bars", q)
            out += Self.parseBars(o)
            guard let next = o["next_page_token"] as? String, !next.isEmpty else { break }
            q["page_token"] = next
        }
        return interval == .d1 || tf == "\(interval.minutes ?? 0)Min" ? out : resample(out, to: interval)
    }

    static func parseBars(_ o: [String: Any]) -> [Bar] {
        let iso = ISO8601DateFormatter()
        return brokerList(o["bars"]).compactMap { d in
            guard let ts = d["t"] as? String, let t = iso.date(from: ts), let op = brokerNum(d["o"]), let h = brokerNum(d["h"]),
                  let l = brokerNum(d["l"]), let c = brokerNum(d["c"]) else { return nil }
            return Bar(time: t, open: op, high: h, low: l, close: c, volume: brokerNum(d["v"]) ?? 0)
        }
    }
}
