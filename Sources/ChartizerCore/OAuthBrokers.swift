import Foundation

// Brokers with OAuth 2: Schwab (browser sign-in, pasted redirect address, 7-day refresh) and tastytrade (a personal
// OAuth client's refresh token, which doesn't expire). Read-only scopes and endpoints only.
// Untested with a live account: written against each API's reference and recorded responses (BrokerTests).

/// Short-lived access tokens, per broker, kept in memory only (the refresh token is in the Keychain).
actor AccessTokens {
    static let shared = AccessTokens()
    private var tokens: [BrokerID: (String, Date)] = [:]
    func get(_ b: BrokerID) -> String? { tokens[b].flatMap { $0.1 > Date() ? $0.0 : nil } }
    func set(_ b: BrokerID, _ t: String, expiresIn: Double) { tokens[b] = (t, Date().addingTimeInterval(max(expiresIn - 60, 30))) }
    func clear(_ b: BrokerID) { tokens[b] = nil }
}

private func formBody(_ p: [String: String]) -> Data {
    Data(p.sorted { $0.key < $1.key }.map { "\(OAuth1.encode($0.key))=\(OAuth1.encode($0.value))" }.joined(separator: "&").utf8)
}

// MARK: - Schwab

/// Charles Schwab Trader API (Individual), market data only. The person registers an app at developer.schwab.com with
/// the callback https://127.0.0.1 and enters its key and secret; signing in opens Schwab's page, which ends on an
/// address starting https://127.0.0.1/?code=… that the browser can't open: the person pastes that address back. The
/// refresh token lasts 7 days; after that Chartizer asks for a new sign-in and uses Yahoo meanwhile.
struct SchwabClient: BrokerAdapter {
    let broker = BrokerID.schwab
    let credentials: BrokerCredentials
    let transport: any HTTPTransport
    static let callback = "https://127.0.0.1"
    private let base = "https://api.schwabapi.com/marketdata/v1"

    init?(credentials: BrokerCredentials, transport: any HTTPTransport) {
        guard credentials["appKey"] != nil, credentials["appSecret"] != nil, credentials["refreshToken"] != nil else { return nil }
        self.credentials = credentials; self.transport = transport
    }

    static func authorizeURL(appKey: String) -> URL {
        var c = URLComponents(string: "https://api.schwabapi.com/v1/oauth/authorize")!
        c.queryItems = [URLQueryItem(name: "client_id", value: appKey), URLQueryItem(name: "redirect_uri", value: callback),
                        URLQueryItem(name: "response_type", value: "code")]
        return c.url!
    }

    /// The code from the pasted redirect address (or the bare code).
    static func code(from pasted: String) -> String? {
        let s = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = URLComponents(string: s), let code = c.queryItems?.first(where: { $0.name == "code" })?.value { return code }
        return s.isEmpty || s.contains(" ") ? nil : s.removingPercentEncoding ?? s
    }

