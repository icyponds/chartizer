import Foundation

// Net Dollar Volume: an indicator pane with the traded value behind a symbol or a portfolio. Volume is turned into
// dollars (volume × typical price, in the portfolio's base currency) so different assets add up. For a portfolio the
// default is signed by side: Σ long dollar volume − Σ short dollar volume; "gross" adds both sides, "by holding" draws a
// line per holding.
//
// Crypto trades on many venues, so a coin's volume can be summed across every exchange Chartizer reads (Coinbase,
// Kraken, Binance, OKX, Hyperliquid; perpetuals optional). Wash trading inflates a venue's volume without moving its
// price, so the filter drops a venue's bar when its volume per unit of price range is an outlier against the other
// venues at that time (more than 3 robust standard deviations above their median, on a log scale; needs at least three
// venues). Venues can also be left out by hand. The legend says which venues were counted and which were filtered.

struct NetVolumeOptions: Codable, Hashable, Sendable {
    enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        case net, gross, holdings
        var id: String { rawValue }
        var title: String { switch self { case .net: "Net (long − short)"; case .gross: "Gross"; case .holdings: "By holding" } }
    }
    var mode: Mode = .net
    /// Crypto: sum every venue's volume (off: the chart's own feed only).
    var allVenues = true
    var perps = false
    var dropOutliers = true
    var excluded: [String] = Defaults.excludedVenues
}

final class NetVolumeService: @unchecked Sendable {
    static let shared = NetVolumeService()
    static let ready = Notification.Name("NetVolumeReady")
    var provider: DataProvider = RoutedProvider(stocks: BrokerFirstProvider(fallback: YahooProvider()))

    struct Key: Hashable, Sendable { let symbol: String; let interval: Interval; let options: NetVolumeOptions }
    struct VenueReport: Sendable, Equatable {
        var coin: String
        var counted: [String] = []
        var leftOut: [String] = []
        /// Venue → bars dropped by the outlier filter.
        var filtered: [String: Int] = [:]
    }
    struct Series: Sendable {
        var net: [Date: Double] = [:]
        var gross: [Date: Double] = [:]
        var holdings: [(name: String, values: [Date: Double])] = []
        var venues: [VenueReport] = []
    }

    private let lock = NSLock()
    private var cache: [Key: (Series, Date)] = [:]
    private var loading: Set<Key> = []

    /// What's cached for this key (stale or not); starts loading when there's nothing or it's old.
    func series(_ k: Key) -> Series? {
        let hit = lock.withLock { cache[k] }
        let maxAge: TimeInterval = k.interval.isIntraday ? 60 : 900
        if hit == nil || Date().timeIntervalSince(hit!.1) > maxAge { load(k) }
        return hit?.0
    }

    private func load(_ k: Key) {
        let go = lock.withLock { () -> Bool in
            guard !loading.contains(k) else { return false }
            loading.insert(k); return true
        }
        guard go else { return }
        let p = provider
        Task.detached(priority: .utility) {
            let s = await Self.compute(k, provider: p)
            self.lock.withLock { self.cache[k] = (s, Date()); self.loading.remove(k) }
            await MainActor.run { NotificationCenter.default.post(name: Self.ready, object: nil) }
        }
    }

    /// Loads and adds up the legs (awaited: MCP).
    func fetch(_ k: Key) async -> Series {
        let s = await Self.compute(k, provider: provider)
        lock.withLock { cache[k] = (s, Date()) }
        return s
    }

