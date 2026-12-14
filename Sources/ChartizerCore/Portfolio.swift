import Foundation

// Portfolios as symbols. A portfolio is a starting composition (holdings with weights, long or short) bought at a
// start date with a starting value; "PF:NAME" charts what it's worth from then on, like any other symbol (chart,
// watchlist, compare, indicators, grid panes, MCP). "PFGEO:NAME" is the weighted geometric-mean index of the same
// holdings, the usual approximation, to compare against.
//
// Value model (true buy-and-hold): on the first bar, at its open, each holding gets weight × value of shares; the
// weights then drift with prices. A short's proceeds are held as cash: value = cash + Σ long shares × price − Σ short
// shares × price, so a short gains what its price loses. Unallocated weight is cash too (no interest). Rebalancing
// (monthly, quarterly, yearly) resets the shares to the target weights at the open of the period's first bar.
// Dividends, when on, are paid into cash on the ex-date (owed by shorts). Holdings in another currency are converted at
// the FX rate of each bar. Markets with different calendars (crypto every day, stocks on weekdays) are forward-filled:
// a holding without a bar keeps its last close.
//
// Candles: open and close are exact; high and low are bounds (every long at its high and every short at its low at
// once, and the reverse), so they can overstate the bar's range.

struct Holding: Codable, Hashable, Identifiable {
    var id = UUID()
    var symbol: String
    /// Percent of the starting value (positive; `short` says which side).
    var weight: Double
    var short = false
    /// Currency it trades in, when not the portfolio's base currency ("EUR", "JPY"); nil = base.
    var currency: String? = nil
    var sign: Double { short ? -1 : 1 }
}

enum Rebalance: String, Codable, CaseIterable, Identifiable {
    case never, monthly, quarterly, yearly
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct Portfolio: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var holdings: [Holding] = []
    var start: Date = Calendar(identifier: .gregorian).date(byAdding: .year, value: -1, to: Date()) ?? Date()
    var startValue: Double = Defaults.portfolioStartValue
    var rebalance: Rebalance = .never
    var dividends = false
    var base = "USD"

    static let prefix = "PF:", geoPrefix = "PFGEO:"
    /// The symbol it's charted as: letters, digits and _ only (a "-" would read as a formula).
    static func symbolName(_ name: String) -> String { PortfolioEditor.symbolName(name) }
    var symbol: String { Self.prefix + Self.symbolName(name) }
    var geoSymbol: String { Self.geoPrefix + Self.symbolName(name) }

    static func isPortfolio(_ s: String) -> Bool { s.uppercased().hasPrefix(prefix) || s.uppercased().hasPrefix(geoPrefix) }

    var longWeight: Double { PortfolioEditor.info(self).long }
    var shortWeight: Double { PortfolioEditor.info(self).short }
    /// Cash at the start, in percent: what longs don't use plus what shorts bring in.
    var cashWeight: Double { PortfolioEditor.info(self).cash }

    /// Problems that keep it from being charted.
    var problems: [String] { PortfolioEditor.info(self).problems }
}

/// The portfolios, readable from data loading (off the main actor) by symbol. Store keeps it current.
final class PortfolioBook: @unchecked Sendable {
    static let shared = PortfolioBook()
    private let lock = NSLock()
    private var byName: [String: Portfolio] = [:]
    private init() { set(PortfoliosFile.load()) }
    private var results: [String: PortfolioResult] = [:]

    func set(_ ps: [Portfolio]) {
        lock.withLock { byName = Dictionary(ps.map { (Portfolio.symbolName($0.name), $0) }, uniquingKeysWith: { a, _ in a }) }
        // The core's book, which "PF:" symbols are charted from when the router runs there (router.rs).
        if RustCore.enabled, let t = PortfoliosFile.text(ps) { _ = RustCore.call("portfoliosSet", ["text": t]) }
    }
    /// The portfolio behind "PF:NAME" or "PFGEO:NAME".
    func portfolio(_ symbol: String) -> Portfolio? {
        PortfolioEditor.bookName(symbol).flatMap { n in lock.withLock { byName[n] } }
    }
    /// The latest series computed for a portfolio (the panel's composition, MCP).
    func result(_ id: UUID) -> PortfolioResult? {
        if RustRoute.on {
            let r: [String: Any]? = RustCore.call("portfolioResult", ["id": id.uuidString])?["r"] as? [String: Any]
            return r.flatMap { (v: [String: Any]) -> PortfolioResult? in RustCore.result(v) }
        }
        return lock.withLock { results[id.uuidString] }
    }
    func store(_ r: PortfolioResult, for id: UUID) { lock.withLock { results[id.uuidString] = r } }
}

