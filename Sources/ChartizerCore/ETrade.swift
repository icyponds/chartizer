import Foundation

// E*TRADE (Morgan Stanley) market data, read-only: quotes, option chains with greeks, symbol lookup.
//
// OAuth 1.0a with the person's own consumer key and secret (developer.etrade.com). Sign-in: Chartizer asks E*TRADE for a
// request token, opens E*TRADE's authorize page in the browser, where the person signs in and gets a short verifier
// code, which they paste back; that is exchanged for an access token. E*TRADE ends the access token at midnight US
// Eastern time and after two hours without a request; Chartizer renews it before that and asks for a new sign-in the
// next day. The API has no candle history, so charts stay on Yahoo. Quotes are real time once the person has accepted
// E*TRADE's market data agreement for API use, delayed otherwise (the quote says which).
//
// Untested with a live account: written against E*TRADE's API reference and recorded responses (ETradeTests).

struct ETradeClient: BrokerAdapter {
    let broker = BrokerID.etrade
    let credentials: BrokerCredentials
    let transport: any HTTPTransport

    init?(credentials: BrokerCredentials, transport: any HTTPTransport) {
        guard credentials["consumerKey"] != nil, credentials["consumerSecret"] != nil, credentials["token"] != nil else { return nil }
        self.credentials = credentials; self.transport = transport
    }

    static func base(sandbox: Bool) -> String { sandbox ? "https://apisb.etrade.com" : "https://api.etrade.com" }
    private var base: String { Self.base(sandbox: credentials["sandbox"] == "1") }

    /// E*TRADE's day: tokens end at midnight New York time.
    static func etDay(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/New_York"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
    /// The next midnight in New York.
    static func nextMidnightET(after d: Date = Date()) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!
        return c.nextDate(after: d, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) ?? d.addingTimeInterval(86400)
    }

    // MARK: Signed requests