    static func compute(_ k: Key, provider: DataProvider) async -> Series {
        let bucket = { (t: Date) in ExpressionProvider.bucket(t, k.interval) }
        // The legs: a portfolio's holdings with their side, or the symbol itself.
        var legs: [(name: String, symbol: String, sign: Double, fx: String?)] = []
        if let p = PortfolioBook.shared.portfolio(k.symbol) {
            for h in p.holdings {
                let cur = h.currency?.uppercased()
                legs.append((SymbolMap.display(h.symbol), h.symbol, h.sign, cur.flatMap { $0.isEmpty || $0 == p.base.uppercased() ? nil : "FX:\($0)\(p.base.uppercased())" }))
            }
        } else { legs = [(SymbolMap.display(k.symbol), k.symbol, 1, nil)] }

        var out = Series()
        var perLeg: [[Date: Double]] = Array(repeating: [:], count: legs.count)
        await withTaskGroup(of: (Int, [Date: Double], VenueReport?).self) { g in
            for (i, leg) in legs.enumerated() {
                g.addTask {
                    var dv: [Date: Double] = [:]
                    var report: VenueReport?
                    if k.options.allVenues, let (_, base, _) = SymbolMap.cryptoParts(leg.symbol), !SymbolMap.isPerp(leg.symbol) {
                        (dv, report) = await venues(base: base, k: k, provider: provider)
                    }
                    if dv.isEmpty, let b = try? await provider.bars(symbol: leg.symbol, interval: k.interval) {
                        for bar in b { dv[bucket(bar.time), default: 0] += dollars(bar) }
                    }
                    if let fx = leg.fx, let f = try? await provider.bars(symbol: fx, interval: k.interval.isIntraday ? k.interval : .d1) {
                        dv = convert(dv, fx: f, interval: k.interval)
                    }
                    return (i, dv, report)
                }
            }
            for await (i, dv, r) in g {
                perLeg[i] = dv
                if let r { out.venues.append(r) }
            }
        }
        out.venues.sort { $0.coin < $1.coin }
        (out.net, out.gross) = combine(perLeg, signs: legs.map(\.sign))
        out.holdings = legs.indices.map { i in (legs[i].name, perLeg[i].mapValues { $0 * legs[i].sign }) }
        return out
    }

    static func dollars(_ b: Bar) -> Double { b.volume * (b.high + b.low + b.close) / 3 }

    static func combine(_ legs: [[Date: Double]], signs: [Double]) -> (net: [Date: Double], gross: [Date: Double]) {
        var net: [Date: Double] = [:], gross: [Date: Double] = [:]
        for (i, l) in legs.enumerated() {
            for (t, v) in l { net[t, default: 0] += signs[i] * v; gross[t, default: 0] += v }
        }
        return (net, gross)
    }

    /// Multiplies by the FX rate of each time (the last one at or before it).
    static func convert(_ dv: [Date: Double], fx: [Bar], interval: Interval) -> [Date: Double] {
        let rates = fx.map { (ExpressionProvider.bucket($0.time, interval), $0.close) }.sorted { $0.0 < $1.0 }
        guard !rates.isEmpty else { return dv }
        return dv.reduce(into: [:]) { o, e in
            let r = rates.last { $0.0 <= e.key }?.1 ?? rates[0].1
            o[e.key] = e.value * r
        }
    }

    /// A coin's dollar volume summed across venues (USD and dollar-stablecoin markets), with the wash-trade filter.
    static func venues(base: String, k: Key, provider: DataProvider) async -> ([Date: Double], VenueReport) {
        await CryptoDirectory.shared.ensureLoaded()
        var report = VenueReport(coin: base)
        let pairs = CryptoDirectory.shared.search(base).filter { p in
            p.base == base && ["USD", "USDT", "USDC"].contains(p.quote) && (k.options.perps || !p.perp)
        }
        var data: [String: [Date: (dv: Double, range: Double)]] = [:]
        await withTaskGroup(of: (String, [Bar]?).self) { g in
            for p in pairs {
                let name = p.venue.title + (p.perp ? " perp" : "")
                if k.options.excluded.contains(p.venue.rawValue) { report.leftOut.append(name); continue }
                g.addTask { (name, try? await provider.bars(symbol: p.symbol, interval: k.interval)) }
            }
            for await (name, bars) in g {
                guard let bars, !bars.isEmpty else { continue }
                var m: [Date: (Double, Double)] = [:]
                for b in bars where b.close > 0 { m[ExpressionProvider.bucket(b.time, k.interval)] = (dollars(b), (b.high - b.low) / b.close) }
                data[name] = m
            }
        }
        report.counted = data.keys.sorted()
        let (sum, dropped) = filtered(data, dropOutliers: k.options.dropOutliers)
        report.filtered = dropped
        return (sum, report)
    }