struct PortfolioResult: Sendable {
    var bars: [Bar] = []            // value; volume = gross dollar volume of the holdings
    var geometric: [Bar] = []       // the geometric-mean index
    /// Each holding's weight (signed, of the value) at each bar's close.
    var weights: [[Double]] = []
    /// Each holding's profit or loss since the start, in the base currency, at the last bar.
    var pnl: [Double] = []
    var cash: Double = 0
    var startedAt: Date?
    var rebalances: [Date] = []
    var interval: Interval = .d1
    /// Shares held after the last bar, and each holding's FX rate then (1 in the base currency).
    var shares: [Double] = []
    var fxRates: [Double] = []
    /// The holdings after each bar.
    var states: [PortfolioEngine.State] = []
}

enum PortfolioEngine {
    /// What the engine reads, per holding (in `p.holdings` order).
    struct Input {
        var bars: [[Bar]]
        var fx: [[Bar]?]                      // per holding, nil = base currency
        var dividends: [[ChartEvent]]
    }

    /// Bars matched by date on daily and longer charts (markets close at different clock times), by time intraday.
    static func bucket(_ t: Date, _ iv: Interval) -> Date { ExpressionProvider.bucket(t, iv) }

    static func period(_ t: Date, _ r: Rebalance) -> Int {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: t)
        let y = c.year ?? 0, m = c.month ?? 1
        switch r {
        case .never: return 0
        case .monthly: return y * 12 + m
        case .quarterly: return y * 4 + (m - 1) / 3
        case .yearly: return y
        }
    }

    /// Where the holdings stand after a bar: what an intraday series starts from, so it continues the daily one.
    struct State: Sendable { var shares: [Double]; var cash: Double; var paid: [Double]; var geoBase: [Double]; var period: Int }

    /// `resume`: given the first time every holding has a price, the state to start from (nil: buy at the start).
    /// `daily`: the daily series `resume` reads with resumeState (the Rust core takes the series instead of the closure).
    static func build(_ p: Portfolio, _ input: Input, interval: Interval, resume: ((Date) -> State?)? = nil, daily: PortfolioResult? = nil) -> PortfolioResult {
        if RustCore.enabled, resume == nil || daily != nil, let r = RustCore.portfolio(p, input, interval: interval, daily: daily) { return r }
        let n = p.holdings.count
        var out = PortfolioResult(interval: interval)
        guard n > 0, input.bars.count == n else { return out }
        // Each holding's bars and FX by bucket.
        let series: [[Date: Bar]] = input.bars.map { b in Dictionary(b.map { (bucket($0.time, interval), $0) }, uniquingKeysWith: { _, x in x }) }
        let fx: [[Date: Bar]?] = input.fx.map { f in f.map { b in Dictionary(b.map { (bucket($0.time, interval), $0) }, uniquingKeysWith: { _, x in x }) } }
        let from = interval.isIntraday ? p.start : bucket(p.start, interval)
        var times = Set<Date>()
        for s in series { times.formUnion(s.keys) }
        let sorted = times.filter { $0 >= from }.sorted()
        // Forward fill: the last bar of each holding at or before each time.
        var last = [Bar?](repeating: nil, count: n)
        var lastFX = [Double](repeating: 1, count: n)
        // Prices before the start count for forward filling.
        let firstT = sorted.first ?? .distantFuture
        for k in 0..<n {
            if let b = series[k].filter({ $0.key < firstT }).max(by: { $0.key < $1.key })?.value { last[k] = b }
            if let f = fx[k], let b = f.filter({ $0.key <= firstT }).max(by: { $0.key < $1.key })?.value { lastFX[k] = b.close }
        }
        var shares = [Double](repeating: 0, count: n)
        var entry = [Double](repeating: 0, count: n)     // price paid (base currency), for P&L
        var paid = [Double](repeating: 0, count: n)       // cash put in (or taken from a short) since the start
        var cash = 0.0, started = false, curPeriod = 0
        var geoBase = [Double](repeating: 0, count: n)
        var prevT: Date?
        let w = p.holdings.map { $0.weight / 100 }, sg = p.holdings.map(\.sign)

        func setShares(value V: Double, at px: [Double]) {
            cash = V
            for k in 0..<n {
                let s = w[k] * V / px[k]
                let delta = s - (started ? shares[k] : 0)
                paid[k] += delta * px[k]
                shares[k] = s
                cash -= sg[k] * s * px[k]
            }
        }

        for t in sorted {
            // This bar's prices per holding (a holding without one keeps its last close).
            var o = [Double](repeating: .nan, count: n), h = o, l = o, c = o, dv = [Double](repeating: 0, count: n)
            for k in 0..<n {
                if let f = fx[k], let r = f[t]?.close, r > 0 { lastFX[k] = r }
                let r = fx[k] == nil ? 1 : lastFX[k]
                if let b = series[k][t] {
                    o[k] = b.open * r; h[k] = b.high * r; l[k] = b.low * r; c[k] = b.close * r
                    dv[k] = b.volume * (b.high + b.low + b.close) / 3 * r
                    last[k] = b
                } else if let b = last[k] {
                    o[k] = b.close * r; h[k] = o[k]; l[k] = o[k]; c[k] = o[k]
                }
            }
            guard !o.contains(where: { $0.isNaN || $0 <= 0 }) else { continue }   // not every holding has a price yet
            if !started, let st = resume?(t) {
                shares = st.shares; cash = st.cash; paid = st.paid; geoBase = st.geoBase; curPeriod = st.period
                started = true; out.startedAt = t
            }
            if !started {
                setShares(value: p.startValue, at: o)
                entry = o; geoBase = o
                started = true; out.startedAt = t; curPeriod = period(t, p.rebalance)
            } else {
                // Dividends with an ex-date since the last bar, paid at this bar's open.
                if p.dividends, let pt = prevT {
                    for k in 0..<n {
                        let r = fx[k] == nil ? 1 : lastFX[k]
                        for e in input.dividends[k] where e.kind == .dividend && bucket(e.time, interval) > pt && bucket(e.time, interval) <= t {
                            cash += sg[k] * shares[k] * (e.value ?? 0) * r
                        }
                    }
                }
                let per = period(t, p.rebalance)
                if p.rebalance != .never, per != curPeriod {
                    let V = cash + (0..<n).reduce(0) { $0 + sg[$1] * shares[$1] * o[$1] }
                    setShares(value: V, at: o)
                    out.rebalances.append(t)
                    curPeriod = per
                }
            }
            func value(_ px: [Double]) -> Double { cash + (0..<n).reduce(0) { $0 + sg[$1] * shares[$1] * px[$1] } }
            // High: longs at their highs, shorts at their lows; low the reverse.
            let hi = cash + (0..<n).reduce(0) { $0 + (sg[$1] > 0 ? shares[$1] * h[$1] : -shares[$1] * l[$1]) }
            let lo = cash + (0..<n).reduce(0) { $0 + (sg[$1] > 0 ? shares[$1] * l[$1] : -shares[$1] * h[$1]) }
            let vo = value(o), vc = value(c)
            out.bars.append(Bar(time: t, open: vo, high: max(hi, vo, vc), low: min(lo, vo, vc), close: vc, volume: dv.reduce(0, +)))
            out.weights.append((0..<n).map { vc == 0 ? 0 : sg[$0] * shares[$0] * c[$0] / vc })
            // Geometric mean of the price relatives, weighted (shorts with a negative exponent).
            func geo(_ px: [Double]) -> Double { p.startValue * (0..<n).reduce(1.0) { $0 * pow(px[$1] / geoBase[$1], sg[$1] * w[$1]) } }
            let gh = p.startValue * (0..<n).reduce(1.0) { $0 * pow((sg[$1] > 0 ? h[$1] : l[$1]) / geoBase[$1], sg[$1] * w[$1]) }
            let gl = p.startValue * (0..<n).reduce(1.0) { $0 * pow((sg[$1] > 0 ? l[$1] : h[$1]) / geoBase[$1], sg[$1] * w[$1]) }
            let go = geo(o), gc = geo(c)
            out.geometric.append(Bar(time: t, open: go, high: max(gh, go, gc), low: min(gl, go, gc), close: gc, volume: 0))
            out.pnl = (0..<n).map { sg[$0] * (shares[$0] * c[$0] - paid[$0]) }
            out.states.append(State(shares: shares, cash: cash, paid: paid, geoBase: geoBase, period: curPeriod))
            prevT = t
        }
        out.cash = cash
        out.shares = shares
        out.fxRates = (0..<n).map { fx[$0] == nil ? 1 : lastFX[$0] }
        _ = entry
        return out
    }

    /// Loads the holdings' bars (and FX, dividends) and builds the series. The daily series is the reference: weekly and
    /// longer are built from it, and an intraday one starts from where the daily one stood the day before its first bar,
    /// so every timeframe shows the same value.
    static func run(_ p: Portfolio, interval: Interval, leaf: DataProvider, events: @escaping @Sendable (String) async -> [ChartEvent]) async throws -> PortfolioResult {
        if interval == .d1 {
            let r = try await load(p, interval: .d1, leaf: leaf, events: events)
            PortfolioBook.shared.store(r, for: p.id)
            return r
        }
        let daily = try await run(p, interval: .d1, leaf: leaf, events: events)
        if !interval.isIntraday { return longer(daily, interval: interval) }
        return try await load(p, interval: interval, leaf: leaf, events: events, daily: daily) { t in resumeState(daily, at: t) }
    }

    /// Weekly and longer: the daily series resampled, each period's weights those after its last day.
    static func longer(_ daily: PortfolioResult, interval: Interval) -> PortfolioResult {
        if RustCore.enabled, let r = RustCore.longer(daily, interval: interval) { return r }
        var r = daily
        r.interval = interval
        r.bars = resample(daily.bars, to: interval)
        r.geometric = resample(daily.geometric, to: interval)
        r.weights = r.bars.indices.map { i in
            let end = i + 1 < r.bars.count ? r.bars[i + 1].time : .distantFuture
            return daily.bars.lastIndex { $0.time < end }.map { daily.weights[$0] } ?? []
        }
        r.states = []
        return r
    }

    /// Intraday: where the daily series stood the day before `t`.
    static func resumeState(_ daily: PortfolioResult, at t: Date) -> State? {
        let day = bucket(t, .d1)
        return daily.bars.lastIndex { bucket($0.time, .d1) < day }.map { daily.states[$0] }
    }

    private static func load(_ p: Portfolio, interval: Interval, leaf: DataProvider, events: @escaping @Sendable (String) async -> [ChartEvent],
                             daily: PortfolioResult? = nil, resume: ((Date) -> State?)? = nil) async throws -> PortfolioResult {
        let n = p.holdings.count
        var bars = [[Bar]](repeating: [], count: n), fx = [[Bar]?](repeating: nil, count: n), divs = [[ChartEvent]](repeating: [], count: n)
        try await withThrowingTaskGroup(of: (Int, [Bar], [Bar]?, [ChartEvent]).self) { g in
            for (k, h) in p.holdings.enumerated() {
                g.addTask {
                    let b: [Bar]
                    do { b = try await leaf.bars(symbol: h.symbol, interval: interval) }
                    catch { throw DataError.badResponse("No data for \(h.symbol) in \(p.name): \(error)") }
                    if b.isEmpty { throw DataError.badResponse("No data for \(h.symbol) in \(p.name)") }
                    var f: [Bar]? = nil
                    // The holding's currency: as set, else what its quotes say it trades in.
                    var raw = h.currency.flatMap { $0.isEmpty ? nil : $0 } ?? SymbolNames.shared.currency(h.symbol)
                    if raw == nil { _ = try? await leaf.quotes(symbols: [h.symbol]); raw = SymbolNames.shared.currency(h.symbol) }
                    if let raw {
                        let (cur, scale) = Currencies.major(raw)
                        if cur != p.base.uppercased() {
                            f = try? await leaf.bars(symbol: "FX:\(cur)\(p.base.uppercased())", interval: interval.isIntraday ? interval : .d1)
                            if scale != 1 { f = f?.map { Bar(time: $0.time, open: $0.open * scale, high: $0.high * scale, low: $0.low * scale, close: $0.close * scale, volume: $0.volume) } }
                        } else if scale != 1 {
                            // Pence (GBp) in a GBP portfolio: a constant rate of 0.01.
                            f = b.map { Bar(time: $0.time, open: scale, high: scale, low: scale, close: scale, volume: 0) }
                        }
                    }
                    let d = p.dividends ? await events(h.symbol) : []
                    return (k, b, f, d)
                }
            }
            for try await (k, b, f, d) in g { bars[k] = b; fx[k] = f; divs[k] = d }
        }
        return build(p, Input(bars: bars, fx: fx, dividends: divs), interval: interval, resume: resume, daily: daily)
    }

    /// Value now and at the previous close, from live quotes and the shares the series ended with.
    static func quote(_ p: Portfolio, quotes: [String: Quote]) -> Quote? {
        guard let r = PortfolioBook.shared.result(p.id), r.shares.count == p.holdings.count else { return nil }
        var now = r.cash, prev = r.cash
        for (k, h) in p.holdings.enumerated() {
            guard let q = quotes[h.symbol] else { return nil }
            now += h.sign * r.shares[k] * q.price * r.fxRates[k]
            prev += h.sign * r.shares[k] * q.previousClose * r.fxRates[k]
        }
        return Quote(price: now, previousClose: prev)
    }
}

