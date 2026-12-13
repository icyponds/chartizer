import Foundation
import ChartizerFFI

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

    /// Titles, texts, capabilities and addresses: the core's (`BrokerId` in chartizer_data::broker, the Mac's wording).
    private var info: [String: Any] { RustBroker.info[rawValue] ?? [:] }
    var title: String { info["title"] as? String ?? rawValue }

    /// What this broker's market-data API offers.
    var capabilities: Set<BrokerCapability> {
        Set(((info["capabilities"] as? [String]) ?? []).compactMap { (s: String) -> BrokerCapability? in BrokerCapability(rawValue: s) })
    }

    /// One line for Settings: what the person needs and what they get.
    var blurb: String { info["blurb"] as? String ?? "" }

    /// How to get access, step by step (the ⓘ next to each broker).
    var setupSteps: [String] { info["steps"] as? [String] ?? [] }

    /// Where to start (opened in the browser).
    var setupURL: URL { URL(string: info["url"] as? String ?? "https://example.invalid")! }

    /// No adapter has been run against a live account yet: only against the documented API and recorded responses.
    var testedLive: Bool { info["testedLive"] as? Bool ?? false }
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
        #if os(iOS)
        if b == .ibkr { return nil }
        #endif
        return RustBrokerClient(b, credentials: c, transport: transport)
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
        RustBroker.forget(b)
        lock.withLock { statuses[b] = nil }
        notify(config: true)
    }

    private func notify(config: Bool = false) {
        Task { @MainActor in
            NotificationCenter.default.post(name: Self.changed, object: nil)
            if config { NotificationCenter.default.post(name: Self.configChanged, object: nil) }
        }
    }

    /// The broker's symbol for a Chartizer symbol, or nil when it doesn't carry it (the core's rules; IBKR: US stocks,
    /// ETFs and indices, looked up by conid in the adapter).
    static func brokerSymbol(_ s: String, _ b: BrokerID) -> String? {
        RustCore.call("brokerSymbol", ["broker": b.rawValue, "symbol": s, "now": Date().timeIntervalSince1970])?["symbol"] as? String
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

// MARK: - The core's adapters (swift_broker.rs)

/// Brokers run in the Rust core: it builds every request and reads every answer; this shell sends the requests with
/// URLSession (or a test's transport) and keeps the Keychain, the browser and the paste-back screen. The core's calls
/// block while a request is out, so they run on a queue of their own, never on Swift's cooperative threads; each request
/// is answered there through the call's transport.
enum RustBroker {
    static let queue = DispatchQueue(label: "chartizer.broker", qos: .userInitiated, attributes: .concurrent)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var transports: [Int: any HTTPTransport] = [:]
    nonisolated(unsafe) private static var nextID = 0
    /// Tests replay a recording made at a given time.
    nonisolated(unsafe) static var nowOverride: Double?

    private static let installed: Bool = {
        cz_broker_set_http(brokerHTTPCallback)
        return true
    }()

    static func transport(_ id: Int) -> (any HTTPTransport)? { lock.withLock { transports[id] } }

    /// A broker call through the core with this transport.
    static func call(_ fn: String, _ args: [String: Any], transport: any HTTPTransport) async -> [String: Any]? {
        _ = installed
        let id = lock.withLock { () -> Int in nextID += 1; transports[nextID] = transport; return nextID }
        defer { lock.withLock { transports[id] = nil } }
        var a = args
        a["call"] = id
        if a["now"] == nil { a["now"] = lock.withLock { nowOverride } ?? Date().timeIntervalSince1970 }
        let req = a
        return await withCheckedContinuation { (cont: CheckedContinuation<[String: Any]?, Never>) in
            queue.async { cont.resume(returning: RustCore.call(fn, req)) }
        }
    }

    /// Titles, texts and capabilities by broker id.
    static let info: [String: [String: Any]] = {
        let list = (RustCore.call("brokerInfo", [:])?["brokers"] as? [[String: Any]]) ?? []
        var out: [String: [String: Any]] = [:]
        for b in list { if let id = b["id"] as? String { out[id] = b } }
        return out
    }()

    static func usable(_ b: BrokerID, _ c: BrokerCredentials) -> Bool {
        RustCore.call("brokerUsable", ["broker": b.rawValue, "credential": c.values])?["usable"] as? Bool ?? false
    }

    /// Drops a broker's in-memory access tokens (disconnect).
    static func forget(_ b: BrokerID) { _ = RustCore.call("brokerForget", ["broker": b.rawValue]) }

    static func error(_ e: [String: Any]) -> Error {
        let text = e["text"] as? String ?? ""
        switch e["kind"] as? String {
        case "auth": return BrokerError.auth(text)
        case "http": return BrokerError.http((e["code"] as? NSNumber)?.intValue ?? 0, text)
        case "unsupported": return BrokerError.unsupported
        case "notConnected": return BrokerError.notConnected
        case "network": return TransportFailure(text: text)
        default: return BrokerError.bad(text)
        }
    }

    /// Runs a call and turns a broker error into a thrown one.
    static func run(_ fn: String, _ args: [String: Any], transport: any HTTPTransport) async throws -> [String: Any] {
        guard let r = await call(fn, args, transport: transport) else { throw BrokerError.bad("The broker call failed") }
        if let e = r["brokerError"] as? [String: Any] { throw error(e) }
        return r
    }
}

/// A request that got no answer (network, TLS): its own words.
struct TransportFailure: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// Sends one of the core's requests (JSON) through the call's transport and answers `{"status","body"}` or `{"error"}`
/// in a malloc'd string (the core frees it). Runs on RustBroker.queue; waits for the transport.
private let brokerHTTPCallback: @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? = { p in
    func answer(_ o: [String: Any]) -> UnsafeMutablePointer<CChar>? {
        let d = (try? JSONSerialization.data(withJSONObject: o)) ?? Data(#"{"error":"answer"}"#.utf8)
        return strdup(String(decoding: d, as: UTF8.self))
    }
    guard let p, let req = (try? JSONSerialization.jsonObject(with: Data(bytes: p, count: strlen(p)))) as? [String: Any],
          let urlText = req["url"] as? String, let url = URL(string: urlText) else { return answer(["error": "bad request"]) }
    let transport = RustBroker.transport((req["call"] as? NSNumber)?.intValue ?? -1) ?? URLSessionTransport()
    var r = URLRequest(url: url)
    r.httpMethod = req["method"] as? String ?? "GET"
    for h in (req["headers"] as? [[String]]) ?? [] where h.count == 2 { r.setValue(h[1], forHTTPHeaderField: h[0]) }
    if let b = req["body"] as? String { r.httpBody = Data(b.utf8) }
    final class Box: @unchecked Sendable { var value: [String: Any] = ["error": "no answer"] }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    let request = r
    Task.detached {
        do {
            let (d, resp) = try await transport.data(for: request)
            box.value = ["status": (resp as? HTTPURLResponse)?.statusCode ?? 0, "body": String(decoding: d, as: UTF8.self)]
        } catch {
            box.value = ["error": error.localizedDescription]
        }
        done.signal()
    }
    done.wait()
    return answer(box.value)
}

/// One adapter for every broker: the core's.
struct RustBrokerClient: BrokerAdapter {
    let broker: BrokerID
    let credentials: BrokerCredentials
    let transport: any HTTPTransport

    init?(_ b: BrokerID, credentials c: BrokerCredentials, transport t: any HTTPTransport) {
        var c = c
        // Also picks up the Tradier token saved by earlier versions (Keychain item "tradier").
        if b == .tradier, c["token"] == nil, let legacy = BrokerSecrets.store.read("tradier"), !legacy.isEmpty { c["token"] = legacy }
        guard RustBroker.usable(b, c) else { return nil }
        broker = b; credentials = c
        transport = b == .ibkr && t is URLSessionTransport ? LocalGatewayTransport() : t
    }

    private func run(_ fn: String, _ args: [String: Any]) async throws -> [String: Any] {
        var a = args
        a["broker"] = broker.rawValue
        a["credential"] = credentials.values
        guard let r = await RustBroker.call(fn, a, transport: transport) else { throw BrokerError.bad("The broker call failed") }
        // E*TRADE: the last use, saved in the Keychain when the core says so (only for the token still saved).
        if let t = r["saveLastUse"] as? String {
            var c = BrokerCredentials.load(broker)
            if c["token"] == credentials["token"] { c["lastUse"] = t; c.save(broker) }
        }
        if let e = r["brokerError"] as? [String: Any] { throw RustBroker.error(e) }
        return r
    }

    func quotes(_ symbols: [String]) async throws -> [String: Quote] {
        let r = try await run("brokerQuotes", ["symbols": symbols])
        var out: [String: Quote] = [:]
        for (s, v) in (r["quotes"] as? [String: [String: Any]]) ?? [:] {
            guard let p = RustCore.num(v["p"]), let c = RustCore.num(v["c"]) else { continue }
            out[s] = Quote(price: p, previousClose: c, ext: RustCore.num(v["x"]), extLabel: v["xl"] as? String)
        }
        return out
    }

    func bars(_ symbol: String, interval: Interval) async throws -> [Bar] {
        guard broker.capabilities.contains(.bars) else { throw BrokerError.unsupported }
        if broker == .tastytrade {
            // DXLink: the core gives the address and the messages; the websocket stays here.
            let plan = try await run("brokerDxlinkPlan", ["symbol": symbol, "interval": interval.rawValue])
            guard let u = (plan["url"] as? String).flatMap(URL.init(string:)), let msgs = plan["messages"] as? [String] else {
                throw BrokerError.bad("No DXLink token")
            }
            let texts = try await DXLinkCandles.fetch(url: u, messages: msgs)
            let r = try await run("brokerDxlinkBars", ["messages": texts, "interval": interval.rawValue])
            return RustCore.bars(r["bars"]) ?? []
        }
        let r = try await run("brokerBars", ["symbol": symbol, "interval": interval.rawValue])
        return RustCore.bars(r["bars"]) ?? []
    }

    func optionChain(underlying: String, chartSymbol: String, expiry: Date?, rate: Double) async throws -> OptionChain {
        guard broker.capabilities.contains(.options) else { throw BrokerError.unsupported }
        var a: [String: Any] = ["underlying": underlying, "chartSymbol": chartSymbol, "rate": rate]
        if let expiry { a["expiry"] = expiry.timeIntervalSince1970 }
        let r = try await run("brokerChain", a)
        guard let c = r["chain"] as? [String: Any] else { throw BrokerError.bad("No chain") }
        func contract(_ d: [String: Any]) -> OptionContract? {
            guard let id = d["id"] as? String, let k = RustCore.num(d["strike"]), let e = RustCore.num(d["expiry"]) else { return nil }
            return OptionContract(id: id, right: (d["right"] as? String) == "C" ? .call : .put, strike: k,
                                  expiry: Date(timeIntervalSince1970: e), bid: RustCore.num(d["bid"]), ask: RustCore.num(d["ask"]),
                                  last: RustCore.num(d["last"]), change: RustCore.num(d["change"]),
                                  volume: (d["volume"] as? NSNumber)?.intValue, openInterest: (d["openInterest"] as? NSNumber)?.intValue,
                                  sourceIV: RustCore.num(d["sourceIV"]))
        }
        let calls = ((c["calls"] as? [[String: Any]]) ?? []).compactMap(contract)
        let puts = ((c["puts"] as? [[String: Any]]) ?? []).compactMap(contract)
        let expiries = ((c["expiries"] as? [Any]) ?? []).compactMap { (x: Any) -> Date? in RustCore.num(x).map { Date(timeIntervalSince1970: $0) } }
        return OptionChain(symbol: c["symbol"] as? String ?? chartSymbol, underlying: RustCore.num(c["underlying"]) ?? 0,
                           expiries: expiries, expiry: Date(timeIntervalSince1970: RustCore.num(c["expiry"]) ?? 0),
                           calls: calls, puts: puts, source: c["source"] as? String ?? broker.title, asOf: Date(), rate: rate,
                           yield: 0, model: .bsm, multiplier: RustCore.num(c["multiplier"]) ?? 100)
    }

    func search(_ query: String) async throws -> [SearchHit] {
        guard broker.capabilities.contains(.search) else { throw BrokerError.unsupported }
        let r = try await run("brokerSearch", ["query": query])
        return ((r["hits"] as? [[String]]) ?? []).compactMap { (h: [String]) -> SearchHit? in
            h.count == 4 ? SearchHit(symbol: h[0], name: h[1], exchange: h[2], kind: h[3]) : nil
        }
    }
}
