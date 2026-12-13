import Foundation

// Interactive Brokers through the Client Portal Gateway (IBKR's Web API for individual accounts): the person runs
// IBKR's gateway on this Mac and signs in to it in the browser at https://localhost:5000; Chartizer then reads market
// data from that local gateway. Read-only: only market-data and contract-search endpoints are called (no order or
// account endpoint is written down here, other than /iserver/accounts, which IBKR requires once before snapshots).
// The gateway's certificate is self-signed, so it's trusted for localhost only. Mac only: the gateway runs on the Mac.

struct IBKRClient: BrokerAdapter {
    let broker = BrokerID.ibkr
    let base: String
    let transport: any HTTPTransport

    static let defaultGateway = "https://localhost:5000"

    init?(credentials: BrokerCredentials, transport: any HTTPTransport) {
        guard let g = credentials["gateway"] else { return nil }
        base = g.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/v1/api"
        self.transport = transport is URLSessionTransport ? LocalGatewayTransport() : transport
    }

    private func get(_ path: String, _ q: [String: String] = [:]) async throws -> Any {
        var c = URLComponents(string: base + path)!
        if !q.isEmpty { c.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: c.url!)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Chartizer", forHTTPHeaderField: "User-Agent")
        return try await transport.json(r)
    }
    private func post(_ path: String) async throws -> Any {
        var r = URLRequest(url: URL(string: base + path)!)
        r.httpMethod = "POST"; r.setValue("Chartizer", forHTTPHeaderField: "User-Agent")
        return try await transport.json(r)
    }

    /// Signed in to the gateway in the browser? (Connect checks this once.)
    func checkSignIn() async throws {
        let o = try await get("/iserver/auth/status") as? [String: Any]
        guard o?["authenticated"] as? Bool == true else {
            throw BrokerError.auth("sign in to the gateway at \(base.replacingOccurrences(of: "/v1/api", with: "")) in your browser first")
        }
    }

    /// Keeps the gateway session alive (IBKR ends it after a few minutes without requests), and makes the
    /// /iserver/accounts call IBKR requires before market-data snapshots. At most once a minute.
    private func keepAlive() async {
        guard IBKRSession.shared.due() else { return }
        _ = try? await post("/tickle")
        _ = try? await get("/iserver/accounts")
    }

    /// conid for a Chartizer symbol, through IBKR's contract search; cached a day by SymbolResolver.
    func conid(_ symbol: String) async -> String? {
        guard let i = Instrument.parse(symbol), let key = IBKRTranslator().searchKey(i) else { return nil }
        return await SymbolResolver.shared.resolve(i, with: IBKRTranslator()) { _, _ in
            guard let hits = try? await self.get("/iserver/secdef/search", key) else { return nil }
            return Self.pickConid(hits, secType: key["secType"] ?? "STK")
        }
    }

    /// The first US listing of the right type in a contract-search answer.
    static func pickConid(_ hits: Any, secType: String) -> String? {
        let list = brokerList(hits)
        let typed = list.filter { h in
            secType == "STK" ? (h["description"] as? String).map { !$0.isEmpty } ?? true
                : (h["sections"] as? [[String: Any]])?.contains { $0["secType"] as? String == secType } ?? true
        }
        let us = ["NASDAQ", "NYSE", "ARCA", "AMEX", "BATS", "CBOE"]
        let pick = typed.first { h in us.contains { ((h["description"] as? String) ?? "").uppercased().contains($0) } } ?? typed.first
        guard let c = pick?["conid"] else { return nil }
        if let n = c as? NSNumber { return n.stringValue }
        return (c as? String).flatMap { Int($0) != nil ? $0 : nil }
    }

    func quotes(_ symbols: [String]) async throws -> [String: Quote] {
        await keepAlive()
        var byConid: [String: String] = [:]
        for s in symbols { if let c = await conid(s) { byConid[c] = s } }
        guard !byConid.isEmpty else { return [:] }
        let q = ["conids": byConid.keys.sorted().joined(separator: ","), "fields": "31,7741,7295"]
        var out = Self.parseSnapshot(try await get("/iserver/marketdata/snapshot", q), byConid)
        if out.count < byConid.count {
            // The first snapshot of a contract only subscribes it; the values come on the next call.
            try await Task.sleep(for: .milliseconds(600))
            out.merge(Self.parseSnapshot(try await get("/iserver/marketdata/snapshot", q), byConid)) { a, _ in a }
        }
        return out
    }