/// portfolios.json, next to the watchlists; synced through iCloud like them.
/// The file's model is portfolios.rs in the Rust core: it reads the file as Swift's decoder did and writes the text.
enum PortfoliosFile {
    static var url: URL { LocalWatchlists.url.deletingLastPathComponent().appendingPathComponent("portfolios.json") }
    static func load() -> [Portfolio] { (try? Data(contentsOf: url)).map(decode) ?? [] }

    /// The portfolios in a file's contents (none when it can't be read).
    static func decode(_ d: Data) -> [Portfolio] {
        guard let t = RustCore.call("portfoliosLoad", ["text": String(decoding: d, as: UTF8.self)])?["text"] as? String else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([Portfolio].self, from: Data(t.utf8))) ?? []
    }

    static func text(_ p: [Portfolio]) -> String? {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard let d = try? enc.encode(p) else { return nil }
        return RustCore.call("portfoliosText", ["list": String(decoding: d, as: UTF8.self)])?["text"] as? String
    }

    static func save(_ p: [Portfolio]) {
        guard let t = text(p) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(t.utf8).write(to: url, options: .atomic)
    }

    /// A unique name ("Portfolio", "Portfolio 2"…), or with `copyOf` a copy's ("NAME copy", "NAME copy 2"…).
    static func name(_ base: String, copyOf: String? = nil, among p: [Portfolio]) -> String {
        RustCore.call("portfolioName", ["names": p.map(\.name), "base": base, "copyOf": copyOf ?? NSNull()])?["r"] as? String ?? base
    }
}

