import AppKit
import Foundation

/// Live crypto prices over Coinbase Exchange's public websocket (no key). One shared connection carries the
/// `ticker` channel for every crypto pair in any watchlist, the open chart and its compares.
/// Ticks are coalesced and handed to the Store at most 4×/second, so the UI stays cheap.
@MainActor
final class CryptoStream {
    struct Tick { var price: Double; var size: Double; var time: Date }

    var onTicks: (([String: Tick]) -> Void)?           // product id ("BTC-USD") -> latest tick (+ summed size)
    private(set) var lastTickAt: [String: Date] = [:]

    private var products: Set<String> = []
    private var task: URLSessionWebSocketTask?
    private var pending: [String: Tick] = [:]
    private var lastMessage = Date.distantPast
    private var backoff: Double = 1
    private var connecting = false
    private var flushTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private let session = URLSession(configuration: .ephemeral)
    private let url = URL(string: "wss://ws-feed.exchange.coinbase.com")!
    // Optional debug stats (CHARTIZER_TICKLOG=1): ticks per product and max gap, printed every 60s.
    private let logTicks = ProcessInfo.processInfo.environment["CHARTIZER_TICKLOG"] == "1"
    private var stats: [String: (n: Int, maxGap: Double, last: Date)] = [:]

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reconnect(now: true) }
        }
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.flush()
            }
        }
        // Heartbeat: Coinbase sends a heartbeat per product every second; 30s of silence means the socket is dead.
        watchdog = Task { [weak self] in
            var lastLog = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self else { return }
                if !self.products.isEmpty, Date().timeIntervalSince(self.lastMessage) > 30 { self.reconnect(now: true) }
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

    /// Subscribe to exactly these products (Coinbase ids like "BTC-USD").
    func setProducts(_ new: Set<String>) {
        guard new != products else { return }
        let added = new.subtracting(products), removed = products.subtracting(new)
        products = new
        if task == nil { if !new.isEmpty { connect() }; return }
        if !added.isEmpty { send(["type": "subscribe", "product_ids": Array(added), "channels": ["ticker", "heartbeat"]]) }
        if !removed.isEmpty { send(["type": "unsubscribe", "product_ids": Array(removed), "channels": ["ticker", "heartbeat"]]) }
        if new.isEmpty { task?.cancel(with: .normalClosure, reason: nil); task = nil }
    }

    private func connect() {
        guard !connecting, !products.isEmpty else { return }
        connecting = true
        let t = session.webSocketTask(with: url)
        task = t
        t.resume()
        lastMessage = Date()
        send(["type": "subscribe", "product_ids": Array(products), "channels": ["ticker", "heartbeat"]])
        connecting = false
        receive(t)
    }

    private func reconnect(now: Bool = false) {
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
                    if case .string(let s) = msg { self.handle(s) }
                    self.receive(t)
                }
            }
        }
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    private func handle(_ s: String) {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any],
              o["type"] as? String == "ticker", let p = o["product_id"] as? String,
              let price = (o["price"] as? String).flatMap(Double.init) else { return }
        let size = (o["last_size"] as? String).flatMap(Double.init) ?? 0
        let time = (o["time"] as? String).flatMap { Self.iso.date(from: $0) } ?? Date()
        var t = pending[p] ?? Tick(price: price, size: 0, time: time)
        t.price = price; t.size += size; t.time = time
        pending[p] = t
        lastTickAt[p] = Date()
        if logTicks {
            var st = stats[p] ?? (0, 0, Date())
            st.maxGap = max(st.maxGap, Date().timeIntervalSince(st.last)); st.n += 1; st.last = Date()
            stats[p] = st
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        onTicks?(batch)
    }
}
