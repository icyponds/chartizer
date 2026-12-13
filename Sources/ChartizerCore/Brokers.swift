import Foundation
import CryptoKit

// Brokerage accounts as market-data sources (read-only: no order endpoint is ever called or even written down here).
//
// The person connects whichever accounts they have, in Settings → Data sources, and puts them in order. For each
// capability (quotes, chart history, option chains, symbol search) the first connected broker that has it and carries
// the symbol serves it; when none does, or a request fails, Yahoo does, and the chart says which source served what.
// Keys and tokens live only in the Keychain (one item per broker), never in settings files or the repository.

enum BrokerID: String, CaseIterable, Codable, Sendable, Identifiable {
    case etrade, tastytrade, schwab, tradier, alpaca, ibkr
    var id: String { rawValue }

    /// The brokers this device can use: IBKR's gateway runs on a Mac, so the iPhone has the others.
    static var available: [BrokerID] {
        #if os(iOS)
        allCases.filter { $0 != .ibkr }
        #else
        allCases
        #endif
    }

    var title: String {
        switch self {
        case .etrade: "E*TRADE"
        case .tastytrade: "tastytrade"
        case .schwab: "Schwab"
        case .tradier: "Tradier"
        case .alpaca: "Alpaca"
        case .ibkr: "Interactive Brokers"
        }
    }

    var translator: any SymbolTranslator {
        switch self {
        case .etrade: RuleTranslator.etrade
        case .tastytrade: RuleTranslator.tastytrade
        case .schwab: RuleTranslator.schwab
        case .tradier: RuleTranslator.tradier
        case .alpaca: RuleTranslator.alpaca
        case .ibkr: IBKRTranslator()
        }
    }

    /// What this broker's market-data API offers.
    var capabilities: Set<BrokerCapability> {
        switch self {
        case .etrade: [.quotes, .options, .search]          // no candle history: charts come from Yahoo
        case .tastytrade, .schwab, .tradier: [.quotes, .bars, .options, .search]
        case .alpaca, .ibkr: [.quotes, .bars]
        }
    }

    /// One line for Settings: what the person needs and what they get.
    var blurb: String {
        switch self {
        case .etrade: "Real-time quotes and option chains with greeks (accept E*TRADE's real-time market data agreement; otherwise quotes are delayed). No chart history: charts stay on Yahoo. Sign in again each day."
        case .tastytrade: "Quotes, chart history, options, futures. Needs a funded account and a personal OAuth client (read scope)."
        case .schwab: "Real-time quotes, long chart history, options. Schwab asks you to sign in again every 7 days."
        case .tradier: "Real-time quotes, chart history and options with a Tradier brokerage account's API token."
        case .alpaca: "Free account: IEX real-time quotes (about 2–3 % of volume) and history; full market data is a paid plan."
        case .ibkr: "Quotes and chart history through IBKR's Client Portal Gateway, running on this Mac (IBKR Pro, with your market-data subscriptions)."
        }
    }

    /// How to get access, step by step (the ⓘ next to each broker).
    var setupSteps: [String] {
        switch self {
        case .etrade: [
            "Sign in at E*TRADE's developer site and request a consumer key and secret (a sandbox key comes first; ask for a production key to see real data).",
            "On etrade.com, accept the real-time market data agreement (otherwise quotes are delayed).",
            "Paste the key and secret here (tick Sandbox for sandbox keys), click Sign in, approve on E*TRADE's page and paste the code it shows.",
            "Sign in again each day: E*TRADE ends the session at midnight Eastern.",
        ]
        case .tastytrade: [
            "On my.tastytrade.com, open your profile's API page and turn on API access (needs a funded account).",
            "Create an OAuth application for personal use with the read scope, and copy its client secret.",
            "Click Create Grant to get a refresh token.",
            "Paste the client secret and the refresh token here and click Connect. It stays connected until you revoke the grant.",
        ]
        case .schwab: [
            "Register at Schwab's developer portal with your Schwab login and create an app with the Market Data product; set its callback URL to https://127.0.0.1.",
            "Wait until the app's status is Ready For Use (Schwab reviews it, usually within a few days).",
            "Paste the app key and secret here, click Sign in, approve in Schwab's page, then copy the address the browser ends on (it fails to load; that's expected) and paste it.",
            "Sign in again every 7 days: Schwab's refresh token lasts a week.",
        ]
        case .tradier: [
            "Open a Tradier brokerage account (the free sandbox has delayed data only).",
            "In Tradier's dashboard, open Settings → API Access and copy the account's access token.",
            "Paste it here and click Connect. The token doesn't expire until you regenerate it.",
        ]
        case .alpaca: [
            "Sign up at Alpaca (a free paper-trading account is enough for market data).",
            "In the dashboard, generate API keys and copy the key ID and the secret (shown once).",
            "Paste both here. Tick Paid plan only with Alpaca's paid market-data plan (full SIP feed); the free plan is IEX.",
        ]
        case .ibkr: [
            "Have an IBKR Pro account with the market-data subscriptions you want (data follows your IBKR subscriptions).",
            "Download IBKR's Client Portal Gateway (needs Java), unzip it and start it in Terminal: bin/run.sh root/conf.yaml",
            "Open https://localhost:5000 in your browser, accept the certificate warning, and sign in with your IBKR login (and two-factor).",
            "Click Connect here. If the gateway signs out (after IBKR's nightly reset or a sign-in elsewhere), sign in again in the browser.",
        ]
        }
    }