extension Store {
    func portfolio(_ symbolOrName: String) -> Portfolio? {
        PortfolioEditor.find(symbolOrName, in: portfolios).map { portfolios[$0] }
    }

    /// A unique name: "Portfolio", "Portfolio 2"…
    func newPortfolioName(_ base: String = "Portfolio") -> String { PortfoliosFile.name(base, among: portfolios) }

    /// After portfolios change: the book that data loading reads, cached bars, and a renamed portfolio's symbol wherever
    /// it's in use.
    func portfoliosChanged(from old: [Portfolio]) {
        PortfolioBook.shared.set(portfolios)
        var touched = false
        for o in old {
            let n = portfolios.first { $0.id == o.id }
            guard n != o else { continue }
            for s in [o.symbol, o.geoSymbol] + (n.map { [$0.symbol, $0.geoSymbol] } ?? []) { BarCache.shared.remove(symbol: s) }
            if let n, n.symbol != o.symbol {
                // Renamed: follow it on the chart, in compares and in watchlists.
                if selectedSymbol == o.symbol { selectedSymbol = n.symbol }
                compareSymbols = compareSymbols.map { $0 == o.symbol ? n.symbol : $0 == o.geoSymbol ? n.geoSymbol : $0 }
                for i in watchlists.indices where watchlists[i].symbols.contains(o.symbol) {
                    watchlists[i].symbols = watchlists[i].symbols.map { $0 == o.symbol ? n.symbol : $0 }
                }
            }
            touched = true
        }
        syncPortfoliosList()
        if touched || portfolios.count != old.count { Task { await reloadAll() } }
    }