    private func signed(_ path: String, _ query: [String: String] = [:]) -> URLRequest {
        var c = URLComponents(string: base + path)!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        // Encode the query the way the signature does (RFC 3986), so the server's check matches.
        c.percentEncodedQuery = query.isEmpty ? nil : query.sorted { $0.key < $1.key }
            .map { "\(OAuth1.encode($0.key))=\(OAuth1.encode($0.value))" }.joined(separator: "&")
        var r = URLRequest(url: c.url!)
        r.setValue(OAuth1.header(method: "GET", url: c.url!, consumerKey: credentials["consumerKey"]!,
                                 consumerSecret: credentials["consumerSecret"]!, token: credentials["token"],
                                 tokenSecret: credentials["tokenSecret"]), forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }

    /// A market request: refuses a token from an earlier day, renews one idle for over 90 minutes, notes the use.
    private func get(_ path: String, _ query: [String: String] = [:]) async throws -> [String: Any] {
        guard credentials["tokenDay"] == Self.etDay() else {
            throw BrokerError.auth("E*TRADE ends each sign-in at midnight Eastern time")
        }
        let last = credentials["lastUse"].flatMap(Double.init) ?? 0
        if Date().timeIntervalSince1970 - last > 90 * 60 {
            _ = try await transport.text(signed("/oauth/renew_access_token"))
        }
        if Date().timeIntervalSince1970 - last > 5 * 60 {
            var c = BrokerCredentials.load(.etrade)
            if c["token"] == credentials["token"] { c["lastUse"] = String(Int(Date().timeIntervalSince1970)); c.save(.etrade) }
        }
        guard let o = try await transport.json(signed(path, query)) as? [String: Any] else { throw BrokerError.bad("Unexpected E*TRADE response") }
        return o
    }

    // MARK: Sign-in

    /// Step 1: a request token, and the page where the person approves it and gets a verifier code.
    static func startSignIn(consumerKey: String, consumerSecret: String, sandbox: Bool,
                            transport: any HTTPTransport = URLSessionTransport()) async throws -> URL {
        let url = URL(string: base(sandbox: sandbox) + "/oauth/request_token")!
        var r = URLRequest(url: url)
        r.setValue(OAuth1.header(method: "GET", url: url, consumerKey: consumerKey, consumerSecret: consumerSecret,
                                 extra: ["oauth_callback": "oob"]), forHTTPHeaderField: "Authorization")
        let form = OAuth1.form(try await transport.text(r))
        guard let tok = form["oauth_token"], let sec = form["oauth_token_secret"] else {
            throw BrokerError.auth("E*TRADE didn't accept the consumer key and secret")
        }
        var c = BrokerCredentials()
        c["consumerKey"] = consumerKey; c["consumerSecret"] = consumerSecret; c["sandbox"] = sandbox ? "1" : nil
        c["requestToken"] = tok; c["requestSecret"] = sec
        c.save(.etrade)
        var a = URLComponents(string: "https://us.etrade.com/e/t/etws/authorize")!
        a.queryItems = [URLQueryItem(name: "key", value: consumerKey), URLQueryItem(name: "token", value: tok)]
        return a.url!
    }

    /// Step 2: the verifier code from E*TRADE's page → an access token for today.
    static func finishSignIn(verifier: String, transport: any HTTPTransport = URLSessionTransport()) async throws {
        var c = BrokerCredentials.load(.etrade)
        guard let ck = c["consumerKey"], let cs = c["consumerSecret"], let rt = c["requestToken"], let rs = c["requestSecret"] else {
            throw BrokerError.auth("Start the E*TRADE sign-in first")
        }
        let url = URL(string: base(sandbox: c["sandbox"] == "1") + "/oauth/access_token")!
        var r = URLRequest(url: url)
        r.setValue(OAuth1.header(method: "GET", url: url, consumerKey: ck, consumerSecret: cs, token: rt, tokenSecret: rs,
                                 extra: ["oauth_verifier": verifier.trimmingCharacters(in: .whitespacesAndNewlines)]),
                   forHTTPHeaderField: "Authorization")
        let form = OAuth1.form(try await transport.text(r))
        guard let tok = form["oauth_token"], let sec = form["oauth_token_secret"] else {
            throw BrokerError.auth("E*TRADE didn't accept that code; codes work once, within a few minutes")
        }
        c["token"] = tok; c["tokenSecret"] = sec; c["tokenDay"] = etDay(); c["lastUse"] = String(Int(Date().timeIntervalSince1970))
        c["requestToken"] = nil; c["requestSecret"] = nil
        c.save(.etrade)
        BrokerHub.shared.setStatus(.etrade, .connected(until: nextMidnightET()))
    }

    // MARK: Quotes

    func quotes(_ symbols: [String]) async throws -> [String: Quote] {
        var out: [String: Quote] = [:]
        // Up to 50 symbols a request (with overrideSymbolCount).
        for chunk in stride(from: 0, to: symbols.count, by: 50).map({ Array(symbols[$0..<min($0 + 50, symbols.count)]) }) {
            let path = "/v1/market/quote/" + chunk.map { OAuth1.encode($0) }.joined(separator: ",") + ".json"
            let o = try await get(path, ["detailFlag": "ALL", "overrideSymbolCount": "true"])
            out.merge(Self.parseQuotes(o)) { a, _ in a }
        }
        return out
    }

    /// QuoteResponse.QuoteData[]: Product.symbol, All.lastTrade / previousClose, and the after-hours price when E*TRADE
    /// flags the quote as extended hours.
    static func parseQuotes(_ o: [String: Any]) -> [String: Quote] {
        var out: [String: Quote] = [:]
        for d in brokerList((o["QuoteResponse"] as? [String: Any])?["QuoteData"]) {
            guard let sym = (d["Product"] as? [String: Any])?["symbol"] as? String, let all = d["All"] as? [String: Any],
                  let last = brokerNum(all["lastTrade"]), last > 0 else { continue }
            var q = Quote(price: last, previousClose: brokerNum(all["previousClose"]) ?? last)
            if (d["ahFlag"] as? String) == "true" || (d["ahFlag"] as? Bool) == true,
               let ext = brokerNum((all["ExtendedHourQuoteDetail"] as? [String: Any])?["lastPrice"]), ext > 0 {
                q.ext = ext
                var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
                q.extLabel = ny.component(.hour, from: Date()) < 12 ? "pre" : "post"
            }
            out[sym.uppercased()] = q
        }
        return out
    }

    // MARK: Options

    func optionChain(underlying: String, chartSymbol: String, expiry: Date?, rate: Double) async throws -> OptionChain {
        let ex = try await get("/v1/market/optionexpiredate.json", ["symbol": underlying, "expiryType": "ALL"])
        let expiries = Self.parseExpiries(ex)
        guard let first = expiries.first(where: { $0 > Date() }) ?? expiries.first else {
            throw BrokerError.bad("E*TRADE lists no options for \(underlying)")
        }
        let target = expiry.flatMap { e in expiries.min { abs($0.timeIntervalSince(e)) < abs($1.timeIntervalSince(e)) } } ?? first
        var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
        let ymd = ny.dateComponents([.year, .month, .day], from: target)
        let o = try await get("/v1/market/optionchains.json", [
            "symbol": underlying, "expiryYear": String(ymd.year!), "expiryMonth": String(ymd.month!), "expiryDay": String(ymd.day!),
            "includeWeekly": "true", "chainType": "CALLPUT", "priceType": "ALL", "optionCategory": "STANDARD",
        ])
        let spot = try await quotes([underlying])[underlying.uppercased()]?.price
        return Self.parseChain(o, chartSymbol: chartSymbol, expiries: expiries, expiry: target, spot: spot, rate: rate)
    }

    /// OptionExpireDateResponse.ExpirationDate[] {year, month, day} → 16:00 New York on each day, sorted.
    static func parseExpiries(_ o: [String: Any]) -> [Date] {
        var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
        return brokerList((o["OptionExpireDateResponse"] as? [String: Any])?["ExpirationDate"]).compactMap { d in
            guard let y = brokerNum(d["year"]), let m = brokerNum(d["month"]), let dd = brokerNum(d["day"]) else { return nil }
            return ny.date(from: DateComponents(year: Int(y), month: Int(m), day: Int(dd), hour: 16))
        }.sorted()
    }

    /// OptionChainResponse.OptionPair[] {Call, Put}: bid, ask, last, volume, open interest, strike, OSI key and greeks
    /// (E*TRADE's iv is a fraction).
    static func parseChain(_ o: [String: Any], chartSymbol: String, expiries: [Date], expiry: Date, spot: Double?, rate: Double) -> OptionChain {
        let r = o["OptionChainResponse"] as? [String: Any] ?? [:]
        var calls: [OptionContract] = [], puts: [OptionContract] = []
        func contract(_ d: [String: Any], _ right: OptionRight) -> OptionContract? {
            guard let k = brokerNum(d["strikePrice"]) else { return nil }
            let osi = (d["osiKey"] as? String)?.replacingOccurrences(of: " ", with: "") ?? (d["symbol"] as? String) ?? "\(k)\(right.rawValue)"
            let g = d["OptionGreeks"] as? [String: Any]
            return OptionContract(id: osi, right: right, strike: k, expiry: expiry, bid: brokerNum(d["bid"]), ask: brokerNum(d["ask"]),
                                  last: brokerNum(d["lastPrice"]), change: brokerNum(d["netChange"]),
                                  volume: brokerNum(d["volume"]).map { Int($0) }, openInterest: brokerNum(d["openInterest"]).map { Int($0) },
                                  sourceIV: brokerNum(g?["iv"]).flatMap { $0 > 0 ? $0 : nil })
        }
        for p in brokerList(r["OptionPair"]) {
            if let c = p["Call"] as? [String: Any], let x = contract(c, .call) { calls.append(x) }
            if let c = p["Put"] as? [String: Any], let x = contract(c, .put) { puts.append(x) }
        }
        let realTime = (r["quoteType"] as? String)?.uppercased() == "REALTIME"
        let near = brokerNum(r["nearPrice"])
        return OptionChain(symbol: chartSymbol, underlying: spot ?? near ?? 0, expiries: expiries, expiry: expiry,
                           calls: calls.sorted { $0.strike < $1.strike }, puts: puts.sorted { $0.strike < $1.strike },
                           source: "E*TRADE" + (realTime ? " (real-time)" : " (delayed)"), asOf: Date(), rate: rate, yield: 0,
                           model: .bsm, multiplier: 100)
    }

    // MARK: Lookup

    func search(_ query: String) async throws -> [SearchHit] {
        let o = try await get("/v1/market/lookup/\(OAuth1.encode(query)).json")
        return Self.parseLookup(o)
    }

    static func parseLookup(_ o: [String: Any]) -> [SearchHit] {
        brokerList((o["LookupResponse"] as? [String: Any])?["Data"]).compactMap { d in
            guard let s = d["symbol"] as? String else { return nil }
            return SearchHit(symbol: s, name: (d["description"] as? String) ?? "", exchange: "E*TRADE", kind: (d["type"] as? String) ?? "")
        }
    }
}
