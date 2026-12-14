import Foundation

// Brokers with OAuth 2: Schwab (browser sign-in, pasted redirect address, 7-day refresh) and tastytrade (a personal
// OAuth client's refresh token, which doesn't expire). Read-only scopes and endpoints only. The core builds the token
// requests and reads the answers (swift_broker.rs); this file keeps the Keychain writes, the browser page and the
// websocket for tastytrade's DXLink candles. Untested with a live account: written against each API's reference and
// recorded responses (BrokerRecordTests).

// MARK: - Schwab

/// Charles Schwab Trader API (Individual), market data only. The person registers an app at developer.schwab.com with
/// the callback https://127.0.0.1 and enters its key and secret; signing in opens Schwab's page, which ends on an
/// address starting https://127.0.0.1/?code=… that the browser can't open: the person pastes that address back. The
/// refresh token lasts 7 days; after that Chartizer asks for a new sign-in and uses Yahoo meanwhile.
enum SchwabClient {
    static let callback = "https://127.0.0.1"

    static func authorizeURL(appKey: String) -> URL {
        var c = URLComponents(string: "https://api.schwabapi.com/v1/oauth/authorize")!
        c.queryItems = [URLQueryItem(name: "client_id", value: appKey), URLQueryItem(name: "redirect_uri", value: callback),
                        URLQueryItem(name: "response_type", value: "code")]
        return c.url!
    }

    /// Sign-in, step 2: the pasted redirect address → refresh token (7 days, saved) and access token (30 minutes, kept
    /// in the core's memory).
    static func finishSignIn(appKey: String, appSecret: String, pasted: String, transport: any HTTPTransport = URLSessionTransport()) async throws {
        let r = try await RustBroker.run("brokerSchwabFinish", ["appKey": appKey, "appSecret": appSecret, "pasted": pasted], transport: transport)
        var c = BrokerCredentials()
        c["appKey"] = appKey; c["appSecret"] = appSecret; c["refreshToken"] = r["refreshToken"] as? String
        c["refreshIssued"] = r["refreshIssued"] as? String
        c.save(.schwab)
        let until = (r["until"] as? NSNumber)?.doubleValue ?? Date().addingTimeInterval(7 * 86400).timeIntervalSince1970
        BrokerHub.shared.setStatus(.schwab, .connected(until: Date(timeIntervalSince1970: until)))
    }
}

// MARK: - tastytrade

/// tastytrade (funded account): a personal OAuth client made in my.tastytrade.com (Manage → API → OAuth Applications)
/// with the read scope only, and a refresh token from its "Create Grant" button; refresh tokens don't expire. Quotes
/// and option prices from the REST market-data endpoint; chart history from DXLink candles over a websocket.
enum TastytradeClient {
    /// Checks a client secret and refresh token by getting an access token, then saves them.
    static func connect(clientSecret: String, refreshToken: String, transport: any HTTPTransport = URLSessionTransport()) async throws {
        let r = try await RustBroker.run("brokerTastyConnect", ["clientSecret": clientSecret, "refreshToken": refreshToken], transport: transport)
        var c = BrokerCredentials()
        for (k, v) in (r["credential"] as? [String: String]) ?? [:] { c[k] = v }
        c.save(.tastytrade)
        BrokerHub.shared.setStatus(.tastytrade, .connected(until: nil))
    }
}

// MARK: - DXLink candles (tastytrade's market-data websocket)

/// Opens a DXLink session, sends the core's messages (setup, auth, channel, subscription), collects the FEED_DATA
/// messages until a second passes without new ones (or 20 seconds), and closes. The core reads the candles.
enum DXLinkCandles {
    static func fetch(url: URL, messages: [String]) async throws -> [String] {
        let ws = URLSessionTransport.session.webSocketTask(with: url)
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        for m in messages { try await ws.send(.string(m)) }
        var feed: [String] = []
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
            guard let msg else { if !feed.isEmpty && Date().timeIntervalSince(lastData) > 1 { break }; continue }
            guard case .string(let s) = msg, let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { continue }
            if o["type"] as? String == "AUTH_STATE", o["state"] as? String == "UNAUTHORIZED", feed.isEmpty, Date() > deadline.addingTimeInterval(-15) {
                throw BrokerError.auth("DXLink refused the quote token")
            }
            guard o["type"] as? String == "FEED_DATA" else { continue }
            feed.append(s)
            lastData = Date()
        }
        return feed
    }
}