    /// Keeps the "Portfolios" watchlist equal to the saved portfolios: there once one exists, gone when none is left.
    func syncPortfoliosList() { applyListEdit(["op": "syncPortfolios", "symbols": portfolios.map(\.symbol)]) }
}

/// Currencies a portfolio can be based in, and the minor units some exchanges quote in.
enum Currencies {
    static let common = ["USD", "EUR", "GBP", "JPY", "CHF", "CAD", "AUD", "NZD", "HKD", "SGD", "CNY", "SEK", "NOK", "DKK",
                         "KRW", "INR", "TWD", "BRL", "MXN", "ZAR", "ILS", "PLN", "TRY"]
    static func name(_ code: String) -> String { Locale.current.localizedString(forCurrencyCode: code) ?? code }
    /// A quote currency as a major currency and the factor from the quoted unit: GBp (pence) → GBP × 0.01.
    static func major(_ raw: String) -> (String, Double) { RustCore.currencyMajor(raw) ?? (raw.uppercased(), 1) }
}

/// The portfolio editor's logic (PortfolioView) and the lookups by symbol (PortfolioBook, Store.portfolio): the Rust
/// core's (portfolio.rs, swift_files.rs).
enum PortfolioEditor {
    /// One holding's figures in the "Now" section: weight at the start, weight now, P&L since the start.
    struct Row: Equatable { var start: String; var now: String; var pnl: String; var up: Bool }