    private static func tokenRequest(appKey: String, appSecret: String, _ p: [String: String]) -> URLRequest {
        var r = URLRequest(url: URL(string: "https://api.schwabapi.com/v1/oauth/token")!)
        r.httpMethod = "POST"
        r.setValue("Basic " + Data("\(appKey):\(appSecret)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = formBody(p)
        return r
    }

    /// Sign-in, step 2: the pasted redirect address → refresh token (7 days) and access token (30 minutes).
    static func finishSignIn(appKey: String, appSecret: String, pasted: String, transport: any HTTPTransport = URLSessionTransport()) async throws {
        guard let code = code(from: pasted) else { throw BrokerError.auth("Paste the whole address the browser ended on (https://127.0.0.1/?code=…)") }
        let o = try await transport.json(tokenRequest(appKey: appKey, appSecret: appSecret,
                                                      ["grant_type": "authorization_code", "code": code, "redirect_uri": callback])) as? [String: Any]
        guard let rt = o?["refresh_token"] as? String, let at = o?["access_token"] as? String else {
            throw BrokerError.auth("Schwab didn't accept the sign-in; codes work once, for about 30 seconds")
        }
        var c = BrokerCredentials()
        c["appKey"] = appKey; c["appSecret"] = appSecret; c["refreshToken"] = rt
        c["refreshIssued"] = String(Int(Date().timeIntervalSince1970))
        c.save(.schwab)
        await AccessTokens.shared.set(.schwab, at, expiresIn: brokerNum(o?["expires_in"]) ?? 1800)
        BrokerHub.shared.setStatus(.schwab, .connected(until: Date().addingTimeInterval(7 * 86400)))
    }

    private func accessToken() async throws -> String {
        if let t = await AccessTokens.shared.get(.schwab) { return t }
        let issued = credentials["refreshIssued"].flatMap(Double.init) ?? 0
        guard Date().timeIntervalSince1970 - issued < 7 * 86400 - 60 else { throw BrokerError.auth("Schwab's sign-in lasts 7 days") }
        let o = try await transport.json(Self.tokenRequest(appKey: credentials["appKey"]!, appSecret: credentials["appSecret"]!,
                                                           ["grant_type": "refresh_token", "refresh_token": credentials["refreshToken"]!])) as? [String: Any]
        guard let at = o?["access_token"] as? String else { throw BrokerError.auth("Schwab refused the saved sign-in") }
        await AccessTokens.shared.set(.schwab, at, expiresIn: brokerNum(o?["expires_in"]) ?? 1800)
        return at
    }

    private func get(_ path: String, _ q: [String: String]) async throws -> [String: Any] {
        var c = URLComponents(string: base + path)!
        c.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            guard let o = try await transport.json(r) as? [String: Any] else { throw BrokerError.bad("Unexpected Schwab response") }
            return o
        } catch BrokerError.auth(let why) { await AccessTokens.shared.clear(.schwab); throw BrokerError.auth(why) }
    }

    func quotes(_ symbols: [String]) async throws -> [String: Quote] {
        Self.parseQuotes(try await get("/quotes", ["symbols": symbols.joined(separator: ","), "fields": "quote", "indicative": "false"]))
    }

    /// {SYM: {quote: {lastPrice, closePrice, postMarketChange…}}}; extended-hours price when Schwab marks one.
    static func parseQuotes(_ o: [String: Any]) -> [String: Quote] {
        var out: [String: Quote] = [:]
        for (s, v) in o {
            guard let q = (v as? [String: Any])?["quote"] as? [String: Any], let last = brokerNum(q["lastPrice"]) ?? brokerNum(q["mark"]) else { continue }
            out[s.uppercased()] = Quote(price: last, previousClose: brokerNum(q["closePrice"]) ?? last)
        }
        return out
    }

    func bars(_ symbol: String, interval: Interval) async throws -> [Bar] {
        var q = ["symbol": symbol, "needExtendedHoursData": "true"]
        if interval.isIntraday {
            let m = interval.base(from: [1, 5, 10, 15, 30])
            q["frequencyType"] = "minute"; q["frequency"] = String(m)
            let days: Double = m == 1 ? 47 : 260
            q["startDate"] = String(Int((Date().timeIntervalSince1970 - days * 86400) * 1000))
            q["endDate"] = String(Int(Date().timeIntervalSince1970 * 1000))
        } else {
            q["periodType"] = "year"; q["period"] = "20"; q["frequencyType"] = "daily"; q["frequency"] = "1"
        }
        let bars = Self.parseCandles(try await get("/pricehistory", q))
        if interval == .d1 || interval.minutes == interval.base(from: [1, 5, 10, 15, 30]) { return bars }
        return resample(bars, to: interval)
    }

    static func parseCandles(_ o: [String: Any]) -> [Bar] {
        brokerList(o["candles"]).compactMap { d in
            guard let t = brokerNum(d["datetime"]), let op = brokerNum(d["open"]), let h = brokerNum(d["high"]),
                  let l = brokerNum(d["low"]), let c = brokerNum(d["close"]) else { return nil }
            return Bar(time: Date(timeIntervalSince1970: t / 1000), open: op, high: h, low: l, close: c, volume: brokerNum(d["volume"]) ?? 0)
        }
    }

    func optionChain(underlying: String, chartSymbol: String, expiry: Date?, rate: Double) async throws -> OptionChain {
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.timeZone = TimeZone(identifier: "America/New_York")
        df.dateFormat = "yyyy-MM-dd"
        let e = try await get("/expirationchain", ["symbol": underlying])
        let expiries = brokerList(e["expirationList"]).compactMap { ($0["expirationDate"] as? String).flatMap(df.date(from:)) }
            .map(OptionsProvider.closeOf(nyDay:)).sorted()
        guard let first = expiries.first(where: { $0 > Date() }) ?? expiries.first else { throw BrokerError.bad("Schwab lists no options for \(underlying)") }
        let target = expiry.flatMap { x in expiries.min { abs($0.timeIntervalSince(x)) < abs($1.timeIntervalSince(x)) } } ?? first
        let day = df.string(from: target)
        let o = try await get("/chains", ["symbol": underlying, "contractType": "ALL", "includeUnderlyingQuote": "true",
                                          "fromDate": day, "toDate": day])
        return Self.parseChain(o, chartSymbol: chartSymbol, expiries: expiries, expiry: target, rate: rate)
    }

    /// callExpDateMap / putExpDateMap: {"2026-12-18:6": {"200.0": [contract]}}; volatility is in percent.
    static func parseChain(_ o: [String: Any], chartSymbol: String, expiries: [Date], expiry: Date, rate: Double) -> OptionChain {
        func side(_ key: String, _ right: OptionRight) -> [OptionContract] {
            var out: [OptionContract] = []
            for (_, strikes) in (o[key] as? [String: Any]) ?? [:] {
                for (_, list) in (strikes as? [String: Any]) ?? [:] {
                    for d in brokerList(list) {
                        guard let k = brokerNum(d["strikePrice"]) else { continue }
                        let id = ((d["symbol"] as? String) ?? "").replacingOccurrences(of: " ", with: "")
                        out.append(OptionContract(id: id, right: right, strike: k, expiry: expiry, bid: brokerNum(d["bid"]), ask: brokerNum(d["ask"]),
                                                  last: brokerNum(d["last"]), change: brokerNum(d["netChange"]),
                                                  volume: brokerNum(d["totalVolume"]).map { Int($0) }, openInterest: brokerNum(d["openInterest"]).map { Int($0) },
                                                  sourceIV: brokerNum(d["volatility"]).flatMap { $0 > 0 && $0 < 1000 ? $0 / 100 : nil }))
                    }
                }
            }
            return out.sorted { $0.strike < $1.strike }
        }
        return OptionChain(symbol: chartSymbol, underlying: brokerNum(o["underlyingPrice"]) ?? 0, expiries: expiries, expiry: expiry,
                           calls: side("callExpDateMap", .call), puts: side("putExpDateMap", .put),
                           source: "Schwab (real-time)", asOf: Date(), rate: rate, yield: 0, model: .bsm, multiplier: 100)
    }

    func search(_ query: String) async throws -> [SearchHit] {
        let o = try await get("/instruments", ["symbol": query.uppercased() + ".*", "projection": "symbol-regex"])
        return brokerList(o["instruments"]).prefix(20).compactMap { d in
            guard let s = d["symbol"] as? String else { return nil }
            return SearchHit(symbol: s, name: (d["description"] as? String) ?? "", exchange: (d["exchange"] as? String) ?? "Schwab",
                             kind: (d["assetType"] as? String) ?? "")
        }
    }
}

// MARK: - tastytrade

/// tastytrade (funded account): a personal OAuth client made in my.tastytrade.com (Manage → API → OAuth Applications)
/// with the read scope only, and a refresh token from its "Create Grant" button; refresh tokens don't expire. Quotes
/// and option prices from the REST market-data endpoint; chart history from DXLink candles over a websocket.
struct TastytradeClient: BrokerAdapter {
    let broker = BrokerID.tastytrade
    let credentials: BrokerCredentials
    let transport: any HTTPTransport
    private let base = "https://api.tastyworks.com"

