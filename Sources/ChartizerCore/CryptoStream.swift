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

    private func subscribe(_ ids: [String], on: Bool) {
        // Keep messages modest (Binance/OKX cap arguments per request).
        for chunk in stride(from: 0, to: ids.count, by: 50).map({ Array(ids[$0..<min($0 + 50, ids.count)]) }) {
            switch venue {
            case .coinbase:
                send(["type": on ? "subscribe" : "unsubscribe", "product_ids": chunk, "channels": ["ticker", "heartbeat"]])
            case .kraken:
                send(["method": on ? "subscribe" : "unsubscribe", "params": ["channel": "trade", "symbol": chunk, "snapshot": false] as [String: Any]])
            case .binance:
                nextID += 1
                send(["method": on ? "SUBSCRIBE" : "UNSUBSCRIBE", "params": chunk.map { "\($0)@trade" }, "id": nextID])
            case .okx:
                send(["op": on ? "subscribe" : "unsubscribe", "args": chunk.map { ["channel": "trades", "instId": $0] }])
            case .hyperliquid:
                // One subscription per market ("HYPE" perp, "@107" spot).
                for id in chunk { send(["method": on ? "subscribe" : "unsubscribe", "subscription": ["type": "trades", "coin": id]]) }
            }
        }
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

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    private func num(_ a: Any?) -> Double? {
        if let s = a as? String { return Double(s) }
        if let n = a as? NSNumber { return n.doubleValue }
        return nil
    }

    private func emit(_ ws: String, _ price: Double?, _ size: Double?, _ time: Date?) {
        guard let price, price > 0 else { return }
        onTick?("\(venue.rawValue):\(ws)", .init(price: price, size: size ?? 0, time: time ?? Date()))
    }

    private func handle(_ s: String) {
        if s == "pong" { return }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] else { return }
        switch venue {
        case .coinbase:
            guard o["type"] as? String == "ticker", let p = o["product_id"] as? String else { return }
            emit(p, num(o["price"]), num(o["last_size"]), (o["time"] as? String).flatMap { Self.iso.date(from: $0) })
        case .kraken:
            guard o["channel"] as? String == "trade", let rows = o["data"] as? [[String: Any]] else { return }
            for r in rows {
                guard let sym = r["symbol"] as? String else { continue }
                emit(sym, num(r["price"]), num(r["qty"]), (r["timestamp"] as? String).flatMap { Self.iso.date(from: $0) })
            }
        case .binance:
            guard o["e"] as? String == "trade", let sym = (o["s"] as? String)?.lowercased() else { return }
            emit(sym, num(o["p"]), num(o["q"]), num(o["T"]).map { Date(timeIntervalSince1970: $0 / 1000) })
        case .okx:
            guard let rows = o["data"] as? [[String: Any]] else { return }
            for r in rows {
                guard let id = r["instId"] as? String else { continue }
                emit(id, num(r["px"]), num(r["sz"]), num(r["ts"]).map { Date(timeIntervalSince1970: $0 / 1000) })
            }
        case .hyperliquid:
            guard o["channel"] as? String == "trades", let rows = o["data"] as? [[String: Any]] else { return }
            for r in rows {
                guard let id = r["coin"] as? String else { continue }
                emit(id, num(r["px"]), num(r["sz"]), num(r["time"]).map { Date(timeIntervalSince1970: $0 / 1000) })
            }
        }
    }
}