    /// Snapshot fields: 31 last, 7741 prior close. Values may carry a letter prefix ("C189.50" closing price,
    /// "H" halted).
    static func parseSnapshot(_ o: Any, _ byConid: [String: String]) -> [String: Quote] {
        var out: [String: Quote] = [:]
        for d in brokerList(o) {
            let c = (d["conid"] as? NSNumber)?.stringValue ?? (d["conid"] as? String) ?? ""
            guard let s = byConid[c], let last = num(d["31"]) else { continue }
            out[s] = Quote(price: last, previousClose: num(d["7741"]) ?? last)
        }
        return out
    }

    static func num(_ a: Any?) -> Double? {
        if let n = a as? NSNumber { return n.doubleValue }
        guard var s = a as? String else { return nil }
        s = s.replacingOccurrences(of: ",", with: "")
        while let f = s.first, f.isLetter { s.removeFirst() }
        return Double(s)
    }

    /// IBKR's history request for a timeframe: bar size, period (under its 1000-bar cap), and the size the bars come in.
    static func historyRequest(_ interval: Interval) -> (bar: String, period: String, minutes: Int?) {
        if interval.isIntraday {
            let m = interval.base(from: [1, 5, 15, 30, 60, 240])
            switch m {
            case 1: return ("1min", "1d", 1)
            case 5: return ("5min", "5d", 5)
            case 15: return ("15min", "10d", 15)
            case 30: return ("30min", "20d", 30)
            case 60: return ("1h", "2m", 60)
            default: return ("4h", "6m", 240)
            }
        }
        if interval.days != nil { return ("1d", "3y", nil) }
        return ("1w", "15y", nil)
    }

    func bars(_ symbol: String, interval: Interval) async throws -> [Bar] {
        await keepAlive()
        guard let c = await conid(symbol) else { return [] }
        let r = Self.historyRequest(interval)
        let o = try await get("/iserver/marketdata/history", ["conid": c, "bar": r.bar, "period": r.period, "outsideRth": "true"])
        let bars = Self.parseHistory(o)
        if interval == .d1 || interval == .w1 || (interval.minutes != nil && interval.minutes == r.minutes) { return bars }
        return resample(bars, to: interval)
    }

    static func parseHistory(_ o: Any) -> [Bar] {
        let data = brokerList((o as? [String: Any])?["data"])
        return data.compactMap { d in
            guard let t = brokerNum(d["t"]), let op = brokerNum(d["o"]), let h = brokerNum(d["h"]),
                  let l = brokerNum(d["l"]), let c = brokerNum(d["c"]) else { return nil }
            return Bar(time: Date(timeIntervalSince1970: t / 1000), open: op, high: h, low: l, close: c, volume: brokerNum(d["v"]) ?? 0)
        }
        .sorted { $0.time < $1.time }
    }
}

/// When the gateway was last kept alive.
final class IBKRSession: @unchecked Sendable {
    static let shared = IBKRSession()
    private let lock = NSLock()
    private var last = Date.distantPast
    func due() -> Bool {
        lock.withLock { () -> Bool in
            guard Date().timeIntervalSince(last) > 55 else { return false }
            last = Date(); return true
        }
    }
}

/// HTTPS to the local gateway: its self-signed certificate is accepted for localhost and 127.0.0.1 only.
struct LocalGatewayTransport: HTTPTransport {
    final class Trust: NSObject, URLSessionDelegate {
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let host = challenge.protectionSpace.host
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  ["localhost", "127.0.0.1", "::1"].contains(host), let t = challenge.protectionSpace.serverTrust
            else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: t))
        }
    }
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15; c.urlCache = nil
        c.httpCookieStorage = HTTPCookieStorage.shared
        return URLSession(configuration: c, delegate: Trust(), delegateQueue: nil)
    }()
    func data(for request: URLRequest) async throws -> (Data, URLResponse) { try await Self.session.data(for: request) }
}