    /// Where to start (opened in the browser).
    var setupURL: URL {
        switch self {
        case .etrade: URL(string: "https://developer.etrade.com/getting-started")!
        case .tastytrade: URL(string: "https://developer.tastytrade.com")!
        case .schwab: URL(string: "https://developer.schwab.com")!
        case .tradier: URL(string: "https://dash.tradier.com/settings/api")!
        case .alpaca: URL(string: "https://app.alpaca.markets")!
        case .ibkr: URL(string: "https://www.interactivebrokers.com/campus/ibkr-api-page/cpapi-v1/")!
        }
    }

    /// No adapter has been run against a live account yet: only against the documented API and recorded responses.
    var testedLive: Bool { false }
}

enum BrokerCapability: String, CaseIterable, Codable, Sendable {
    case quotes, bars, options, search
    var title: String {
        switch self { case .quotes: "quotes"; case .bars: "chart history"; case .options: "option chains"; case .search: "symbol search" }
    }
}

enum BrokerStatus: Equatable, Sendable {
    case notSetUp
    case connected(until: Date?)
    case needsSignIn(String)
    case failed(String)

    var label: String {
        switch self {
        case .notSetUp: return "Not connected"
        case .connected(let d):
            guard let d else { return "Connected" }
            return "Connected until " + d.formatted(date: .omitted, time: .shortened)
        case .needsSignIn(let why): return "Sign in again: " + why
        case .failed(let why): return "Error: " + why
        }
    }
    var isConnected: Bool { if case .connected = self { return true }; return false }
}

enum BrokerError: LocalizedError {
    case unsupported, notConnected, auth(String), http(Int, String), bad(String)
    var errorDescription: String? {
        switch self {
        case .unsupported: "Not offered by this broker"
        case .notConnected: "Not connected"
        case .auth(let s): s
        case .http(let c, let s): "HTTP \(c)" + (s.isEmpty ? "" : ": \(s)")
        case .bad(let s): s
        }
    }
}

// MARK: - Keychain-held credentials

/// Where broker secrets are kept: the Keychain in the app; tests swap in memory (`BrokerSecrets.store`), so a test never
/// reads or writes a Keychain item.
protocol SecretStore: AnyObject, Sendable {
    func read(_ key: String) -> String?
    func write(_ key: String, _ value: String)
}

final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    func read(_ key: String) -> String? { Keychain.read(key) }
    func write(_ key: String, _ value: String) { Keychain.write(key, value) }
}

/// Tests' store: a dictionary.
final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    init(_ items: [String: String] = [:]) { self.items = items }
    func read(_ key: String) -> String? { lock.withLock { items[key] } }
    func write(_ key: String, _ value: String) { lock.withLock { items[key] = value.isEmpty ? nil : value } }
}