    init?(credentials: BrokerCredentials, transport: any HTTPTransport) {
        guard credentials["clientSecret"] != nil, credentials["refreshToken"] != nil else { return nil }
        self.credentials = credentials; self.transport = transport
    }

    /// Checks a client secret and refresh token by getting an access token.
    static func connect(clientSecret: String, refreshToken: String, transport: any HTTPTransport = URLSessionTransport()) async throws {
        var c = BrokerCredentials()
        c["clientSecret"] = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        c["refreshToken"] = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client = TastytradeClient(credentials: c, transport: transport) else { throw BrokerError.auth("Enter both values") }
        await AccessTokens.shared.clear(.tastytrade)
        _ = try await client.accessToken()
        c.save(.tastytrade)
        BrokerHub.shared.setStatus(.tastytrade, .connected(until: nil))
    }

    private func accessToken() async throws -> String {
        if let t = await AccessTokens.shared.get(.tastytrade) { return t }
        var r = URLRequest(url: URL(string: base + "/oauth/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = formBody(["grant_type": "refresh_token", "refresh_token": credentials["refreshToken"]!,
                               "client_secret": credentials["clientSecret"]!])
        let o = try await transport.json(r) as? [String: Any]
        guard let at = o?["access_token"] as? String else { throw BrokerError.auth("tastytrade refused the client secret or refresh token") }
        await AccessTokens.shared.set(.tastytrade, at, expiresIn: brokerNum(o?["expires_in"]) ?? 900)
        return at
    }

