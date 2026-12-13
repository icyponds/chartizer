import Foundation
import Foundation

/// Live crypto trades over each exchange's free public websocket: one connection per venue (Coinbase, Kraken,
/// Binance's public data mirror, OKX) carrying every pair from the watchlists, the open chart and its compares.
/// Ticks are coalesced and handed to the Store at most 3×/second, so the UI stays cheap.
@MainActor
final class CryptoStream {
    struct Tick { var price: Double; var size: Double; var time: Date }

    var onTicks: (([String: Tick]) -> Void)?           // CryptoPair.key -> latest tick (+ summed size)
    private(set) var lastTickAt: [String: Date] = [:]

    private var sockets: [CryptoVenue: VenueSocket] = [:]
    private var pending: [String: Tick] = [:]
    private var flushTask: Task<Void, Never>?
    // Optional debug stats (CHARTIZER_TICKLOG=1): ticks per pair and max gap, printed every 60s.
    private let logTicks = ProcessInfo.processInfo.environment["CHARTIZER_TICKLOG"] == "1"
    private var stats: [String: (n: Int, maxGap: Double, last: Date)] = [:]

    init() {
        for v in CryptoVenue.allCases {
            let s = VenueSocket(venue: v)
            s.onTick = { [weak self] key, tick in self?.record(key, tick) }
            sockets[v] = s
        }
        Platform.wakeCenter.addObserver(forName: Platform.didWake, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sockets.values.forEach { $0.reconnect(now: true) } }
        }
        flushTask = Task { [weak self] in
            var lastLog = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(333))
                guard let self else { return }
                self.flush()
                if self.logTicks, Date().timeIntervalSince(lastLog) >= 60 {
                    lastLog = Date()
                    for (p, s) in self.stats.sorted(by: { $0.key < $1.key }) {
                        FileHandle.standardError.write("[ticks] \(p) n=\(s.n) maxGap=\(String(format: "%.1f", s.maxGap))s\n".data(using: .utf8)!)
                    }
                    self.stats.removeAll()
                }
            }
        }
    }

    /// Subscribe to exactly these markets.
    func setPairs(_ pairs: Set<CryptoPair>) {
        for v in CryptoVenue.allCases {
            sockets[v]?.setMarkets(Set(pairs.filter { $0.venue == v }.map(\.ws)))
        }
    }

    private func record(_ key: String, _ tick: Tick) {
        var t = pending[key] ?? Tick(price: tick.price, size: 0, time: tick.time)
        t.price = tick.price; t.size += tick.size; t.time = tick.time
        pending[key] = t
        lastTickAt[key] = Date()
        if logTicks {
            var st = stats[key] ?? (0, 0, Date())
            st.maxGap = max(st.maxGap, Date().timeIntervalSince(st.last)); st.n += 1; st.last = Date()
            stats[key] = st
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        onTicks?(batch)
    }
}

/// One exchange's websocket: subscribe/unsubscribe diffs, keepalive, watchdog, reconnect with backoff.
@MainActor
private final class VenueSocket {
    let venue: CryptoVenue
    var onTick: ((String, CryptoStream.Tick) -> Void)?

    private var markets: Set<String> = []
    private var task: URLSessionWebSocketTask?
    private var lastMessage = Date.distantPast
    private var backoff: Double = 1
    private var watchdog: Task<Void, Never>?
    private var nextID = 1
    private let session = URLSession(configuration: .ephemeral)

    init(venue: CryptoVenue) {
        self.venue = venue
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, let task = self.task, !self.markets.isEmpty else { continue }
                // Thin markets can go quiet for minutes, so liveness comes from a ping, not from trades.
                if self.venue == .okx { task.send(.string("ping")) { _ in } }
                else if self.venue == .hyperliquid { self.send(["method": "ping"]) }
                else if self.venue != .coinbase {
                    task.sendPing { [weak self] err in
                        if err == nil { Task { @MainActor in self?.lastMessage = Date() } }
                    }
                }
                if Date().timeIntervalSince(self.lastMessage) > 40 { self.reconnect(now: true) }
            }
        }
    }

    private var url: URL {
        switch venue {
        case .coinbase: URL(string: "wss://ws-feed.exchange.coinbase.com")!
        case .kraken: URL(string: "wss://ws.kraken.com/v2")!
        case .binance: URL(string: "wss://data-stream.binance.vision/ws")!
        case .okx: URL(string: "wss://ws.okx.com:443/ws/v5/public")!
        case .hyperliquid: URL(string: "wss://api.hyperliquid.xyz/ws")!
        }
    }

    func setMarkets(_ new: Set<String>) {
        guard new != markets else { return }
        let added = new.subtracting(markets), removed = markets.subtracting(new)
        markets = new
        if task == nil { if !new.isEmpty { connect() }; return }
        if new.isEmpty { task?.cancel(with: .normalClosure, reason: nil); task = nil; return }
        if !added.isEmpty { subscribe(Array(added), on: true) }
        if !removed.isEmpty { subscribe(Array(removed), on: false) }
    }

    /// Subscribe / unsubscribe messages from chartizer-data (stream.rs: 50 markets a message, as Binance and OKX cap
    /// arguments; one per market on Hyperliquid).
    private func subscribe(_ ids: [String], on: Bool) {
        guard let task, let r = RustCore.call("streamSubscribe", ["venue": venue.rawValue, "ids": ids, "on": on, "nextID": nextID]) else { return }
        nextID = (r["nextID"] as? Int) ?? nextID
        for m in (r["messages"] as? [String]) ?? [] { task.send(.string(m)) { _ in } }
    }

    private func connect() {
        guard task == nil, !markets.isEmpty else { return }
        let t = session.webSocketTask(with: url)
        task = t
        t.resume()
        lastMessage = Date()
        subscribe(Array(markets), on: true)
        receive(t)
    }

    func reconnect(now: Bool = false) {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        let delay = now ? 0 : backoff
        backoff = min(backoff * 2, 30)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            self?.connect()
        }
    }

    private func send(_ obj: [String: Any]) {
        guard let task, let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
        task.send(.string(s)) { _ in }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === t else { return }
                switch result {
                case .failure:
                    self.reconnect()
                case .success(let msg):
                    self.lastMessage = Date()
                    self.backoff = 1
                    switch msg {
                    case .string(let s): self.handle(s)
                    case .data(let d): self.handle(String(decoding: d, as: UTF8.self))
                    @unknown default: break
                    }
                    self.receive(t)
                }
            }
        }
    }

    /// A message's trades, read by chartizer-data (stream.rs parse_trades); a trade without its own time takes now.
    private func handle(_ s: String) {
        if s == "pong" { return }
        guard let r = RustCore.call("streamTrades", ["venue": venue.rawValue, "text": s]), let rows = r["trades"] as? [[Any]] else { return }
        for t in rows {
            guard t.count == 4, let id = t[0] as? String, let price = RustCore.num(t[1]) else { continue }
            let time = RustCore.num(t[3]).map { Date(timeIntervalSince1970: $0) } ?? Date()
            onTick?("\(venue.rawValue):\(id)", .init(price: price, size: RustCore.num(t[2]) ?? 0, time: time))
        }
    }
}