enum BrokerSecrets {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: any SecretStore = KeychainSecretStore()
    static var store: any SecretStore {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

/// Everything a broker needs to sign requests, stored as one Keychain item ("broker.<id>"). Free-form keys because each
/// broker has its own (consumer key and secret, OAuth tokens, an API token…).
struct BrokerCredentials: Codable, Sendable, Equatable {
    var values: [String: String] = [:]
    subscript(_ k: String) -> String? {
        get { values[k].flatMap { $0.isEmpty ? nil : $0 } }
        set { values[k] = newValue }
    }

    static func load(_ b: BrokerID) -> BrokerCredentials {
        guard let s = BrokerSecrets.store.read("broker.\(b.rawValue)"), let d = s.data(using: .utf8),
              let c = try? JSONDecoder().decode(BrokerCredentials.self, from: d) else { return BrokerCredentials() }
        return c
    }
    func save(_ b: BrokerID) {
        let s = (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        BrokerSecrets.store.write("broker.\(b.rawValue)", values.isEmpty ? "" : s)
    }
}

// MARK: - HTTP (injectable for tests)

protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionTransport: HTTPTransport {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.urlCache = nil
        return URLSession(configuration: c)
    }()
    func data(for request: URLRequest) async throws -> (Data, URLResponse) { try await Self.session.data(for: request) }
}

extension HTTPTransport {
    /// JSON body of a 2xx response; 401 becomes an auth error so the hub can ask for a new sign-in.
    func json(_ req: URLRequest) async throws -> Any {
        let (d, r) = try await data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw BrokerError.auth("the broker refused the sign-in (401)") }
        guard (200..<300).contains(code) else {
            throw BrokerError.http(code, String(decoding: d.prefix(200), as: UTF8.self))
        }
        if d.isEmpty { return [String: Any]() }
        return try JSONSerialization.jsonObject(with: d)
    }
    func text(_ req: URLRequest) async throws -> String {
        let (d, r) = try await data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw BrokerError.auth("the broker refused the sign-in (401)") }
        guard (200..<300).contains(code) else { throw BrokerError.http(code, String(decoding: d.prefix(200), as: UTF8.self)) }
        return String(decoding: d, as: UTF8.self)
    }
}

func brokerNum(_ a: Any?) -> Double? {
    if let n = a as? NSNumber { return n.doubleValue }
    if let s = a as? String { return Double(s) }
    return nil
}

/// A single object where an array is expected (several brokers do that for one result).
func brokerList(_ a: Any?) -> [[String: Any]] {
    if let l = a as? [[String: Any]] { return l }
    if let o = a as? [String: Any] { return [o] }
    return []
}

// MARK: - OAuth 1.0a (E*TRADE)

/// RFC 5849 HMAC-SHA1 request signing.
enum OAuth1 {
    /// RFC 3986 unreserved characters stay; everything else is percent-encoded.
    static func encode(_ s: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    /// The Authorization header for a request. `extra` holds oauth_* parameters beyond the standard ones
    /// (oauth_callback, oauth_verifier); `params` the query or form parameters, which are signed too.
    static func header(method: String, url: URL, params: [String: String] = [:], consumerKey: String, consumerSecret: String,
                       token: String? = nil, tokenSecret: String? = nil, extra: [String: String] = [:],
                       nonce: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                       timestamp: Int = Int(Date().timeIntervalSince1970)) -> String {
        var oauth: [String: String] = ["oauth_consumer_key": consumerKey, "oauth_nonce": nonce,
                                       "oauth_signature_method": "HMAC-SHA1", "oauth_timestamp": String(timestamp),
                                       "oauth_version": "1.0"]
        if let token { oauth["oauth_token"] = token }
        oauth.merge(extra) { _, b in b }
        let sig = signature(method: method, url: url, params: params.merging(oauth) { a, _ in a },
                            consumerSecret: consumerSecret, tokenSecret: tokenSecret)
        oauth["oauth_signature"] = sig
        return "OAuth realm=\"\"," + oauth.sorted { $0.key < $1.key }.map { "\($0.key)=\"\(encode($0.value))\"" }.joined(separator: ",")
    }

    static func signature(method: String, url: URL, params: [String: String], consumerSecret: String, tokenSecret: String?) -> String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        var all = params
        for q in c.queryItems ?? [] { all[q.name] = q.value ?? "" }
        c.query = nil; c.fragment = nil
        let base = c.url!.absoluteString
        let pairs: [String] = all.map { (k: String, v: String) -> String in encode(k) + "=" + encode(v) }
        let paramString = pairs.sorted().joined(separator: "&")
        let text = [method.uppercased(), encode(base), encode(paramString)].joined(separator: "&")
        let key = encode(consumerSecret) + "&" + encode(tokenSecret ?? "")
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(key.utf8)))
        return Data(mac).base64EncodedString()
    }

    /// "oauth_token=…&oauth_token_secret=…" → dictionary.
    static func form(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in s.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { out[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
        }
        return out
    }
}

// MARK: - Adapters

protocol BrokerAdapter: Sendable {
    var broker: BrokerID { get }
    /// Quotes by broker symbol (the hub translates Chartizer symbols first).
    func quotes(_ symbols: [String]) async throws -> [String: Quote]
    func bars(_ symbol: String, interval: Interval) async throws -> [Bar]
    func optionChain(underlying: String, chartSymbol: String, expiry: Date?, rate: Double) async throws -> OptionChain
    func search(_ query: String) async throws -> [SearchHit]
}

