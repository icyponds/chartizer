import XCTest
@testable import Chartizer

/// Recorded-response tests for the broker adapters (no network, no Keychain writes).
final class BrokerTests: XCTestCase {
    private func json(_ s: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(s.utf8)) as! [String: Any] }

    // The worked example from Twitter's "Creating a signature" guide (HMAC-SHA1, RFC 5849).
    func testOAuth1Signature() {
        let url = URL(string: "https://api.twitter.com/1.1/statuses/update.json?include_entities=true")!
        let params = ["status": "Hello Ladies + Gentlemen, a signed OAuth request!",
                      "oauth_consumer_key": "xvz1evFS4wEEPTGEFPHBog", "oauth_nonce": "kYjzVBB8Y0ZFabxSWbWovY3uYSQ2pTgmZeNu2VS4cg",
                      "oauth_signature_method": "HMAC-SHA1", "oauth_timestamp": "1318622958",
                      "oauth_token": "370773112-GmHxMAgYyLbNEtIKZeRNFsMKPR9EyMZeS9weJAEb", "oauth_version": "1.0"]
        let sig = OAuth1.signature(method: "POST", url: url, params: params,
                                   consumerSecret: "kAcSOqF21Fu85e7zjz7ZN2U4ZRhfV3WpwPAoE3Z7kBw",
                                   tokenSecret: "LswwdoUaIvS8ltyTt5jkRh4J50vUPVVHtR2YPi5kE")
        XCTAssertEqual(sig, "hCtSmYh+iHYCEqBWrE7C7hYmtUk=")
        XCTAssertEqual(OAuth1.form("oauth_token=abc%2Bd&oauth_token_secret=x"), ["oauth_token": "abc+d", "oauth_token_secret": "x"])
    }

    func testETradeQuotes() {
        let o = json(#"{"QuoteResponse":{"QuoteData":[{"dateTimeUTC":1765573200,"quoteStatus":"REALTIME","ahFlag":"false","All":{"lastTrade":338.65,"previousClose":341.41,"bid":338.6,"ask":338.7},"Product":{"symbol":"AAPL","securityType":"EQ"}},{"ahFlag":"true","All":{"lastTrade":127.53,"previousClose":125.57,"ExtendedHourQuoteDetail":{"lastPrice":128.21}},"Product":{"symbol":"NVDA"}}]}}"#)
        let q = ETradeClient.parseQuotes(o)
        XCTAssertEqual(q["AAPL"]?.price, 338.65); XCTAssertEqual(q["AAPL"]?.previousClose, 341.41); XCTAssertNil(q["AAPL"]?.ext)
        XCTAssertEqual(q["NVDA"]?.ext, 128.21)
    }

    func testETradeOptions() throws {
        let ex = json(#"{"OptionExpireDateResponse":{"ExpirationDate":[{"year":2027,"month":1,"day":15,"expiryType":"MONTHLY"},{"year":2026,"month":12,"day":18,"expiryType":"MONTHLY"}]}}"#)
        let dates = ETradeClient.parseExpiries(ex)
        XCTAssertEqual(dates.count, 2)
        XCTAssertLessThan(dates[0], dates[1])
        let chain = json(#"{"OptionChainResponse":{"quoteType":"REALTIME","nearPrice":338.5,"OptionPair":[{"Call":{"osiKey":"AAPL  261218C00340000","strikePrice":340,"bid":5.1,"ask":5.3,"lastPrice":5.2,"volume":1200,"openInterest":8000,"OptionGreeks":{"iv":0.21,"delta":0.48}},"Put":{"osiKey":"AAPL  261218P00340000","strikePrice":340,"bid":6.4,"ask":6.6,"lastPrice":6.5,"volume":900,"openInterest":7000,"OptionGreeks":{"iv":0.22}}}]}}"#)
        let c = ETradeClient.parseChain(chain, chartSymbol: "AAPL", expiries: dates, expiry: dates[0], spot: 338.65, rate: 0.04)
        XCTAssertEqual(c.calls.count, 1); XCTAssertEqual(c.puts.count, 1)
        XCTAssertEqual(c.calls[0].id, "AAPL261218C00340000")
        XCTAssertEqual(c.calls[0].sourceIV, 0.21)
        XCTAssertEqual(c.underlying, 338.65)
        XCTAssertEqual(c.source, "E*TRADE (real-time)")
        let hits = ETradeClient.parseLookup(json(#"{"LookupResponse":{"Data":{"symbol":"AAPL","description":"APPLE INC COM","type":"EQUITY"}}}"#))
        XCTAssertEqual(hits.first?.symbol, "AAPL")
    }

    /// A signed quote request goes to the right path with an OAuth header, and nothing is written to the Keychain.
    func testETradeSignedRequest() async throws {
        final class Mock: HTTPTransport, @unchecked Sendable {
            var requests: [URLRequest] = []
            func data(for request: URLRequest) async throws -> (Data, URLResponse) {
                requests.append(request)
                let body = #"{"QuoteResponse":{"QuoteData":[{"All":{"lastTrade":10,"previousClose":9},"Product":{"symbol":"BRK.B"}}]}}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        var c = BrokerCredentials()
        c["consumerKey"] = "ck"; c["consumerSecret"] = "cs"; c["token"] = "test-token-\(UUID().uuidString)"; c["tokenSecret"] = "ts"
        c["tokenDay"] = ETradeClient.etDay(); c["lastUse"] = String(Int(Date().timeIntervalSince1970))
        let m = Mock()
        let client = try XCTUnwrap(ETradeClient(credentials: c, transport: m))
        let q = try await client.quotes(["BRK.B"])
        XCTAssertEqual(q["BRK.B"]?.price, 10)
        let r = try XCTUnwrap(m.requests.first)
        XCTAssertEqual(r.url?.path, "/v1/market/quote/BRK.B.json")
        let auth = r.value(forHTTPHeaderField: "Authorization") ?? ""
        XCTAssertTrue(auth.hasPrefix("OAuth ")); XCTAssertTrue(auth.contains("oauth_signature=")); XCTAssertTrue(auth.contains("oauth_token=\"test-token"))

        // A token from an earlier day asks for a new sign-in instead of calling E*TRADE.
        c["tokenDay"] = "2000-01-01"
        let stale = try XCTUnwrap(ETradeClient(credentials: c, transport: m))
        do { _ = try await stale.quotes(["AAPL"]); XCTFail("expected a sign-in error") } catch BrokerError.auth {}
        XCTAssertEqual(m.requests.count, 1)
    }

    func testOtherBrokersParse() {
        let t = TradierClient.parseQuotes(json(#"{"quotes":{"quote":{"symbol":"SPY","last":705.29,"prevclose":703.5}}}"#))
        XCTAssertEqual(t["SPY"]?.previousClose, 703.5)
        let s = SchwabClient.parseQuotes(json(#"{"AAPL":{"quote":{"lastPrice":338.65,"closePrice":341.41}},"$SPX":{"quote":{"lastPrice":6900.1,"closePrice":6880}}}"#))
        XCTAssertEqual(s["$SPX"]?.price, 6900.1)
        XCTAssertEqual(SchwabClient.parseCandles(json(#"{"candles":[{"open":1,"high":2,"low":0.5,"close":1.5,"volume":10,"datetime":1765573200000}]}"#)).first?.close, 1.5)
        XCTAssertEqual(SchwabClient.code(from: "https://127.0.0.1/?code=C0.abc%40&session=xyz"), "C0.abc@")
        let sc = SchwabClient.parseChain(json(#"{"underlyingPrice":338.6,"callExpDateMap":{"2026-12-18:6":{"340.0":[{"symbol":"AAPL  261218C00340000","strikePrice":340,"bid":5,"ask":5.2,"volatility":21.5,"totalVolume":3,"openInterest":4}]}},"putExpDateMap":{}}"#),
                                          chartSymbol: "AAPL", expiries: [], expiry: Date(), rate: 0)
        XCTAssertEqual(sc.calls.first?.sourceIV ?? 0, 0.215, accuracy: 1e-9)
        let a = AlpacaClient.parseSnapshots(json(#"{"AAPL":{"latestTrade":{"p":338.6},"prevDailyBar":{"c":341.4}}}"#))
        XCTAssertEqual(a["AAPL"]?.price, 338.6)
        XCTAssertEqual(AlpacaClient.parseBars(json(#"{"bars":[{"t":"2026-12-11T05:00:00Z","o":1,"h":2,"l":1,"c":2,"v":5}]}"#)).count, 1)
        let tt = TastytradeClient.parseQuotes(json(#"{"data":{"items":[{"symbol":"AAPL","last":"338.6","prev-close":"341.4"}]}}"#))
        XCTAssertEqual(tt["AAPL"]?.previousClose, 341.4)
        XCTAssertEqual(TastytradeClient.type("/ESZ6"), "future"); XCTAssertEqual(TastytradeClient.type("AAPL  261218C00340000"), "equity-option")
        let candles = DXLinkCandles.parseCompact(["Candle", ["Candle", "AAPL{=1d}", 1765573200000, 1, 2, 0.5, 1.5, 100,
                                                             "Candle", "AAPL{=1d}", 1765659600000, 1.5, 2.5, 1, 2, 200]] as [Any])
        XCTAssertEqual(candles.count, 2); XCTAssertEqual(candles[1].close, 2)
    }

    func testSymbolsPerBroker() {
        XCTAssertEqual(BrokerHub.brokerSymbol("AAPL", .etrade), "AAPL")
        XCTAssertNil(BrokerHub.brokerSymbol("COINBASE:BTCUSD", .etrade))
        XCTAssertEqual(BrokerHub.brokerSymbol("SPX", .schwab), "$SPX")
        XCTAssertEqual(BrokerHub.brokerSymbol("BRK.B", .tastytrade), "BRK/B")
    }
}
