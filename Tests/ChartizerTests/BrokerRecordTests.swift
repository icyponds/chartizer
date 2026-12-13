import XCTest
import CryptoKit
@testable import Chartizer

/// What the broker adapters send and what they make of the answers, for every broker, recorded from the Swift adapters
/// before their logic moved to the Rust core (fixtures/brokers/swift-recorded.json; `BROKER_RECORD=1 swift test
/// --filter BrokerRecordTests` writes it). Each case: the canned answers (dummy values from
/// core/chartizer-data/tests/fixtures/broker, or inline), the requests made (method, URL, headers with every secret
/// replaced by a short hash, body) and the parsed result. Fake credentials only, no network, no Keychain.
final class BrokerRecordTests: XCTestCase {
    static let fixtureDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/brokers")
    static let cannedDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("core/chartizer-data/tests/fixtures/broker")

    static func canned(_ name: String) -> String {
        (try? String(contentsOf: cannedDir.appendingPathComponent(name), encoding: .utf8)) ?? "{}"
    }

    /// Answers by URL fragment (the first route whose fragment is in the URL wins); records every request.
    final class Recorder: HTTPTransport, @unchecked Sendable {
        let routes: [(String, Int, String)]
        private let lock = NSLock()
        private var seen: [[String: Any]] = []
        init(_ routes: [(String, Int, String)]) { self.routes = routes }
        var requests: [[String: Any]] { lock.withLock { seen } }
        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let url = request.url?.absoluteString ?? ""
            lock.withLock { seen.append(BrokerRecordTests.describe(request)) }
            guard let r = routes.first(where: { url.contains($0.0) }) else { throw URLError(.cannotFindHost) }
            return (Data(r.2.utf8), HTTPURLResponse(url: request.url!, statusCode: r.1, httpVersion: nil, headerFields: nil)!)
        }
    }

    static func hash(_ s: String) -> String {
        "<h:" + SHA256.hash(data: Data(s.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined() + ">"
    }

    /// Secrets masked: Authorization values hashed (OAuth 1: each parameter, the nonce, time and signature starred),
    /// Alpaca's key headers hashed, form bodies' secret fields hashed.
    static func maskHeader(_ k: String, _ v: String) -> String {
        if k.lowercased() == "authorization" {
            if v.hasPrefix("OAuth ") {
                let parts = v.dropFirst(6).split(separator: ",").map { p -> String in
                    let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
                    guard kv.count == 2 else { return String(p) }
                    if ["oauth_nonce", "oauth_timestamp", "oauth_signature"].contains(kv[0]) { return kv[0] + "=*" }
                    if ["realm", "oauth_signature_method", "oauth_version"].contains(kv[0]) { return String(p) }
                    return kv[0] + "=" + hash(kv[1])
                }
                return "OAuth " + parts.joined(separator: ",")
            }
            let sp = v.split(separator: " ", maxSplits: 1).map(String.init)
            return sp.count == 2 ? sp[0] + " " + hash(sp[1]) : hash(v)
        }
        if k.lowercased().hasPrefix("apca-api-") { return hash(v) }
        return v
    }

    static func maskBody(_ s: String) -> String {
        s.split(separator: "&").map { p -> String in
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2, ["refresh_token", "client_secret", "code", "access_token"].contains(kv[0]) else { return String(p) }
            return kv[0] + "=" + hash(kv[1])
        }.joined(separator: "&")
    }

    static func describe(_ r: URLRequest) -> [String: Any] {
        let headers = (r.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.map { [$0.key, maskHeader($0.key, $0.value)] }
        var o: [String: Any] = ["method": r.httpMethod ?? "GET", "url": r.url?.absoluteString ?? "", "headers": headers]
        if let b = r.httpBody { o["body"] = maskBody(String(decoding: b, as: UTF8.self)) }
        return o
    }

    // MARK: Results as JSON

    static func enc(_ q: [String: Quote]) -> Any {
        Dictionary(uniqueKeysWithValues: q.map { (k: String, v: Quote) -> (String, Any) in
            (k, ["price": v.price, "previousClose": v.previousClose, "ext": v.ext as Any? ?? NSNull(), "extLabel": v.extLabel as Any? ?? NSNull()])
        })
    }
    static func enc(_ b: [Bar]) -> Any {
        b.map { (x: Bar) -> [Any] in [x.time.timeIntervalSince1970, x.open, x.high, x.low, x.close, x.volume].map(num) }
    }
    /// JSON has no NaN or infinity: those are written as text.
    static func num(_ d: Double) -> Any { d.isFinite ? d : String(describing: d) }
    static func opt(_ d: Double?) -> Any { d.map(num) ?? NSNull() }
    static func opt(_ d: Int?) -> Any { d.map { $0 as Any } ?? NSNull() }
    static func enc(_ c: OptionContract) -> Any {
        ["id": c.id, "right": c.right.rawValue, "strike": c.strike, "expiry": c.expiry.timeIntervalSince1970, "bid": opt(c.bid),
         "ask": opt(c.ask), "last": opt(c.last), "change": opt(c.change), "volume": opt(c.volume), "openInterest": opt(c.openInterest),
         "sourceIV": opt(c.sourceIV)] as [String: Any]
    }
    static func enc(_ c: OptionChain) -> Any {
        ["symbol": c.symbol, "underlying": c.underlying, "expiries": c.expiries.map(\.timeIntervalSince1970),
         "expiry": c.expiry.timeIntervalSince1970, "calls": c.calls.map(enc), "puts": c.puts.map(enc), "source": c.source,
         "rate": c.rate, "multiplier": c.multiplier] as [String: Any]
    }
    static func enc(_ h: [SearchHit]) -> Any {
        h.map { (x: SearchHit) -> [String] in [x.symbol, x.name, x.exchange, x.kind] }
    }

    // MARK: Cases

    struct Case {
        let name: String, broker: BrokerID, call: String
        let creds: [String: String]
        let routes: [(String, Int, String)]
        let args: [String: Any]
    }

    static let schwabCreds = ["appKey": "fake-app-key", "appSecret": "fake-app-secret", "refreshToken": "fake-refresh"]
    static let tastyCreds = ["clientSecret": "fake-client-secret", "refreshToken": "fake-refresh"]
    static let tastyToken = #"{"access_token":"fake-access","expires_in":900}"#

    static func cases(now: Date) -> [Case] {
        let etCreds = ["consumerKey": "fake-ck", "consumerSecret": "fake-cs", "token": "fake-token", "tokenSecret": "fake-ts",
                       "tokenDay": ETradeClient.etDay(now), "lastUse": String(Int(now.timeIntervalSince1970))]
        let alpaca = ["keyID": "fake-key-id", "secret": "fake-secret"]
        let ibkr = ["gateway": "https://localhost:5000/"]
        let tradierRoutes: [(String, Int, String)] = [
            ("/markets/quotes", 200, canned("tradier_quotes.json")), ("/markets/history", 200, canned("tradier_history.json")),
            ("/markets/timesales", 200, canned("tradier_timesales.json")),
            ("/markets/options/expirations", 200, canned("tradier_expirations.json")),
            ("/markets/options/chains", 200, canned("tradier_chain.json")), ("/markets/lookup", 200, canned("tradier_lookup.json")),
        ]
        let schwabRoutes: [(String, Int, String)] = [
            ("/oauth/token", 200, canned("schwab_token.json")), ("/quotes", 200, canned("schwab_quotes.json")),
            ("/pricehistory", 200, canned("schwab_candles.json")), ("/expirationchain", 200, canned("schwab_expirations.json")),
            ("/chains", 200, canned("schwab_chain.json")),
            ("/instruments", 200, #"{"instruments":[{"symbol":"AAPL","description":"Apple Inc","exchange":"NASDAQ","assetType":"EQUITY"},{"symbol":"AAPU","description":"Direxion AAPL Bull 2X","exchange":"NASDAQ","assetType":"ETF"}]}"#),
        ]
        let tastyRoutes: [(String, Int, String)] = [
            ("/oauth/token", 200, tastyToken), ("/market-data/by-type", 200, canned("tastytrade_quotes.json")),
            ("/option-chains/", 200, canned("tastytrade_nested.json")), ("/symbols/search/", 200, canned("tastytrade_search.json")),
        ]
        let etRoutes: [(String, Int, String)] = [
            ("/v1/market/quote/", 200, canned("etrade_quote.json")), ("/optionexpiredate", 200, canned("etrade_expiries.json")),
            ("/optionchains", 200, canned("etrade_chain.json")), ("/v1/market/lookup/", 200, canned("etrade_lookup.json")),
        ]
        let alpacaRoutes: [(String, Int, String)] = [
            ("/v2/stocks/snapshots", 200, canned("alpaca_snapshots.json")), ("page_token=", 200, canned("alpaca_bars_page2.json")),
            ("/bars", 200, canned("alpaca_bars_page1.json")),
        ]
        let ibkrRoutes: [(String, Int, String)] = [
            ("/tickle", 200, "{}"), ("/iserver/accounts", 200, #"{"accounts":["DU0000000"]}"#),
            ("/iserver/secdef/search", 200, canned("ibkr_search.json")), ("/iserver/marketdata/snapshot", 200, canned("ibkr_snapshot.json")),
            ("/iserver/marketdata/history", 200, canned("ibkr_history.json")),
        ]
        let later = now.addingTimeInterval(40 * 86400).timeIntervalSince1970
        var out: [Case] = []
        func add(_ n: String, _ b: BrokerID, _ c: String, _ cr: [String: String], _ r: [(String, Int, String)], _ a: [String: Any]) {
            out.append(Case(name: n, broker: b, call: c, creds: cr, routes: r, args: a))
        }
        for (b, cr, r) in [(BrokerID.tradier, ["token": "fake-token"], tradierRoutes), (.schwab, schwabCreds.merging(["refreshIssued": String(Int(now.timeIntervalSince1970) - 3600)]) { _, b in b }, schwabRoutes),
                           (.tastytrade, tastyCreds, tastyRoutes), (.etrade, etCreds, etRoutes), (.alpaca, alpaca, alpacaRoutes),
                           (.ibkr, ibkr, ibkrRoutes)] {
            add("\(b.rawValue).quotes", b, "quotes", cr, r, ["symbols": ["AAPL", "SPY", "/ESZ6", "BRK.B"]])
            if b.capabilities.contains(.bars), b != .tastytrade {
                for i in [Interval.d1, .w1, .m1, .m5, .m15, .m30, .h1, .h4] {
                    add("\(b.rawValue).bars.\(i.rawValue)", b, "bars", cr, r, ["symbol": "AAPL", "interval": i.rawValue])
                }
            }
            if b.capabilities.contains(.options) {
                add("\(b.rawValue).chain", b, "chain", cr, r, ["underlying": "AAPL", "chartSymbol": "AAPL", "rate": 0.04])
                add("\(b.rawValue).chain.expiry", b, "chain", cr, r, ["underlying": "AAPL", "chartSymbol": "AAPL", "rate": 0.04, "expiry": later])
            }
            if b.capabilities.contains(.search) { add("\(b.rawValue).search", b, "search", cr, r, ["query": "aap l"]) }
        }
        // Failures: a refused sign-in (401) and a server error.
        add("tradier.quotes.401", .tradier, "quotes", ["token": "fake-token"], [("/markets/quotes", 401, "nope")], ["symbols": ["AAPL"]])
        add("alpaca.quotes.500", .alpaca, "quotes", alpaca, [("/v2/stocks", 500, "server error")], ["symbols": ["AAPL"]])
        add("etrade.quotes.staleDay", .etrade, "quotes", etCreds.merging(["tokenDay": "2000-01-01"]) { _, b in b }, etRoutes, ["symbols": ["AAPL"]])
        return out
    }

    static func errorText(_ e: Error) -> String {
        switch e {
        case BrokerError.auth(let s): return "auth: " + s
        case BrokerError.http(let c, let s): return "http \(c): " + s
        case BrokerError.bad(let s): return "bad: " + s
        case BrokerError.unsupported: return "unsupported"
        case BrokerError.notConnected: return "notConnected"
        default: return "other: " + e.localizedDescription
        }
    }

    /// One case through the adapters as they are now; nil adapter → "no adapter".
    static func run(_ c: Case, now: Date) async -> [String: Any] {
        let rec = Recorder(c.routes)
        await AccessTokens.shared.clear(c.broker)
        await SymbolResolver.shared.forget()
        var o: [String: Any] = ["name": c.name, "broker": c.broker.rawValue, "call": c.call, "args": c.args,
                                "now": now.timeIntervalSince1970, "creds": c.creds,
                                "routes": c.routes.map { (r: (String, Int, String)) -> [Any] in [r.0, r.1, r.2] }]
        guard let a = BrokerHub.makeAdapter(c.broker, credentials: BrokerCredentials(values: c.creds), transport: rec) else {
            o["error"] = "no adapter"; return o
        }
        do {
            switch c.call {
            case "quotes": o["result"] = enc(try await a.quotes(c.args["symbols"] as! [String]))
            case "bars":
                o["result"] = enc(try await a.bars(c.args["symbol"] as! String, interval: Interval(rawValue: c.args["interval"] as! String)!))
            case "chain":
                let ex = (c.args["expiry"] as? Double).map { Date(timeIntervalSince1970: $0) }
                o["result"] = enc(try await a.optionChain(underlying: c.args["underlying"] as! String, chartSymbol: c.args["chartSymbol"] as! String,
                                                          expiry: ex, rate: c.args["rate"] as! Double))
            default: o["result"] = enc(try await a.search(c.args["query"] as! String))
            }
        } catch { o["error"] = errorText(error) }
        o["requests"] = rec.requests
        return o
    }

    /// Answers without the network: OAuth 1 headers with a fixed nonce and time, DXLink's compact candles, Schwab's
    /// pasted code, the broker symbol for each Chartizer symbol, the status labels.
    static func pureCases() -> [String: Any] {
        var oauth: [[String: Any]] = []
        let urls = ["https://api.etrade.com/v1/market/quote/AAPL,BRK.B.json?detailFlag=ALL&overrideSymbolCount=true",
                    "https://apisb.etrade.com/oauth/request_token", "https://api.etrade.com/v1/market/lookup/a%20b.json",
                    "https://api.etrade.com/oauth/access_token"]
        for (i, u) in urls.enumerated() {
            for (token, extra) in [(String?.none, ["oauth_callback": "oob"]), ("tok/en+=", [:]), ("tok", ["oauth_verifier": "AB 12"])] {
                let h = OAuth1.header(method: "GET", url: URL(string: u)!, consumerKey: "fake ck", consumerSecret: "fake&cs",
                                      token: token, tokenSecret: token == nil ? nil : "s~e*c", extra: extra, nonce: "nonce\(i)",
                                      timestamp: 1_797_000_000 + i)
                oauth.append(["url": u, "token": token as Any? ?? NSNull(), "extra": extra, "nonce": "nonce\(i)",
                              "timestamp": 1_797_000_000 + i, "header": h])
            }
        }
        let feed = (try? JSONSerialization.jsonObject(with: Data(canned("dxlink_feed.json").utf8))) as? [String: Any]
        let codes = ["https://127.0.0.1/?code=C0.abc%40&session=xyz", "  C0.abc  ", "has space", "", "https://127.0.0.1/?x=1", "a%2Fb"]
        let symbols = ["AAPL", "BRK.B", "^SPX", "SPX", "ES1!", "ESZ2026", "BTC-USD", "BTCUSD", "EURUSD=X", "7203.T", "VOD.L", "SPY",
                       "AAPL261218C00200000", "CL1!", "GC=F", "^VIX", "QQQ", "NDX", "^NDX", "X:BTCUSD", "ETH/USD"]
        var sym: [String: [String: Any]] = [:]
        for s in symbols {
            var m: [String: Any] = [:]
            for b in BrokerID.allCases { m[b.rawValue] = BrokerHub.brokerSymbol(s, b) as Any? ?? NSNull() }
            sym[s] = m
        }
        let day = Date(timeIntervalSince1970: 1_797_181_200)
        let statuses: [BrokerStatus] = [.notSetUp, .connected(until: nil), .needsSignIn("why"), .failed("boom")]
        _ = day
        var ascii = ""
        for c in 0x20...0x7e { ascii.append(Character(UnicodeScalar(UInt8(c)))) }
        let queryItems = [ascii, "é ü", "a+b", "a&b=c", "%41", "/ES Z6", "x\ny", "AAPL,SPY,/ESZ6,BRK.B", "2026-12-03 04:00", "AAP L.*"]
            .map { (v: String) -> [String] in
                var c = URLComponents(string: "https://h/p")!
                c.queryItems = [URLQueryItem(name: v, value: v)]
                return [v, c.percentEncodedQuery ?? ""]
            }
        return ["oauth": oauth, "queryItems": queryItems, "dxlink": enc(DXLinkCandles.parseCompact(feed?["data"])),
                "schwabCode": codes.map { [$0, SchwabClient.code(from: $0) as Any? ?? NSNull()] },
                "brokerSymbol": sym, "statusLabels": statuses.map(\.label),
                "ibkrNum": ["C189.50", "1,234.5", "H", "12", "-3.5", "abc12"].map { [$0, opt(IBKRClient.num($0))] },
                "ibkrHistory": Interval.allCases.map { i -> [Any] in
                    let r = IBKRClient.historyRequest(i); return [i.rawValue, r.bar, r.period, opt(r.minutes)] },
                "tastyType": ["AAPL", "/ESZ6", "AAPL  261218C00200000", "BTC/USD", "BRK/B"].map { [$0, TastytradeClient.type($0)] },
                "blurbs": Dictionary(uniqueKeysWithValues: BrokerID.allCases.map { b -> (String, Any) in
                    (b.rawValue, ["title": b.title, "blurb": b.blurb, "steps": b.setupSteps, "url": b.setupURL.absoluteString,
                                  "caps": BrokerCapability.allCases.filter { b.capabilities.contains($0) }.map(\.rawValue)]) })]
    }

    // MARK: Sign-in flows (credentials in memory: BrokerSecrets.store)

    struct SignIn {
        let name: String, flow: String
        let stored: [String: [String: String]]
        let routes: [(String, Int, String)]
        let args: [String: String]
    }

    static func signIns() -> [SignIn] {
        let req = "oauth_token=req%2Btok&oauth_token_secret=req-sec&oauth_callback_confirmed=true"
        let acc = "oauth_token=acc%2Ftok&oauth_token_secret=acc-sec"
        let pending = ["broker.etrade": ["consumerKey": "fake-ck", "consumerSecret": "fake-cs", "requestToken": "req+tok", "requestSecret": "req-sec"]]
        let sandbox = ["broker.etrade": ["consumerKey": "fake-ck", "consumerSecret": "fake-cs", "sandbox": "1", "requestToken": "rt", "requestSecret": "rs"]]
        return [
            SignIn(name: "etrade.start", flow: "etradeStart", stored: [:], routes: [("/oauth/request_token", 200, req)],
                   args: ["consumerKey": "fake ck", "consumerSecret": "fake-cs", "sandbox": "0"]),
            SignIn(name: "etrade.start.sandbox", flow: "etradeStart", stored: [:], routes: [("/oauth/request_token", 200, req)],
                   args: ["consumerKey": "fake-ck", "consumerSecret": "fake-cs", "sandbox": "1"]),
            SignIn(name: "etrade.start.refused", flow: "etradeStart", stored: [:], routes: [("/oauth/request_token", 401, "oauth_problem=consumer_key_rejected")],
                   args: ["consumerKey": "fake-ck", "consumerSecret": "fake-cs", "sandbox": "0"]),
            SignIn(name: "etrade.start.garbled", flow: "etradeStart", stored: [:], routes: [("/oauth/request_token", 200, "nonsense")],
                   args: ["consumerKey": "fake-ck", "consumerSecret": "fake-cs", "sandbox": "0"]),
            SignIn(name: "etrade.finish", flow: "etradeFinish", stored: pending, routes: [("/oauth/access_token", 200, acc)], args: ["verifier": " AB12 \n"]),
            SignIn(name: "etrade.finish.sandbox", flow: "etradeFinish", stored: sandbox, routes: [("/oauth/access_token", 200, acc)], args: ["verifier": "X"]),
            SignIn(name: "etrade.finish.bad", flow: "etradeFinish", stored: pending, routes: [("/oauth/access_token", 200, "")], args: ["verifier": "AB12"]),
            SignIn(name: "etrade.finish.401", flow: "etradeFinish", stored: pending, routes: [("/oauth/access_token", 401, "no")], args: ["verifier": "AB12"]),
            SignIn(name: "etrade.finish.unstarted", flow: "etradeFinish", stored: [:], routes: [], args: ["verifier": "AB12"]),
            SignIn(name: "schwab.finish", flow: "schwabFinish", stored: [:], routes: [("/oauth/token", 200, canned("schwab_token.json"))],
                   args: ["appKey": "fake-app-key", "appSecret": "fake-app-secret", "pasted": " https://127.0.0.1/?code=C0.abc%40&session=x "]),
            SignIn(name: "schwab.finish.bare", flow: "schwabFinish", stored: [:], routes: [("/oauth/token", 200, canned("schwab_token.json"))],
                   args: ["appKey": "k", "appSecret": "s", "pasted": "C0.abc%2F"]),
            SignIn(name: "schwab.finish.space", flow: "schwabFinish", stored: [:], routes: [], args: ["appKey": "k", "appSecret": "s", "pasted": "has space"]),
            SignIn(name: "schwab.finish.400", flow: "schwabFinish", stored: [:], routes: [("/oauth/token", 400, #"{"error":"invalid_grant"}"#)],
                   args: ["appKey": "k", "appSecret": "s", "pasted": "https://127.0.0.1/?code=X"]),
            SignIn(name: "schwab.finish.noTokens", flow: "schwabFinish", stored: [:], routes: [("/oauth/token", 200, #"{"access_token":"a"}"#)],
                   args: ["appKey": "k", "appSecret": "s", "pasted": "https://127.0.0.1/?code=X"]),
            SignIn(name: "tastytrade.connect", flow: "tastyConnect", stored: [:], routes: [("/oauth/token", 200, tastyToken)],
                   args: ["clientSecret": " fake-client-secret ", "refreshToken": "fake-refresh\n"]),
            SignIn(name: "tastytrade.connect.401", flow: "tastyConnect", stored: [:], routes: [("/oauth/token", 401, "no")],
                   args: ["clientSecret": "s", "refreshToken": "r"]),
            SignIn(name: "tastytrade.connect.400", flow: "tastyConnect", stored: [:], routes: [("/oauth/token", 400, "no")],
                   args: ["clientSecret": "s", "refreshToken": "r"]),
            SignIn(name: "tastytrade.connect.empty", flow: "tastyConnect", stored: [:], routes: [], args: ["clientSecret": " ", "refreshToken": "r"]),
            SignIn(name: "ibkr.check", flow: "ibkrCheck", stored: [:], routes: [("/iserver/auth/status", 200, #"{"authenticated":true,"connected":true}"#)],
                   args: ["gateway": "https://localhost:5000/"]),
            SignIn(name: "ibkr.check.out", flow: "ibkrCheck", stored: [:], routes: [("/iserver/auth/status", 200, #"{"authenticated":false}"#)],
                   args: ["gateway": "https://127.0.0.1:5001"]),
            SignIn(name: "ibkr.check.down", flow: "ibkrCheck", stored: [:], routes: [], args: ["gateway": "https://localhost:5000"]),
        ]
    }

    static func dump(_ store: MemorySecretStore) -> [String: Any] {
        var out: [String: Any] = [:]
        for b in BrokerID.allCases {
            guard let s = store.read("broker.\(b.rawValue)"), let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) else { continue }
            out[b.rawValue] = o
        }
        return out
    }

    static func runSignIn(_ c: SignIn, now: Date) async -> [String: Any] {
        let store = MemorySecretStore()
        for (k, v) in c.stored {
            store.write(k, String(decoding: try! JSONSerialization.data(withJSONObject: ["values": v], options: [.sortedKeys]), as: UTF8.self))
        }
        BrokerSecrets.store = store
        for b in BrokerID.allCases { await AccessTokens.shared.clear(b) }
        let rec = Recorder(c.routes)
        var o: [String: Any] = ["name": c.name, "flow": c.flow, "args": c.args, "now": now.timeIntervalSince1970,
                                "stored": c.stored, "routes": c.routes.map { (r: (String, Int, String)) -> [Any] in [r.0, r.1, r.2] }]
        let a = { (k: String) -> String in c.args[k] ?? "" }
        do {
            switch c.flow {
            case "etradeStart":
                let u = try await ETradeClient.startSignIn(consumerKey: a("consumerKey"), consumerSecret: a("consumerSecret"),
                                                           sandbox: a("sandbox") == "1", transport: rec)
                o["result"] = u.absoluteString
            case "etradeFinish": try await ETradeClient.finishSignIn(verifier: a("verifier"), transport: rec); o["result"] = "ok"
            case "schwabFinish":
                try await SchwabClient.finishSignIn(appKey: a("appKey"), appSecret: a("appSecret"), pasted: a("pasted"), transport: rec)
                o["result"] = "ok"
                o["accessToken"] = await AccessTokens.shared.get(.schwab) as Any? ?? NSNull()
            case "tastyConnect":
                try await TastytradeClient.connect(clientSecret: a("clientSecret"), refreshToken: a("refreshToken"), transport: rec)
                o["result"] = "ok"
                o["accessToken"] = await AccessTokens.shared.get(.tastytrade) as Any? ?? NSNull()
            default:
                var cr = BrokerCredentials(); cr["gateway"] = a("gateway")
                try await IBKRClient(credentials: cr, transport: rec)!.checkSignIn()
                o["result"] = "ok"
            }
        } catch { o["error"] = errorText(error) }
        o["requests"] = rec.requests
        o["after"] = dump(store)
        BrokerSecrets.store = MemorySecretStore()
        return o
    }

    /// Requests whose time-of-day parts can't match to the millisecond (computed from the clock at request time).
    static func normalize(_ any: Any) -> Any { any }

    override func setUp() { BrokerSecrets.store = MemorySecretStore() }

    func testRecordedBrokerBehaviour() async throws {
        let file = Self.fixtureDir.appendingPathComponent("swift-recorded.json")
        if ProcessInfo.processInfo.environment["BROKER_RECORD"] == "1" {
            let now = Date()
            var all: [[String: Any]] = []
            for c in Self.cases(now: now) { all.append(await Self.run(c, now: now)) }
            let pure = Self.pureCases()
            var signIns: [[String: Any]] = []
            for c in Self.signIns() { signIns.append(await Self.runSignIn(c, now: now)) }
            try FileManager.default.createDirectory(at: Self.fixtureDir, withIntermediateDirectories: true)
            let d = try JSONSerialization.data(withJSONObject: ["recordedAt": now.timeIntervalSince1970, "cases": all, "pure": pure, "signIns": signIns],
                                               options: [.prettyPrinted, .sortedKeys])
            try d.write(to: file)
            return
        }
        guard FileManager.default.fileExists(atPath: file.path) else { throw XCTSkip("no recording yet") }
    }
}