extension BrokerAdapter {
    func bars(_ symbol: String, interval: Interval) async throws -> [Bar] { throw BrokerError.unsupported }
    func optionChain(underlying: String, chartSymbol: String, expiry: Date?, rate: Double) async throws -> OptionChain { throw BrokerError.unsupported }
    func search(_ query: String) async throws -> [SearchHit] { throw BrokerError.unsupported }
}

// MARK: - Hub: order, status, routing

/// The connected brokers, their order and status, and which source served what (for the chart's source label).
final class BrokerHub: @unchecked Sendable {
    static let shared = BrokerHub()
    static let changed = Notification.Name("BrokerHubChanged")
    /// Order, on / off, a new connection or a disconnection: data should be loaded again.
    static let configChanged = Notification.Name("BrokerHubConfigChanged")
    private let lock = NSLock()
    private var statuses: [BrokerID: BrokerStatus] = [:]
    private var served: [String: [BrokerCapability: String]] = [:]
    /// Tests swap the network.
    var transport: any HTTPTransport = URLSessionTransport()

    // Order and on / off: prefs.json "data.sources" (synced with the other preferences), default Defaults.dataSources.
    var order: [BrokerID] {
        get {
            var o = LocalPrefs.shared.strings("data.sources").compactMap(BrokerID.init(rawValue:))
            for b in BrokerID.allCases where !o.contains(b) { o.append(b) }
            return o
        }
        set { LocalPrefs.shared.set(newValue.map(\.rawValue), forKey: "data.sources"); notify(config: true) }
    }
    var disabled: Set<BrokerID> {
        get { Set(LocalPrefs.shared.strings("data.sources.off").compactMap(BrokerID.init(rawValue:))) }
        set { LocalPrefs.shared.set(newValue.isEmpty ? nil : newValue.map(\.rawValue).sorted(), forKey: "data.sources.off"); notify(config: true) }
    }

    func status(_ b: BrokerID) -> BrokerStatus {
        if let s = lock.withLock({ statuses[b] }) { return s }
        return adapter(b) == nil ? .notSetUp : .connected(until: nil)
    }
    func setStatus(_ b: BrokerID, _ s: BrokerStatus) {
        let (changed, wasConnected) = lock.withLock { () -> (Bool, Bool) in
            let old = statuses[b]; statuses[b] = s; return (old != s, old?.isConnected ?? false)
        }
        if changed { notify(config: s.isConnected && !wasConnected) }
    }

    /// The adapter for a broker with credentials on this device, else nil.
    func adapter(_ b: BrokerID) -> (any BrokerAdapter)? {
        Self.makeAdapter(b, credentials: BrokerCredentials.load(b), transport: transport)
    }

    /// The adapter for given credentials (tests pass fake ones and a recording transport).
    static func makeAdapter(_ b: BrokerID, credentials c: BrokerCredentials, transport: any HTTPTransport) -> (any BrokerAdapter)? {
        switch b {
        case .etrade: return ETradeClient(credentials: c, transport: transport)
        case .tastytrade: return TastytradeClient(credentials: c, transport: transport)
        case .schwab: return SchwabClient(credentials: c, transport: transport)
        case .tradier: return TradierClient(credentials: c, transport: transport)
        case .alpaca: return AlpacaClient(credentials: c, transport: transport)
        case .ibkr:
            #if os(iOS)
            return nil
            #else
            return IBKRClient(credentials: c, transport: transport)
            #endif
        }
    }

    /// Connected, switched-on brokers offering `cap`, in the person's order.
    func active(_ cap: BrokerCapability) -> [any BrokerAdapter] {
        let off = disabled
        return order.filter { !off.contains($0) && $0.capabilities.contains(cap) }.compactMap { b in
            if case .needsSignIn = status(b) { return nil }
            return adapter(b)
        }
    }

    func record(_ symbol: String, _ cap: BrokerCapability, _ source: String) {
        let changed = lock.withLock { () -> Bool in
            let c = served[symbol.uppercased()]?[cap] != source
            served[symbol.uppercased(), default: [:]][cap] = source
            return c
        }
        if changed { notify() }
    }
    func sources(_ symbol: String) -> [BrokerCapability: String] { lock.withLock { served[symbol.uppercased()] ?? [:] } }