    private func get(_ path: String, _ q: [(String, String)] = []) async throws -> [String: Any] {
        var c = URLComponents(string: base + path)!
        if !q.isEmpty { c.queryItems = q.map { URLQueryItem(name: $0.0, value: $0.1) } }
        var r = URLRequest(url: c.url!)
        r.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            guard let o = try await transport.json(r) as? [String: Any] else { throw BrokerError.bad("Unexpected tastytrade response") }
            return o
        } catch BrokerError.auth(let why) { await AccessTokens.shared.clear(.tastytrade); throw BrokerError.auth(why) }
    }

    /// The market-data type of a tastytrade symbol: "/ESZ6" future, OCC option, "BTC/USD" crypto, else equity.
    static func type(_ s: String) -> String {
        if s.hasPrefix("/") { return "future" }
        if OCC.parse(s.replacingOccurrences(of: " ", with: "")) != nil { return "equity-option" }
        if s.count >= 5, s.contains("/"), s.hasSuffix("USD") { return "cryptocurrency" }
        return "equity"
    }

    func quotes(_ symbols: [String]) async throws -> [String: Quote] {
        var out: [String: Quote] = [:]
        for chunk in stride(from: 0, to: symbols.count, by: 100).map({ Array(symbols[$0..<min($0 + 100, symbols.count)]) }) {
            let o = try await get("/market-data/by-type", chunk.map { (Self.type($0), $0) })
            out.merge(Self.parseQuotes(o)) { a, _ in a }
        }
        return out
    }

    /// data.items[] {symbol, last, mark, prev-close…}.
    static func parseQuotes(_ o: [String: Any]) -> [String: Quote] {
        var out: [String: Quote] = [:]
        for d in brokerList((o["data"] as? [String: Any])?["items"]) {
            guard let s = d["symbol"] as? String, let last = brokerNum(d["last"]) ?? brokerNum(d["mark"]), last > 0 else { continue }
            out[s.uppercased()] = Quote(price: last, previousClose: brokerNum(d["prev-close"]) ?? brokerNum(d["prev_close"]) ?? last)
        }
        return out
    }