    struct Info {
        var problems: [String] = []
        var summary = ""
        var overLong = false
        var long = 0.0, short = 0.0, cash = 100.0, newWeight = 1.0
    }

    static func args(_ p: Portfolio) -> [String: Any] {
        let holdings: [[String: Any]] = p.holdings.map { h in
            ["symbol": h.symbol, "weight": RustCore.hex(h.weight), "short": h.short, "currency": h.currency ?? NSNull()]
        }
        return ["id": p.id.uuidString, "name": p.name, "startValue": RustCore.hex(p.startValue), "base": p.base, "holdings": holdings]
    }

    /// Problems (with a clash of names among `all`), the weights and their summary.
    static func info(_ p: Portfolio) -> Info {
        guard let r = RustCore.call("pfEditor", ["portfolio": args(p)]) else { return Info() }
        var i = Info()
        i.problems = r["problems"] as? [String] ?? []
        i.summary = r["summary"] as? String ?? ""
        i.overLong = r["overLong"] as? Bool ?? false
        i.long = RustCore.num(r["long"]) ?? 0
        i.short = RustCore.num(r["short"]) ?? 0
        i.cash = RustCore.num(r["cash"]) ?? 100
        i.newWeight = RustCore.num(r["newWeight"]) ?? 1
        return i
    }

    /// What keeps the draft from being charted, with a clash of names among the saved portfolios. Names compare here:
    /// Swift's == treats canonically equivalent text as equal ("é" written either way).
    static func problems(_ p: Portfolio, among all: [Portfolio]) -> [String] {
        var out = info(p).problems
        let sym = p.symbol
        if all.contains(where: { $0.id != p.id && $0.symbol == sym }) { out.append("Another portfolio already has this name.") }
        return out
    }