    /// A failed request: a refused sign-in asks for a new one; anything else is shown and the next source is tried.
    func failed(_ b: BrokerID, _ e: Error) {
        if case BrokerError.auth(let why) = e { setStatus(b, .needsSignIn(why)) }
        else if case BrokerError.unsupported = e {} else { setStatus(b, .failed(e.localizedDescription)) }
    }

    func disconnect(_ b: BrokerID) {
        BrokerCredentials().save(b)
        lock.withLock { statuses[b] = nil }
        notify(config: true)
    }

    private func notify(config: Bool = false) {
        Task { @MainActor in
            NotificationCenter.default.post(name: Self.changed, object: nil)
            if config { NotificationCenter.default.post(name: Self.configChanged, object: nil) }
        }
    }

    /// The broker's symbol for a Chartizer symbol, or nil when it doesn't carry it.
    static func brokerSymbol(_ s: String, _ b: BrokerID) -> String? {
        guard let i = Instrument.parse(s) else { return nil }
        // IBKR: the adapter looks up the conid itself; US stocks, ETFs and indices only.
        if b == .ibkr { return [.equity, .index].contains(i.assetClass) && Instrument.homeVenues.contains(i.venue ?? "US") ? s : nil }
        return b.translator.symbol(for: i)
    }
}

/// Stocks, ETFs, indices and options: brokers first, in order, per capability; Yahoo (`fallback`) for the rest.
struct BrokerFirstProvider: DataProvider {
    let fallback: DataProvider
    var hub: BrokerHub { .shared }

    func quotes(symbols: [String]) async throws -> [String: Quote] {
        var left = symbols, out: [String: Quote] = [:]
        for a in hub.active(.quotes) where !left.isEmpty {
            var map: [String: String] = [:]          // broker symbol -> chart symbol
            for s in left { if let b = BrokerHub.brokerSymbol(s, a.broker) { map[b] = s } }
            guard !map.isEmpty else { continue }
            do {
                let q = try await a.quotes(Array(map.keys))
                if !q.isEmpty, case .failed = hub.status(a.broker) { hub.setStatus(a.broker, .connected(until: nil)) }
                for (b, v) in q { if let s = map[b] { out[s] = v; hub.record(s, .quotes, a.broker.title) } }
                left.removeAll { out[$0] != nil }
            } catch { hub.failed(a.broker, error) }
        }
        if !left.isEmpty {
            let q = try await fallback.quotes(symbols: left)
            for (s, v) in q { out[s] = v }
            if !hub.active(.quotes).isEmpty { for s in q.keys { hub.record(s, .quotes, "Yahoo") } }
        }
        return out
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        for a in hub.active(.bars) {
            guard let b = BrokerHub.brokerSymbol(symbol, a.broker) else { continue }
            do {
                let bars = try await a.bars(b, interval: interval)
                if !bars.isEmpty { hub.record(symbol, .bars, a.broker.title); return bars }
            } catch { hub.failed(a.broker, error) }
        }
        let bars = try await fallback.bars(symbol: symbol, interval: interval)
        if !hub.active(.quotes).isEmpty || !hub.active(.bars).isEmpty { hub.record(symbol, .bars, "Yahoo") }
        return bars
    }

    func events(symbol: String) async throws -> [ChartEvent] { try await fallback.events(symbol: symbol) }
}

extension BrokerHub {
    /// "Quotes: E*TRADE · chart history: Yahoo", for the chart's source label; nil when no broker is involved.
    func label(_ symbol: String) -> String? {
        let s = sources(symbol)
        guard let q = s[.quotes] ?? s[.bars] else { return nil }
        let h = s[.bars] ?? "Yahoo"
        return q == h ? q : "\(q) quotes · \(h) history"
    }

    /// The option chain from the first connected broker that has one for this symbol.
    func optionChain(_ symbol: String, expiry: Date?, rate: Double) async -> OptionChain? {
        for a in active(.options) {
            guard let u = Self.brokerSymbol(symbol, a.broker) else { continue }
            do {
                var c = try await a.optionChain(underlying: u, chartSymbol: symbol, expiry: expiry, rate: rate)
                guard !c.calls.isEmpty || !c.puts.isEmpty else { continue }
                c.price()
                record(symbol, .options, a.broker.title)
                return c
            } catch { failed(a.broker, error) }
        }
        return nil
    }

    func search(_ q: String) async -> [SearchHit] {
        for a in active(.search) {
            if let hits = try? await a.search(q), !hits.isEmpty { return hits }
        }
        return []
    }
}