    func bars(_ symbol: String, interval: Interval) async throws -> [Bar] {
        let q = try await get("/api-quote-tokens")
        guard let d = q["data"] as? [String: Any], let token = d["token"] as? String,
              let url = (d["dxlink-url"] as? String).flatMap(URL.init(string:)) else { throw BrokerError.bad("No DXLink token") }
        let period: String, days: Double
        if let m = interval.minutes, m < 60 { let b = interval.base(from: [1, 5, 15, 30]); period = "\(b)m"; days = b == 1 ? 10 : 60 }
        else if interval.isIntraday { period = "1h"; days = 730 }
        else { period = "1d"; days = 365 * 30 }
        let bars = try await DXLinkCandles.fetch(url: url, token: token, symbol: "\(symbol){=\(period)}",
                                                 from: Date().addingTimeInterval(-days * 86400))
        return ["1d", "\(interval.minutes ?? 0)m"].contains(period) && (interval == .d1 || interval.minutes != nil) ? bars : resample(bars, to: interval)
    }

    func optionChain(underlying: String, chartSymbol: String, expiry: Date?, rate: Double) async throws -> OptionChain {
        let o = try await get("/option-chains/\(underlying)/nested")
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.timeZone = TimeZone(identifier: "America/New_York")
        df.dateFormat = "yyyy-MM-dd"
        var byDay: [Date: [[String: Any]]] = [:]
        for item in brokerList((o["data"] as? [String: Any])?["items"]) {
            for e in brokerList(item["expirations"]) {
                guard let s = e["expiration-date"] as? String, let d = df.date(from: s) else { continue }
                byDay[OptionsProvider.closeOf(nyDay: d), default: []] += brokerList(e["strikes"])
            }
        }
        let expiries = byDay.keys.sorted()
        guard let first = expiries.first(where: { $0 > Date() }) ?? expiries.first else { throw BrokerError.bad("tastytrade lists no options for \(underlying)") }
        let target = expiry.flatMap { x in expiries.min { abs($0.timeIntervalSince(x)) < abs($1.timeIntervalSince(x)) } } ?? first
        var legs: [(String, OptionRight, Double)] = []
        for k in byDay[target] ?? [] {
            guard let strike = brokerNum(k["strike-price"]) else { continue }
            if let c = k["call"] as? String { legs.append((c, .call, strike)) }
            if let p = k["put"] as? String { legs.append((p, .put, strike)) }
        }
        let q = try await quotes(legs.map(\.0) + [underlying])
        let marks = try await rawItems(legs.map(\.0))
        var calls: [OptionContract] = [], puts: [OptionContract] = []
        for (sym, right, k) in legs {
            let d = marks[sym.uppercased()] ?? [:]
            let c = OptionContract(id: sym.replacingOccurrences(of: " ", with: ""), right: right, strike: k, expiry: target,
                                   bid: brokerNum(d["bid"]), ask: brokerNum(d["ask"]), last: q[sym.uppercased()]?.price,
                                   change: nil, volume: brokerNum(d["volume"]).map { Int($0) }, openInterest: brokerNum(d["open-interest"]).map { Int($0) },
                                   sourceIV: nil)
            if right == .call { calls.append(c) } else { puts.append(c) }
        }
        return OptionChain(symbol: chartSymbol, underlying: q[underlying.uppercased()]?.price ?? 0, expiries: expiries, expiry: target,
                           calls: calls.sorted { $0.strike < $1.strike }, puts: puts.sorted { $0.strike < $1.strike },
                           source: "tastytrade", asOf: Date(), rate: rate, yield: 0, model: .bsm, multiplier: 100)
    }