    /// "Long 60 % · short 0 % · cash 40 %", and whether longs pass 100 %.
    static func weightSummary(_ p: Portfolio) -> (text: String, overLong: Bool) {
        let i = info(p)
        return (i.summary, i.overLong)
    }

    /// The weight a new holding starts with: what longs leave, at least 1 %.
    static func newHoldingWeight(_ p: Portfolio) -> Double { info(p).newWeight }

    /// Tidied as Save does: base upper-case (USD when empty), symbols trimmed and upper-cased, an empty currency none.
    static func normalized(_ p: Portfolio) -> Portfolio {
        guard let r = RustCore.call("pfNormalize", ["portfolio": args(p)]), let hs = r["holdings"] as? [[String: Any]],
              hs.count == p.holdings.count else { return p }
        var d = p
        d.base = r["base"] as? String ?? p.base
        for k in d.holdings.indices {
            d.holdings[k].symbol = hs[k]["symbol"] as? String ?? ""
            d.holdings[k].currency = hs[k]["currency"] as? String
        }
        return d
    }

    /// Symbols as their quotes are asked for ("" when blank).
    static func lookupSymbols(_ s: [String]) -> [String] { RustCore.call("pfLookup", ["symbols": s])?["symbols"] as? [String] ?? s }
    static func lookupSymbol(_ s: String) -> String { lookupSymbols([s]).first ?? s }

    /// The holdings' symbols to look currencies up for, in order (blank ones left out).
    static func symbols(_ p: Portfolio) -> [String] { lookupSymbols(p.holdings.map(\.symbol)).filter { !$0.isEmpty } }

    static func rows(_ p: Portfolio, weightsNow: [Double], pnl: [Double]) -> [Row] {
        let a: [String: Any] = ["portfolio": args(p), "weightsNow": weightsNow.map(RustCore.hex), "pnl": pnl.map(RustCore.hex)]
        let rows = RustCore.call("pfRows", a)?["rows"] as? [[String: Any]] ?? []
        return rows.map { r in
            Row(start: r["start"] as? String ?? "", now: r["now"] as? String ?? "", pnl: r["pnl"] as? String ?? "", up: r["up"] as? Bool ?? true)
        }
    }

    /// "12345.67 (+23.46 %)": the value now and the return since the start.
    static func valueLine(_ v: Double, start: Double) -> String {
        RustCore.call("pfValue", ["value": RustCore.hex(v), "start": RustCore.hex(start)])?["text"] as? String ?? ""
    }

    /// Return since the start, in percent.
    static func gain(_ v: Double?, start: Double) -> Double? {
        guard let v else { return nil }
        return RustCore.num(RustCore.call("pfValue", ["value": RustCore.hex(v), "start": RustCore.hex(start)])?["gain"])
    }

    /// The name key behind "PF:NAME" or "PFGEO:NAME" (PortfolioBook).
    static func bookName(_ symbol: String) -> String? { RustCore.call("pfBook", ["symbol": symbol])?["name"] as? String }

    /// By chart symbol, name or id (Store.portfolio).
    /// The comparison stays here for Swift's canonical string equality.
    static func find(_ symbolOrName: String, in ps: [Portfolio]) -> Int? {
        let u = symbolOrName.uppercased(), n = Portfolio.symbolName(symbolOrName)
        return ps.firstIndex { p in
            let k = Portfolio.symbolName(p.name)
            return Portfolio.prefix + k == u || Portfolio.geoPrefix + k == u || k == n || p.id.uuidString == u
        }
    }

    /// The symbol a name charts as (memoized: lists and lookups ask for it often).
    static func symbolName(_ name: String) -> String {
        if let s = names.withLock({ $0[name] }) { return s }
        let s = RustCore.call("pfSymbolName", ["name": name])?["r"] as? String ?? ""
        names.withLock { if $0.count > 2000 { $0.removeAll() }; $0[name] = s }
        return s
    }
    private static let names = Locked<[String: String]>([:])
}

/// A value behind a lock.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func withLock<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}