    /// Sums the venues per time, leaving out a venue's bar whose log(dollar volume ÷ range) is more than 3 robust
    /// standard deviations (1.4826 × MAD, at least 0.25) above the venues' median then.
    static func filtered(_ data: [String: [Date: (dv: Double, range: Double)]], dropOutliers: Bool) -> ([Date: Double], [String: Int]) {
        var times = Set<Date>()
        for m in data.values { times.formUnion(m.keys) }
        var sum: [Date: Double] = [:], dropped: [String: Int] = [:]
        for t in times {
            // In venue order, so the sum comes out the same on every run.
            let here = data.compactMap { v, m in m[t].map { (v, $0) } }.sorted { $0.0 < $1.0 }
            var drop = Set<String>()
            if dropOutliers, here.count >= 3 {
                let x = here.filter { $0.1.dv > 0 }.map { ($0.0, log($0.1.dv) - log(max($0.1.range, 1e-4))) }
                if x.count >= 3 {
                    let med = median(x.map(\.1))
                    let mad = median(x.map { abs($0.1 - med) })
                    let sigma = max(1.4826 * mad, 0.25)
                    for (v, xv) in x where xv > med + 3 * sigma { drop.insert(v) }
                }
            }
            for (v, e) in here {
                if drop.contains(v) { dropped[v, default: 0] += 1 } else { sum[t, default: 0] += e.dv }
            }
        }
        return (sum, dropped)
    }

    static func median(_ a: [Double]) -> Double {
        let s = a.sorted(); guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// The indicator's lines on the chart's bars.
    static func output(_ st: Study, symbol: String, interval: Interval, bars: [Bar]) -> StudyOutput {
        let o = st.netVolumeOptions
        let k = Key(symbol: symbol, interval: interval, options: o)
        let s = symbol.isEmpty ? nil : shared.series(k)
        let times = bars.map { ExpressionProvider.bucket($0.time, interval) }
        func aligned(_ m: [Date: Double]) -> [Double] { times.map { m[$0] ?? .nan } }
        var out = StudyOutput()
        // Until the venues are in, the chart's own bars.
        let own = bars.map(dollars)
        switch o.mode {
        case .net, .gross:
            let v = s.map { aligned(o.mode == .net ? $0.net : $0.gross) } ?? own
            out.lines = [StudyLine(name: o.mode == .net ? "Net $" : "Gross $", values: v, colorHex: st.colorHex, style: .histogram,
                                   colors: v.map { $0 < 0 ? Palette.down : st.colorHex })]
        case .holdings:
            let hs = s?.holdings ?? [(SymbolMap.display(symbol), Dictionary(zip(times, own), uniquingKeysWith: { a, _ in a }))]
            out.lines = hs.enumerated().map { i, h in
                StudyLine(name: h.name, values: aligned(h.values), colorHex: i == 0 ? st.colorHex : Palette.series[i % Palette.series.count])
            }
        }
        out.levels = [0]
        if let v = s?.venues, !v.isEmpty {
            let filteredBars = v.reduce(0) { $0 + $1.filtered.values.reduce(0, +) }
            let venues = Set(v.flatMap(\.counted)).count
            out.note = "\(venues) venue\(venues == 1 ? "" : "s")" + (filteredBars > 0 ? " · \(filteredBars) filtered" : "")
            out.noteDetail = v.map { r in
                var line = "\(r.coin): " + (r.counted.isEmpty ? "no venue" : r.counted.joined(separator: ", "))
                if !r.leftOut.isEmpty { line += "; left out: " + r.leftOut.joined(separator: ", ") }
                if !r.filtered.isEmpty { line += "; filtered: " + r.filtered.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value) bars)" }.joined(separator: ", ") }
                return line
            }.joined(separator: "\n")
        }
        return out
    }
}