    private func rawItems(_ symbols: [String]) async throws -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for chunk in stride(from: 0, to: symbols.count, by: 100).map({ Array(symbols[$0..<min($0 + 100, symbols.count)]) }) {
            let o = try await get("/market-data/by-type", chunk.map { (Self.type($0), $0) })
            for d in brokerList((o["data"] as? [String: Any])?["items"]) { if let s = d["symbol"] as? String { out[s.uppercased()] = d } }
        }
        return out
    }

    func search(_ query: String) async throws -> [SearchHit] {
        let o = try await get("/symbols/search/\(OAuth1.encode(query))")
        return brokerList((o["data"] as? [String: Any])?["items"]).compactMap { d in
            guard let s = d["symbol"] as? String else { return nil }
            return SearchHit(symbol: s.replacingOccurrences(of: "/", with: "."), name: (d["description"] as? String) ?? "", exchange: "tastytrade")
        }
    }
}

// MARK: - DXLink candles (tastytrade's market-data websocket)

/// Opens a DXLink session, subscribes to one Candle symbol from a time, collects events until a second passes without
/// new ones (or 20 seconds), and closes.
enum DXLinkCandles {
    static func fetch(url: URL, token: String, symbol: String, from: Date) async throws -> [Bar] {
        let ws = URLSessionTransport.session.webSocketTask(with: url)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        func send(_ o: [String: Any]) async throws {
            let d = try JSONSerialization.data(withJSONObject: o)
            try await ws.send(.string(String(decoding: d, as: UTF8.self)))
        }
        try await send(["type": "SETUP", "channel": 0, "version": "0.1-DXF-JS/0.3.0", "keepaliveTimeout": 60, "acceptKeepaliveTimeout": 60])
        try await send(["type": "AUTH", "channel": 0, "token": token])
        try await send(["type": "CHANNEL_REQUEST", "channel": 1, "service": "FEED", "parameters": ["contract": "AUTO"]])
        try await send(["type": "FEED_SETUP", "channel": 1, "acceptAggregationPeriod": 0, "acceptDataFormat": "COMPACT",
                        "acceptEventFields": ["Candle": ["eventType", "eventSymbol", "time", "open", "high", "low", "close", "volume"]]])
        try await send(["type": "FEED_SUBSCRIPTION", "channel": 1,
                        "add": [["type": "Candle", "symbol": symbol, "fromTime": Int(from.timeIntervalSince1970 * 1000)]]])
        var rows: [Double: Bar] = [:]
        let deadline = Date().addingTimeInterval(20)
        var lastData = Date()
        while Date() < deadline {
            let msg = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message?.self) { g in
                g.addTask { try await ws.receive() }
                g.addTask { try await Task.sleep(for: .seconds(1)); return nil }
                let first = try await g.next() ?? nil
                g.cancelAll()
                return first
            }
            guard let msg else { if !rows.isEmpty && Date().timeIntervalSince(lastData) > 1 { break }; continue }
            guard case .string(let s) = msg, let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { continue }
            if o["type"] as? String == "AUTH_STATE", o["state"] as? String == "UNAUTHORIZED", rows.isEmpty, Date() > deadline.addingTimeInterval(-15) {
                throw BrokerError.auth("DXLink refused the quote token")
            }
            guard o["type"] as? String == "FEED_DATA" else { continue }
            for b in parseCompact(o["data"]) { rows[b.time.timeIntervalSince1970] = b }
            lastData = Date()
        }
        return rows.values.sorted { $0.time < $1.time }
    }

    /// COMPACT feed data: ["Candle", [eventType, symbol, time, open, high, low, close, volume, eventType, …]].
    static func parseCompact(_ a: Any?) -> [Bar] {
        guard let arr = a as? [Any], arr.count >= 2, let flat = arr[1] as? [Any] else { return [] }
        var out: [Bar] = []
        var i = 0
        while i + 8 <= flat.count {
            if let t = brokerNum(flat[i + 2]), let o = brokerNum(flat[i + 3]), let h = brokerNum(flat[i + 4]),
               let l = brokerNum(flat[i + 5]), let c = brokerNum(flat[i + 6]), o.isFinite, c.isFinite, o > 0 {
                out.append(Bar(time: Date(timeIntervalSince1970: t / 1000), open: o, high: h, low: l, close: c, volume: brokerNum(flat[i + 7]) ?? 0))
            }
            i += 8
        }
        return out
    }
}
