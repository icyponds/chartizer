import Foundation

// Options: chains, greeks and multi-leg strategies.
//
// Chains come from Yahoo (US stocks, ETFs and indices such as ^SPX; 15-minute delayed) and Deribit (BTC and ETH
// options, live). Greeks and implied volatility are computed here, from the mid price: Black-Scholes-Merton with a
// dividend yield for stocks, Black-76 on the expiry's forward for Deribit. There is no free source for futures
// options chains; for futures the strategy builder prices legs from a volatility you set (Black-76).

enum OptionRight: String, Codable, CaseIterable, Sendable {
    case call = "C", put = "P"
    var name: String { self == .call ? "Call" : "Put" }
}

struct OptionGreeks: Codable, Hashable, Sendable {
    var delta = 0.0, gamma = 0.0
    var theta = 0.0      // per calendar day
    var vega = 0.0       // per volatility point (1%)
    var rho = 0.0        // per 1% rate change
    static func + (a: Self, b: Self) -> Self {
        Self(delta: a.delta + b.delta, gamma: a.gamma + b.gamma, theta: a.theta + b.theta, vega: a.vega + b.vega, rho: a.rho + b.rho)
    }
    static func * (a: Self, k: Double) -> Self {
        Self(delta: a.delta * k, gamma: a.gamma * k, theta: a.theta * k, vega: a.vega * k, rho: a.rho * k)
    }
}

// MARK: - Pricing

/// Black-Scholes-Merton. Black-76 on a forward F is the same formula with spot = F and yield = rate.
enum OptionMath {
    static func ncdf(_ x: Double) -> Double {
        #if RUST_CORE
        if RustCore.enabled, let v = RustCore.scalar(3, x) { return v }
        #endif
        return 0.5 * erfc(-x / 2.squareRoot())
    }
    static func npdf(_ x: Double) -> Double {
        #if RUST_CORE
        if RustCore.enabled, let v = RustCore.scalar(4, x) { return v }
        #endif
        return exp(-x * x / 2) / (2 * Double.pi).squareRoot()
    }

    static func price(_ right: OptionRight, s: Double, k: Double, t: Double, r: Double, q: Double, vol: Double) -> Double {
        #if RUST_CORE
        if RustCore.enabled, let v = RustCore.price(right, s: s, k: k, t: t, r: r, q: q, vol: vol) { return v }
        #endif
        guard t > 0, vol > 0, s > 0, k > 0 else { return intrinsic(right, s: s, k: k) }
        let sq = vol * t.squareRoot()
        let d1 = (log(s / k) + (r - q + vol * vol / 2) * t) / sq, d2 = d1 - sq
        let dq = exp(-q * t), dr = exp(-r * t)
        return right == .call ? s * dq * ncdf(d1) - k * dr * ncdf(d2) : k * dr * ncdf(-d2) - s * dq * ncdf(-d1)
    }

    static func intrinsic(_ right: OptionRight, s: Double, k: Double) -> Double {
        right == .call ? max(s - k, 0) : max(k - s, 0)
    }

    static func greeks(_ right: OptionRight, s: Double, k: Double, t: Double, r: Double, q: Double, vol: Double) -> OptionGreeks {
        #if RUST_CORE
        if RustCore.enabled, let g = RustCore.greeks(right, s: s, k: k, t: t, r: r, q: q, vol: vol) { return g }
        #endif
        guard t > 0, vol > 0, s > 0, k > 0 else {
            let itm = right == .call ? s > k : s < k
            return OptionGreeks(delta: itm ? (right == .call ? 1 : -1) : 0)
        }
        let sq = vol * t.squareRoot()
        let d1 = (log(s / k) + (r - q + vol * vol / 2) * t) / sq, d2 = d1 - sq
        let dq = exp(-q * t), dr = exp(-r * t)
        var g = OptionGreeks()
        g.gamma = dq * npdf(d1) / (s * sq)
        g.vega = s * dq * npdf(d1) * t.squareRoot() / 100
        if right == .call {
            g.delta = dq * ncdf(d1)
            g.theta = (-s * dq * npdf(d1) * vol / (2 * t.squareRoot()) - r * k * dr * ncdf(d2) + q * s * dq * ncdf(d1)) / 365
            g.rho = k * t * dr * ncdf(d2) / 100
        } else {
            g.delta = -dq * ncdf(-d1)
            g.theta = (-s * dq * npdf(d1) * vol / (2 * t.squareRoot()) + r * k * dr * ncdf(-d2) - q * s * dq * ncdf(-d1)) / 365
            g.rho = -k * t * dr * ncdf(-d2) / 100
        }
        return g
    }

    /// Volatility that gives `target` (nil when the price is outside what any volatility gives).
    static func impliedVol(_ right: OptionRight, price target: Double, s: Double, k: Double, t: Double, r: Double, q: Double) -> Double? {
        #if RUST_CORE
        if RustCore.enabled, let v = RustCore.impliedVol(right, price: target, s: s, k: k, t: t, r: r, q: q) { return v }
        #endif
        guard t > 0, target > 0, s > 0, k > 0 else { return nil }
        var lo = 0.001, hi = 6.0
        let pLo = price(right, s: s, k: k, t: t, r: r, q: q, vol: lo), pHi = price(right, s: s, k: k, t: t, r: r, q: q, vol: hi)
        guard target > pLo - 1e-9, target < pHi else { return nil }
        for _ in 0..<80 {
            let mid = (lo + hi) / 2
            if price(right, s: s, k: k, t: t, r: r, q: q, vol: mid) > target { hi = mid } else { lo = mid }
            if hi - lo < 1e-6 { break }
        }
        return (lo + hi) / 2
    }

    /// Years from `now` to `expiry`.
    static func years(_ expiry: Date, from now: Date = Date()) -> Double { max(expiry.timeIntervalSince(now), 0) / (365 * 86400) }
}

// MARK: - Chain

struct OptionContract: Codable, Hashable, Identifiable, Sendable {
    var id: String              // contract symbol, e.g. AAPL261218C00200000
    var right: OptionRight
    var strike: Double
    var expiry: Date
    var bid: Double?, ask: Double?, last: Double?, change: Double?
    var volume: Int?, openInterest: Int?
    var sourceIV: Double?
    // Computed from the mid price (OptionChain.price()).
    var iv: Double?
    var greeks: OptionGreeks?
    var theo: Double?

    /// Mid of bid and ask; the last trade when there is no two-sided market.
    var mid: Double? {
        if let b = bid, let a = ask, b > 0, a > 0, a >= b { return (a + b) / 2 }
        if let a = ask, a > 0, (bid ?? 0) == 0 { return last.map { min($0, a) } ?? a / 2 }
        return last
    }
}

enum OptionModel: String, Codable, Sendable { case bsm, black76 }

struct OptionChain: Sendable {
    var symbol: String
    var underlying: Double          // spot (stocks) or the expiry's forward (Deribit)
    var expiries: [Date]
    var expiry: Date
    var calls: [OptionContract]
    var puts: [OptionContract]
    var source: String
    var asOf: Date
    var rate: Double
    var yield: Double
    var model: OptionModel
    var multiplier: Double          // 100 for US equity options, 1 for Deribit (one coin)
    var currency = "USD"

    var strikes: [Double] { Array(Set(calls.map(\.strike) + puts.map(\.strike))).sorted() }
    var carry: Double { model == .black76 ? rate : yield }

    func call(_ k: Double) -> OptionContract? { calls.first { $0.strike == k } }
    func put(_ k: Double) -> OptionContract? { puts.first { $0.strike == k } }
    func contract(_ r: OptionRight, _ k: Double) -> OptionContract? { r == .call ? call(k) : put(k) }

    /// Implied volatility, greeks and theoretical value for every contract.
    mutating func price(now: Date = Date()) {
        func fill(_ c: inout OptionContract) {
            let t = OptionMath.years(c.expiry, from: now)
            let iv = c.mid.flatMap { OptionMath.impliedVol(c.right, price: $0, s: underlying, k: c.strike, t: t, r: rate, q: carry) } ?? c.sourceIV
            c.iv = iv
            if let v = iv, v > 0 {
                c.greeks = OptionMath.greeks(c.right, s: underlying, k: c.strike, t: t, r: rate, q: carry, vol: v)
                c.theo = OptionMath.price(c.right, s: underlying, k: c.strike, t: t, r: rate, q: carry, vol: v)
            }
        }
        var c = calls, p = puts
        for i in c.indices { fill(&c[i]) }
        for i in p.indices { fill(&p[i]) }
        calls = c; puts = p
    }

    /// Strike nearest the underlying.
    var atmStrike: Double? { strikes.min { abs($0 - underlying) < abs($1 - underlying) } }

    /// Volatility at the money (average of the call and put there).
    var atmIV: Double? {
        guard let k = atmStrike else { return nil }
        let v = [call(k)?.iv, put(k)?.iv].compactMap { $0 }
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
}

/// Which venue serves options for a chart symbol.
enum OptionVenue: Equatable {
    case yahoo(String)          // Yahoo ticker
    case deribit(String)        // BTC, ETH
    case futures(String)        // no chain; theoretical only
    case none

    static func of(_ raw: String) -> OptionVenue {
        let s = raw.uppercased()
        if Expr.parse(raw) != nil || CapSeries.of(raw) != nil || SymbolMap.fredSeries(raw) != nil { return .none }
        let y0 = SymbolMap.yahoo(raw)
        let cryptoBase = CryptoDirectory.shared.resolve(raw)?.base ?? SymbolMap.cryptoProduct(raw)?.split(separator: "-").first.map(String.init)
            ?? (["-USD", "-USDT", "-USDC"].contains { y0.hasSuffix($0) } ? y0.split(separator: "-").first.map(String.init) : nil)
        if let base = cryptoBase {
            return ["BTC", "ETH"].contains(base) ? .deribit(base) : .none
        }
        if s.hasSuffix("1!") || s.hasSuffix("2!") || s.hasSuffix("=F") { return .futures(raw) }
        if SymbolMap.cnbcSymbol(raw) != nil || SymbolMap.dvolCurrency(raw) != nil || SymbolMap.unsupported(raw) { return .none }
        // Yahoo lists S&P 500 index options under ^SPX (the chart uses ^GSPC).
        let y = SymbolMap.yahoo(raw)
        return .yahoo(y == "^GSPC" ? "^SPX" : y)
    }
}

actor OptionsProvider {
    static let shared = OptionsProvider()
    private var cache: [String: (Date, OptionChain)] = [:]
    private var deribit: [String: (Date, [[String: Any]])] = [:]

    /// The chain for one expiry (the nearest when nil). Cached for 60 seconds.
    func chain(_ symbol: String, expiry: Date?, rate: Double, maxAge: TimeInterval = 60) async throws -> OptionChain {
        let key = "\(symbol)|\(expiry.map { Int($0.timeIntervalSince1970) } ?? 0)"
        if let (t, c) = cache[key], Date().timeIntervalSince(t) < maxAge { return c }
        var c: OptionChain
        switch OptionVenue.of(symbol) {
        case .yahoo(let y):
            // A connected broker's chain (real-time, Settings → Data sources) first; Yahoo's otherwise.
            if let b = await BrokerHub.shared.optionChain(symbol, expiry: expiry, rate: rate) { cache[key] = (Date(), b); return b }
            c = try await yahoo(symbol, y, expiry: expiry, rate: rate)
        case .deribit(let cur): c = try await deribitChain(symbol, cur, expiry: expiry)
        case .futures:
            throw DataError.badResponse("No free source has futures options chains. Use Strategy to price legs from a volatility you set.")
        case .none: throw DataError.badResponse("\(SymbolMap.display(symbol)) has no listed options")
        }
        c.price()
        cache[key] = (Date(), c)
        return c
    }

    // MARK: Yahoo

    private func yahoo(_ symbol: String, _ y: String, expiry: Date?, rate: Double) async throws -> OptionChain {
        var comps = URLComponents(string: "https://query2.finance.yahoo.com/v7/finance/options/\(y)")!
        // Yahoo dates an expiry at 00:00 UTC of its day.
        if let e = expiry { comps.queryItems = [.init(name: "date", value: String(Int(Self.utcDay(e).timeIntervalSince1970)))] }
        let o = try await FinancialsProvider.shared.yahooJSON(comps)
        guard let r = ((o["optionChain"] as? [String: Any])?["result"] as? [[String: Any]])?.first,
              let dates = r["expirationDates"] as? [NSNumber], !dates.isEmpty else {
            throw DataError.badResponse("No options for \(SymbolMap.display(symbol))")
        }
        let quote = r["quote"] as? [String: Any] ?? [:]
        let spot = Self.num(quote["regularMarketPrice"]) ?? 0
        let yieldPct = Self.num(quote["dividendYield"]) ?? (Self.num(quote["trailingAnnualDividendYield"]).map { $0 * 100 }) ?? 0
        let opts = (r["options"] as? [[String: Any]])?.first ?? [:]
        let exp = Self.closeOf(Date(timeIntervalSince1970: (Self.num(opts["expirationDate"]) ?? dates[0].doubleValue)))
        func parse(_ a: Any?, _ right: OptionRight) -> [OptionContract] {
            ((a as? [[String: Any]]) ?? []).compactMap { d in
                guard let k = Self.num(d["strike"]), let id = d["contractSymbol"] as? String else { return nil }
                return OptionContract(id: id, right: right, strike: k, expiry: exp,
                                      bid: Self.num(d["bid"]), ask: Self.num(d["ask"]), last: Self.num(d["lastPrice"]),
                                      change: Self.num(d["change"]), volume: Self.num(d["volume"]).map { Int($0) },
                                      openInterest: Self.num(d["openInterest"]).map { Int($0) }, sourceIV: Self.num(d["impliedVolatility"]))
            }
        }
        let marketTime = Self.num(quote["regularMarketTime"]).map { Date(timeIntervalSince1970: $0) } ?? Date()
        return OptionChain(symbol: symbol, underlying: spot, expiries: dates.map { Self.closeOf(Date(timeIntervalSince1970: $0.doubleValue)) },
                           expiry: exp, calls: parse(opts["calls"], .call), puts: parse(opts["puts"], .put),
                           source: "Yahoo (15 min delayed)", asOf: marketTime, rate: rate, yield: yieldPct / 100,
                           model: .bsm, multiplier: 100)
    }

    /// US equity options stop trading at 16:00 New York time on their expiry day.
    static func closeOf(_ utcMidnight: Date) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let ymd = cal.dateComponents([.year, .month, .day], from: utcMidnight)
        var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
        return ny.date(from: DateComponents(year: ymd.year, month: ymd.month, day: ymd.day, hour: 16)) ?? utcMidnight
    }

    /// 16:00 New York on the New York day of `d`.
    static func closeOf(nyDay d: Date) -> Date {
        var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
        let ymd = ny.dateComponents([.year, .month, .day], from: d)
        return ny.date(from: DateComponents(year: ymd.year, month: ymd.month, day: ymd.day, hour: 16)) ?? d
    }

    static func utcDay(_ d: Date) -> Date {
        var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
        let ymd = ny.dateComponents([.year, .month, .day], from: d)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: ymd) ?? d
    }

    // MARK: Deribit

    private func deribitChain(_ symbol: String, _ cur: String, expiry: Date?) async throws -> OptionChain {
        let rows: [[String: Any]]
        if let (t, r) = deribit[cur], Date().timeIntervalSince(t) < 30 { rows = r } else {
            let url = URL(string: "https://www.deribit.com/api/v2/public/get_book_summary_by_currency?currency=\(cur)&kind=option")!
            let (d, resp) = try await URLSession.shared.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], let r = o["result"] as? [[String: Any]] else {
                throw DataError.badResponse("Deribit options didn't load")
            }
            rows = r; deribit[cur] = (Date(), r)
        }
        // BTC-26DEC26-100000-C, expiring 08:00 UTC.
        let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.dateFormat = "dMMMyy"
        struct Row { let name: String; let exp: Date; let k: Double; let right: OptionRight; let d: [String: Any] }
        let parsed: [Row] = rows.compactMap { d in
            guard let n = d["instrument_name"] as? String else { return nil }
            let p = n.split(separator: "-")
            guard p.count == 4, let day = fmt.date(from: String(p[1]).capitalized), let k = Double(p[2]) else { return nil }
            return Row(name: n, exp: day.addingTimeInterval(8 * 3600), k: k, right: p[3] == "C" ? .call : .put, d: d)
        }
        let expiries = Array(Set(parsed.map(\.exp))).filter { $0 > Date() }.sorted()
        guard let first = expiries.first else { throw DataError.badResponse("No \(cur) options on Deribit") }
        let exp = expiry.flatMap { e in expiries.min { abs($0.timeIntervalSince(e)) < abs($1.timeIntervalSince(e)) } } ?? first
        let these = parsed.filter { $0.exp == exp }
        let index = these.compactMap { Self.num($0.d["estimated_delivery_price"]) }.first ?? 0
        let fwd = these.compactMap { Self.num($0.d["underlying_price"]) }.first ?? index
        // Deribit quotes in coins; shown in dollars at the index price.
        func usd(_ v: Any?) -> Double? { Self.num(v).map { $0 * index } }
        func contract(_ r: Row) -> OptionContract {
            OptionContract(id: r.name, right: r.right, strike: r.k, expiry: r.exp, bid: usd(r.d["bid_price"]), ask: usd(r.d["ask_price"]),
                           last: usd(r.d["last"]) ?? usd(r.d["mark_price"]), change: nil,
                           volume: Self.num(r.d["volume"]).map { Int($0.rounded()) }, openInterest: Self.num(r.d["open_interest"]).map { Int($0.rounded()) },
                           sourceIV: Self.num(r.d["mark_iv"]).map { $0 / 100 })
        }
        return OptionChain(symbol: symbol, underlying: fwd, expiries: expiries, expiry: exp,
                           calls: these.filter { $0.right == .call }.map(contract).sorted { $0.strike < $1.strike },
                           puts: these.filter { $0.right == .put }.map(contract).sorted { $0.strike < $1.strike },
                           source: "Deribit (live; forward for this expiry)", asOf: Date(), rate: 0, yield: 0,
                           model: .black76, multiplier: 1)
    }

    static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let d = v as? [String: Any] { return num(d["raw"]) }
        if let s = v as? String { return Double(s) }
        return nil
    }
}

// MARK: - Strategies

enum LegKind: String, Codable, CaseIterable, Sendable {
    case call = "C", put = "P", underlying = "U"
    var right: OptionRight? { self == .call ? .call : self == .put ? .put : nil }
    var name: String { self == .call ? "Call" : self == .put ? "Put" : "Shares" }
}

struct OptionLeg: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var kind: LegKind
    var quantity: Int               // + long, − short (contracts; shares for the underlying)
    var strike: Double              // the entry price for the underlying
    var expiry: Date
    var price: Double               // paid (long) or received (short), per share / coin
    var iv: Double
}

/// The payoff chart's zoom: the price range shown, and the P&L range when the user scaled that axis (else it fits).
struct PayoffView: Codable, Hashable, Sendable {
    var lo: Double
    var hi: Double
    var pnlLo: Double?
    var pnlHi: Double?

    /// At least 0.5% of spot wide, at most 20× spot, never below zero.
    static func clamped(_ lo: Double, _ hi: Double, spot: Double, pnlLo: Double? = nil, pnlHi: Double? = nil) -> PayoffView {
        let s = max(spot, 0.01)
        let w = min(max(hi - lo, s * 0.005), s * 20)
        var l = (lo + hi) / 2 - w / 2, h = l + w
        if l < 0 { h -= l; l = 0 }
        var pl = pnlLo, ph = pnlHi
        if let a = pl, let b = ph, b - a < 1 { let c = (a + b) / 2; pl = c - 0.5; ph = c + 0.5 }
        return PayoffView(lo: l, hi: h, pnlLo: pl, pnlHi: ph)
    }
}

struct OptionStrategy: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    /// Payoff chart zoom (nil: fit the strikes and spot). Saved with the strategy.
    var view: PayoffView?
    var name = "Strategy"
    var symbol: String
    var legs: [OptionLeg] = []
    var multiplier = 100.0
    var model: OptionModel = .bsm
    var rate = Defaults.optionRate
    var yield = 0.0
    var created = Date()
}

struct StrategyAnalysis: Sendable {
    var cost: Double                // > 0 debit, < 0 credit
    var maxProfit: Double?          // nil: unlimited
    var maxLoss: Double?            // nil: unlimited (as a negative number otherwise)
    var breakevens: [Double]
    var probProfit: Double?
    var greeks: OptionGreeks        // position greeks (× multiplier and quantity)
    var expiry: Date?               // first option expiry: "at expiry" is valued there
    var prices: [Double]
    var atExpiry: [Double]
    var atDate: [Double]
}

extension OptionStrategy {
    var firstExpiry: Date? { legs.filter { $0.kind != .underlying }.map(\.expiry).min() }

    /// Value of the position per unit at underlying `s` on `date` (legs past expiry at intrinsic value).
    func value(at s: Double, on date: Date, ivShift: Double = 0) -> Double {
        legs.reduce(0) { sum, l in
            // Shares count one by one; contracts are per unit and get the multiplier in pnl().
            guard let r = l.kind.right else { return sum + Double(l.quantity) * s / max(multiplier, 1) }
            let t = OptionMath.years(l.expiry, from: date)
            let v = OptionMath.price(r, s: s, k: l.strike, t: t, r: rate, q: model == .black76 ? rate : yield, vol: max(l.iv * (1 + ivShift), 0.001))
            return sum + Double(l.quantity) * v
        }
    }

    var entryCost: Double { legs.reduce(0) { $0 + Double($1.quantity) * ($1.kind == .underlying ? $1.strike / max(multiplier, 1) : $1.price) } }

    func pnl(at s: Double, on date: Date, ivShift: Double = 0) -> Double { (value(at: s, on: date, ivShift: ivShift) - entryCost) * multiplier }

    /// Position greeks now (or on `date`) at `spot`.
    func greeks(spot: Double, on date: Date = Date(), ivShift: Double = 0) -> OptionGreeks {
        legs.reduce(OptionGreeks()) { sum, l in
            guard let r = l.kind.right else { return sum + OptionGreeks(delta: Double(l.quantity)) }
            let g = OptionMath.greeks(r, s: spot, k: l.strike, t: OptionMath.years(l.expiry, from: date), r: rate,
                                      q: model == .black76 ? rate : yield, vol: max(l.iv * (1 + ivShift), 0.001))
            return sum + g * (Double(l.quantity) * multiplier)
        }
    }

    /// P&L curves at the first expiry and on `date`, max profit / loss, breakevens and the chance of a profit at
    /// expiry (log-normal at the legs' average volatility).
    func analyze(spot: Double, date: Date = Date(), ivShift: Double = 0, range: ClosedRange<Double>? = nil, points: Int = 241) -> StrategyAnalysis {
        #if RUST_CORE
        if RustCore.enabled, let a = RustCore.analyze(self, spot: spot, date: date, ivShift: ivShift, range: range, points: points) { return a }
        #endif
        let exp = firstExpiry ?? date.addingTimeInterval(30 * 86400)
        let strikes = legs.filter { $0.kind != .underlying }.map(\.strike)
        let lo0 = min(strikes.min() ?? spot, spot), hi0 = max(strikes.max() ?? spot, spot)
        let pad = max((hi0 - lo0) * 0.6, spot * 0.15)
        let r = range ?? max(lo0 - pad, 0)...(hi0 + pad)
        let xs = (0..<points).map { r.lowerBound + (r.upperBound - r.lowerBound) * Double($0) / Double(points - 1) }
        let atExp = xs.map { pnl(at: $0, on: exp, ivShift: ivShift) }
        let atDate = xs.map { pnl(at: $0, on: min(date, exp), ivShift: ivShift) }

        // Extremes over a wide range; a slope at the far ends means unlimited.
        let wide = (0...400).map { Double($0) / 400 * max(hi0, spot) * 4 }
        let vals = wide.map { pnl(at: $0, on: exp, ivShift: ivShift) }
        let n = wide.count
        let slopeHi = (vals[n - 1] - vals[n - 2]) / (wide[n - 1] - wide[n - 2])
        let maxP: Double? = slopeHi > 1e-6 ? nil : vals.max()
        let maxL: Double? = slopeHi < -1e-6 ? nil : vals.min()

        // Breakevens: where the expiry curve crosses zero (fine grid over the wide range).
        var be: [Double] = []
        for i in 1..<n where (vals[i - 1] < 0) != (vals[i] < 0) {
            let a = wide[i - 1], b = wide[i], fa = vals[i - 1], fb = vals[i]
            be.append(a + (b - a) * (-fa) / (fb - fa == 0 ? 1 : fb - fa))
        }

        // Probability of profit: log-normal at expiry.
        let ivs = legs.filter { $0.kind != .underlying }.map(\.iv)
        var pop: Double?
        let t = OptionMath.years(exp, from: date)
        if !ivs.isEmpty, t > 0, spot > 0 {
            let vol = max(ivs.reduce(0, +) / Double(ivs.count) * (1 + ivShift), 0.001)
            let q = model == .black76 ? rate : yield
            func cdf(_ x: Double) -> Double {
                x <= 0 ? 0 : OptionMath.ncdf((log(x / spot) - (rate - q - vol * vol / 2) * t) / (vol * t.squareRoot()))
            }
            let fine = (0...2000).map { Double($0) / 2000 * max(hi0, spot) * 4 }
            var p = 0.0
            for i in 1..<fine.count {
                let m = (fine[i - 1] + fine[i]) / 2
                if pnl(at: m, on: exp, ivShift: ivShift) > 0 { p += cdf(fine[i]) - cdf(fine[i - 1]) }
            }
            if pnl(at: fine.last! * 1.01, on: exp, ivShift: ivShift) > 0 { p += 1 - cdf(fine.last!) }
            pop = min(max(p, 0), 1)
        }
        return StrategyAnalysis(cost: entryCost * multiplier, maxProfit: maxP, maxLoss: maxL, breakevens: be, probProfit: pop,
                                greeks: greeks(spot: spot, on: min(date, exp), ivShift: ivShift), expiry: firstExpiry,
                                prices: xs, atExpiry: atExp, atDate: atDate)
    }
}

/// Ready-made strategies built around the money of a chain, in groups (the Strategies menu and `list_strategy_presets`).
enum StrategyPreset: String, CaseIterable, Identifiable {
    // Single legs
    case longCall = "Long call", longPut = "Long put", shortCall = "Short call", shortPut = "Short put (cash-secured)"
    // With shares
    case coveredCall = "Covered call", protectivePut = "Protective put", collar = "Collar"
    // Vertical spreads
    case bullCall = "Bull call spread", bearPut = "Bear put spread", bullPut = "Bull put spread (credit)", bearCall = "Bear call spread (credit)"
    // Volatility
    case straddle = "Long straddle", strangle = "Long strangle", shortStraddle = "Short straddle", shortStrangle = "Short strangle"
    case strip = "Strip", strap = "Strap"
    // Butterflies and condors
    case ironCondor = "Iron condor", reverseIronCondor = "Reverse iron condor", ironButterfly = "Iron butterfly"
    case butterfly = "Call butterfly", putButterfly = "Put butterfly", brokenWing = "Broken-wing butterfly", condor = "Call condor"
    // Ratios
    case callRatio = "Call ratio spread", putRatio = "Put ratio spread", callBackspread = "Call backspread", putBackspread = "Put backspread"
    // Synthetics and combos
    case syntheticLong = "Synthetic long", syntheticShort = "Synthetic short", riskReversal = "Risk reversal", jadeLizard = "Jade lizard"
    // Time spreads
    case calendar = "Call calendar", putCalendar = "Put calendar", diagonal = "Call diagonal"
    var id: String { rawValue }

    static let groups: [(String, [StrategyPreset])] = [
        ("Single legs", [.longCall, .longPut, .shortCall, .shortPut]),
        ("With shares", [.coveredCall, .protectivePut, .collar]),
        ("Vertical spreads", [.bullCall, .bearPut, .bullPut, .bearCall]),
        ("Volatility", [.straddle, .strangle, .shortStraddle, .shortStrangle, .strip, .strap]),
        ("Butterflies and condors", [.ironCondor, .reverseIronCondor, .ironButterfly, .butterfly, .putButterfly, .brokenWing, .condor]),
        ("Ratios", [.callRatio, .putRatio, .callBackspread, .putBackspread]),
        ("Synthetics and combos", [.syntheticLong, .syntheticShort, .riskReversal, .jadeLizard]),
        ("Time spreads", [.calendar, .putCalendar, .diagonal]),
    ]
    var group: String { Self.groups.first { $0.1.contains(self) }?.0 ?? "" }

    /// Market view, for the menu icon.
    var icon: String {
        switch self {
        case .longCall, .shortPut, .coveredCall, .bullCall, .bullPut, .syntheticLong, .riskReversal, .callBackspread, .strap, .jadeLizard: "arrow.up.right"
        case .longPut, .shortCall, .bearPut, .bearCall, .syntheticShort, .putBackspread, .strip: "arrow.down.right"
        case .straddle, .strangle, .reverseIronCondor: "arrow.up.and.down"
        case .shortStraddle, .shortStrangle, .ironCondor, .ironButterfly, .butterfly, .putButterfly, .brokenWing, .condor, .callRatio, .putRatio: "arrow.left.and.right"
        case .protectivePut, .collar: "shield"
        case .calendar, .putCalendar, .diagonal: "calendar"
        }
    }

    /// One line: what it is for.
    var blurb: String {
        switch self {
        case .longCall: "Bullish; risk limited to the premium"
        case .longPut: "Bearish; risk limited to the premium"
        case .shortCall: "Bearish to flat; collects premium, unlimited risk"
        case .shortPut: "Bullish to flat; collects premium, may buy the shares"
        case .coveredCall: "Own the shares, sell an out-of-the-money call for income"
        case .protectivePut: "Own the shares, buy a put as insurance"
        case .collar: "Shares with a bought put paid for by a sold call"
        case .bullCall: "Moderately bullish debit spread"
        case .bearPut: "Moderately bearish debit spread"
        case .bullPut: "Bullish credit spread below the price"
        case .bearCall: "Bearish credit spread above the price"
        case .straddle: "A big move either way; buys both at the money"
        case .strangle: "A big move either way, cheaper than a straddle"
        case .shortStraddle: "Price stays put; collects the most premium"
        case .shortStrangle: "Price stays in a range; wider than a short straddle"
        case .strip: "A big move, more likely down (2 puts, 1 call)"
        case .strap: "A big move, more likely up (2 calls, 1 put)"
        case .ironCondor: "Range-bound credit with limited risk"
        case .reverseIronCondor: "A move out of the range, limited risk"
        case .ironButterfly: "Pinned near the price, credit with limited risk"
        case .butterfly: "Pinned near the middle strike, cheap debit"
        case .putButterfly: "Same as a call butterfly, with puts"
        case .brokenWing: "Butterfly with a wider upper wing: little or no risk below"
        case .condor: "Range-bound debit spread with calls"
        case .callRatio: "Mildly bullish; sells two calls for each one bought"
        case .putRatio: "Mildly bearish; sells two puts for each one bought"
        case .callBackspread: "Strongly bullish; buys two calls for each one sold"
        case .putBackspread: "Strongly bearish; buys two puts for each one sold"
        case .syntheticLong: "Acts like owning shares"
        case .syntheticShort: "Acts like shorting shares"
        case .riskReversal: "Bullish: sells a put to buy a call"
        case .jadeLizard: "Short put plus a bear call spread; no risk above"
        case .calendar: "Price stays near the strike; sells near, buys later"
        case .putCalendar: "Same as a call calendar, with puts"
        case .diagonal: "Calendar with a higher short strike: mildly bullish"
        }
    }

    /// Legs: kind, quantity, strike offset in strike steps from the money, use a later expiry, and the target delta
    /// (absolute) used to pick the strike instead of the offset when the chain has greeks and width is 1.
    var legs: [(LegKind, Int, Int, Bool, Double?)] {
        switch self {
        case .longCall: [(.call, 1, 0, false, nil)]
        case .longPut: [(.put, 1, 0, false, nil)]
        case .shortCall: [(.call, -1, 2, false, 0.30)]
        case .shortPut: [(.put, -1, -2, false, 0.30)]
        case .coveredCall: [(.underlying, 100, 0, false, nil), (.call, -1, 2, false, 0.30)]
        case .protectivePut: [(.underlying, 100, 0, false, nil), (.put, 1, -2, false, 0.30)]
        case .collar: [(.underlying, 100, 0, false, nil), (.put, 1, -2, false, 0.25), (.call, -1, 2, false, 0.25)]
        case .bullCall: [(.call, 1, 0, false, nil), (.call, -1, 3, false, 0.30)]
        case .bearPut: [(.put, 1, 0, false, nil), (.put, -1, -3, false, 0.30)]
        case .bullPut: [(.put, -1, -1, false, 0.30), (.put, 1, -4, false, 0.15)]
        case .bearCall: [(.call, -1, 1, false, 0.30), (.call, 1, 4, false, 0.15)]
        case .straddle: [(.call, 1, 0, false, nil), (.put, 1, 0, false, nil)]
        case .strangle: [(.call, 1, 2, false, 0.25), (.put, 1, -2, false, 0.25)]
        case .shortStraddle: [(.call, -1, 0, false, nil), (.put, -1, 0, false, nil)]
        case .shortStrangle: [(.call, -1, 2, false, 0.20), (.put, -1, -2, false, 0.20)]
        case .strip: [(.call, 1, 0, false, nil), (.put, 2, 0, false, nil)]
        case .strap: [(.call, 2, 0, false, nil), (.put, 1, 0, false, nil)]
        case .ironCondor: [(.put, 1, -5, false, 0.10), (.put, -1, -2, false, 0.20), (.call, -1, 2, false, 0.20), (.call, 1, 5, false, 0.10)]
        case .reverseIronCondor: [(.put, -1, -5, false, 0.10), (.put, 1, -2, false, 0.25), (.call, 1, 2, false, 0.25), (.call, -1, 5, false, 0.10)]
        case .ironButterfly: [(.put, 1, -3, false, 0.20), (.put, -1, 0, false, nil), (.call, -1, 0, false, nil), (.call, 1, 3, false, 0.20)]
        case .butterfly: [(.call, 1, -2, false, nil), (.call, -2, 0, false, nil), (.call, 1, 2, false, nil)]
        case .putButterfly: [(.put, 1, 2, false, nil), (.put, -2, 0, false, nil), (.put, 1, -2, false, nil)]
        case .brokenWing: [(.call, 1, -2, false, nil), (.call, -2, 0, false, nil), (.call, 1, 4, false, nil)]
        case .condor: [(.call, 1, -3, false, nil), (.call, -1, -1, false, nil), (.call, -1, 1, false, nil), (.call, 1, 3, false, nil)]
        case .callRatio: [(.call, 1, 0, false, nil), (.call, -2, 3, false, 0.25)]
        case .putRatio: [(.put, 1, 0, false, nil), (.put, -2, -3, false, 0.25)]
        case .callBackspread: [(.call, -1, 0, false, nil), (.call, 2, 3, false, 0.25)]
        case .putBackspread: [(.put, -1, 0, false, nil), (.put, 2, -3, false, 0.25)]
        case .syntheticLong: [(.call, 1, 0, false, nil), (.put, -1, 0, false, nil)]
        case .syntheticShort: [(.call, -1, 0, false, nil), (.put, 1, 0, false, nil)]
        case .riskReversal: [(.put, -1, -2, false, 0.25), (.call, 1, 2, false, 0.25)]
        case .jadeLizard: [(.put, -1, -2, false, 0.30), (.call, -1, 2, false, 0.30), (.call, 1, 4, false, 0.15)]
        case .calendar: [(.call, -1, 0, false, nil), (.call, 1, 0, true, nil)]
        case .putCalendar: [(.put, -1, 0, false, nil), (.put, 1, 0, true, nil)]
        case .diagonal: [(.call, -1, 2, false, 0.30), (.call, 1, 0, true, nil)]
        }
    }
    /// Without the target deltas (older callers).
    var shape: [(LegKind, Int, Int, Bool)] { legs.map { ($0.0, $0.1, $0.2, $0.3) } }

    static func named(_ s: String) -> StrategyPreset? {
        let k = s.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        func norm(_ x: String) -> String { x.lowercased().replacingOccurrences(of: "-", with: " ") }
        return allCases.first { norm($0.rawValue) == k } ?? allCases.first { norm($0.rawValue).hasPrefix(k) }
            ?? allCases.first { norm($0.rawValue).replacingOccurrences(of: "long ", with: "") == k }
    }
}

// MARK: - Saved strategies (strategies.json)

enum StrategiesFile {
    static var url: URL { LocalWatchlists.url.deletingLastPathComponent().appendingPathComponent("strategies.json") }
    static func load() -> [OptionStrategy] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([OptionStrategy].self, from: d)) ?? []
    }
    static func save(_ s: [OptionStrategy]) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        guard let d = try? enc.encode(s) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }
}

// MARK: - Store

/// Option columns of the chain, in the user's order (prefs.json "options.columns").
enum OptionColumn: String, CaseIterable, Identifiable, Codable {
    case bid, ask, mid, last, change, volume, openInterest = "oi", iv, delta, gamma, theta, vega, rho, theo
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bid: "Bid"; case .ask: "Ask"; case .mid: "Mid"; case .last: "Last"; case .change: "Chg"; case .volume: "Vol"
        case .openInterest: "Open int"; case .iv: "IV"; case .delta: "Delta"; case .gamma: "Gamma"; case .theta: "Theta"
        case .vega: "Vega"; case .rho: "Rho"; case .theo: "Theo"
        }
    }
}

@MainActor @Observable
final class OptionsState {
    var chain: OptionChain?
    var expiry: Date?
    var loading = false
    var error: String?
    var strategy = OptionStrategy(symbol: "")
    var saved: [OptionStrategy] = StrategiesFile.load()
    var daysForward = 0.0            // the "now" curve's date, in days from today
    var ivShift = 0.0                // −0.5…+0.5
    var spotOverride: Double?        // futures: no chain, the chart's last price
    var defaultIV = 0.3
    /// Phone: the chain shows the greeks instead of the prices.
    var phoneGreeks = false

    var spot: Double { chain?.underlying ?? spotOverride ?? 0 }
    /// Phones get their own, shorter column set (three a side fit the screen).
    static let columnsKey = Platform.isPhone ? "options.columns.phone" : "options.columns"
    static let defaultColumns = Platform.isPhone ? Defaults.optionColumnsPhone : Defaults.optionColumns
    var columns: [OptionColumn] {
        get {
            if Platform.isPhone, phoneGreeks { return Defaults.optionColumnsPhoneGreeks }
            return (LocalPrefs.shared.object(forKey: Self.columnsKey) as? [String])?.compactMap(OptionColumn.init(rawValue:)) ?? Self.defaultColumns
        }
        set { LocalPrefs.shared.set(newValue.map(\.rawValue), forKey: Self.columnsKey); colsVersion += 1 }
    }
    var strikeCount: Int {
        get { _ = colsVersion; return (LocalPrefs.shared.object(forKey: "options.strikes") as? Int) ?? Defaults.optionStrikes }
        set { LocalPrefs.shared.set(newValue, forKey: "options.strikes"); colsVersion += 1 }
    }
    var allStrikes: Bool {
        get { _ = colsVersion; return (LocalPrefs.shared.object(forKey: "options.allStrikes") as? Bool) ?? Defaults.optionAllStrikes }
        set { LocalPrefs.shared.set(newValue, forKey: "options.allStrikes"); colsVersion += 1 }
    }
    var twoSidedOnly: Bool {
        get { _ = colsVersion; return (LocalPrefs.shared.object(forKey: "options.twoSided") as? Bool) ?? Defaults.optionTwoSidedOnly }
        set { LocalPrefs.shared.set(newValue, forKey: "options.twoSided"); colsVersion += 1 }
    }
    var strategyWidth: Double {
        get { _ = colsVersion; return (LocalPrefs.shared.object(forKey: "options.strategyWidth") as? Double) ?? Defaults.optionStrategyWidth }
        set { LocalPrefs.shared.set(newValue, forKey: "options.strategyWidth"); colsVersion += 1 }
    }
    /// Increases with each chain request: an answer that arrives after a newer request is dropped.
    var requestSeq = 0
    private var colsVersion = 0
    var evaluationDate: Date { Date().addingTimeInterval(daysForward * 86400) }

    func analysis() -> StrategyAnalysis? {
        guard !strategy.legs.isEmpty, spot > 0 else { return nil }
        return strategy.analyze(spot: spot, date: evaluationDate, ivShift: ivShift, range: strategy.view.map { $0.lo...$0.hi })
    }

    /// Sets the payoff zoom on the strategy, and on its saved copy (strategies.json) when it is a saved one.
    func setPayoffView(_ v: PayoffView?) {
        guard strategy.view != v else { return }
        strategy.view = v
        if let i = saved.firstIndex(where: { $0.id == strategy.id }) { saved[i].view = v; persistSoon() }
    }
    private var persistTask: Task<Void, Never>?
    private func persistSoon() {
        persistTask?.cancel()
        persistTask = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { persist() } }
    }

    func persist() { StrategiesFile.save(saved) }
}

extension Store {
    /// Annual risk-free rate: the 13-week T-bill (^IRX), else the default.
    func riskFreeRate() async -> Double {
        if let b = try? await BarCache.shared.bars("^IRX", .d1, maxAge: 3600, provider: dataProvider), let last = b.last?.close, last > 0, last < 20 {
            return last / 100
        }
        return Defaults.optionRate
    }

    /// Loads the chain of the chart's symbol (or `symbol`) for an expiry.
    func loadOptionChain(symbol: String? = nil, expiry: Date? = nil, force: Bool = false) async {
        let o = options
        guard let sym = symbol ?? selectedSymbol else { return }
        o.requestSeq += 1
        let seq = o.requestSeq
        o.loading = true; o.error = nil
        defer { if seq == o.requestSeq { o.loading = false } }
        if o.strategy.symbol != sym { o.strategy = OptionStrategy(symbol: sym); o.daysForward = 0; o.ivShift = 0 }
        if case .futures = OptionVenue.of(sym) {
            o.chain = nil
            let b = try? await BarCache.shared.bars(sym, .d1, maxAge: 60, provider: dataProvider)
            o.spotOverride = b?.last?.close
            o.strategy.model = .black76; o.strategy.multiplier = SymbolMap.futuresMultiplier(sym)
            o.strategy.rate = await riskFreeRate()
            if let b, let hv = Self.realizedVol(b) { o.defaultIV = hv }
            o.error = "No free source has futures options chains: add legs below and they're priced from the volatility you set (Black-76)."
            return
        }
        do {
            let rate = await riskFreeRate()
            var want = expiry ?? o.expiry.flatMap { e in o.chain?.symbol == sym ? e : nil }
            var c = try await OptionsProvider.shared.chain(sym, expiry: want, rate: rate, maxAge: force ? 0 : 60)
            if want == nil, let target = c.expiries.min(by: { abs(OptionDays.dteValue($0) - Defaults.optionDays) < abs(OptionDays.dteValue($1) - Defaults.optionDays) }),
               target != c.expiry {
                // First look at a symbol: the expiry nearest a month out, not this week's.
                want = target
                c = try await OptionsProvider.shared.chain(sym, expiry: target, rate: rate, maxAge: force ? 0 : 60)
            }
            // A newer request (another expiry clicked meanwhile) wins.
            guard seq == o.requestSeq else { return }
            o.chain = c; o.expiry = c.expiry; o.spotOverride = nil
            o.strategy.model = c.model; o.strategy.multiplier = c.multiplier; o.strategy.rate = c.rate; o.strategy.yield = c.yield
            if let v = c.atmIV { o.defaultIV = v }
        } catch {
            guard seq == o.requestSeq else { return }
            o.chain = nil; o.error = error.localizedDescription
        }
    }

    /// Adds a leg from the chain: buy at the ask, sell at the bid (the mid when that side is empty).
    func addOptionLeg(_ c: OptionContract, quantity: Int) {
        let o = options
        let px = (quantity > 0 ? c.ask : c.bid).flatMap { $0 > 0 ? $0 : nil } ?? c.mid ?? c.theo ?? 0
        if let i = o.strategy.legs.firstIndex(where: { $0.kind.right == c.right && $0.strike == c.strike && $0.expiry == c.expiry }) {
            o.strategy.legs[i].quantity += quantity
            if o.strategy.legs[i].quantity == 0 { o.strategy.legs.remove(at: i) }
        } else {
            o.strategy.legs.append(OptionLeg(kind: c.right == .call ? .call : .put, quantity: quantity, strike: c.strike, expiry: c.expiry,
                                             price: px, iv: c.iv ?? c.sourceIV ?? o.defaultIV))
        }
    }

    /// A leg priced by the model (futures, or a strike or expiry not in the loaded chain).
    func addTheoreticalLeg(_ kind: LegKind, quantity: Int, strike: Double, expiry: Date, iv: Double? = nil) {
        let o = options
        if kind == .underlying {
            o.strategy.legs.append(OptionLeg(kind: .underlying, quantity: quantity, strike: strike, expiry: expiry, price: strike, iv: 0)); return
        }
        if let c = o.chain, Calendar.current.isDate(c.expiry, inSameDayAs: expiry), let k = c.contract(kind.right!, strike), iv == nil {
            addOptionLeg(k, quantity: quantity); return
        }
        let v = iv ?? o.defaultIV
        let s = o.strategy
        let px = OptionMath.price(kind.right!, s: o.spot, k: strike, t: OptionMath.years(expiry), r: s.rate, q: s.model == .black76 ? s.rate : s.yield, vol: v)
        o.strategy.legs.append(OptionLeg(kind: kind, quantity: quantity, strike: strike, expiry: expiry, price: px, iv: v))
    }

    /// Builds a preset around the money of the loaded chain (or the futures price).
    func applyPreset(_ p: StrategyPreset, width: Int = 1) async {
        let o = options
        let sym = o.strategy.symbol.isEmpty ? (selectedSymbol ?? "") : o.strategy.symbol
        var s = OptionStrategy(symbol: sym)
        s.model = o.strategy.model; s.multiplier = o.strategy.multiplier; s.rate = o.strategy.rate; s.yield = o.strategy.yield
        s.name = p.rawValue
        o.strategy = s
        let strikes: [Double]
        if let c = o.chain { strikes = c.strikes } else {
            // Futures: strikes every ~1% around the price.
            let step = Self.niceStep(o.spot * 0.01)
            let atm = (o.spot / step).rounded() * step
            strikes = (-20...20).map { atm + Double($0) * step }
        }
        guard !strikes.isEmpty, o.spot > 0 else { return }
        let atmIdx = strikes.indices.min { abs(strikes[$0] - o.spot) < abs(strikes[$1] - o.spot) } ?? 0
        var nextExpiry: Date?
        if p.shape.contains(where: { $0.3 }), let c = o.chain, let i = c.expiries.firstIndex(of: c.expiry), i + 1 < c.expiries.count {
            nextExpiry = c.expiries[min(i + 2, c.expiries.count - 1)]
        }
        let firstExpiry = o.chain?.expiry ?? Date().addingTimeInterval(30 * 86400)
        var nextChain: OptionChain?
        if let ne = nextExpiry { nextChain = try? await OptionsProvider.shared.chain(sym, expiry: ne, rate: s.rate) }
        for (kind, q, off, later, target) in p.legs {
            var k = strikes[min(max(atmIdx + off * width, 0), strikes.count - 1)]
            // Pick by delta when the chain has greeks (e.g. the 20-delta short strikes of a strangle), on the side
            // the offset points to, keeping the leg off the money.
            if width == 1, let target, let c = o.chain, let r = kind.right {
                let side = (r == .call ? c.calls : c.puts).filter { off > 0 ? $0.strike > o.spot : $0.strike < o.spot }
                if let best = side.filter({ $0.greeks != nil && ($0.bid ?? 0) + ($0.ask ?? 0) > 0 })
                    .min(by: { abs(abs($0.greeks!.delta) - target) < abs(abs($1.greeks!.delta) - target) }) {
                    k = best.strike
                }
            }
            let mult = kind == .underlying ? q * Int(max(o.strategy.multiplier, 1)) / 100 : q
            if kind == .underlying { addTheoreticalLeg(.underlying, quantity: mult, strike: o.spot, expiry: firstExpiry); continue }
            if later, let nc = nextChain, let c = nc.contract(kind.right!, k) {
                let px = (q > 0 ? c.ask : c.bid).flatMap { $0 > 0 ? $0 : nil } ?? c.mid ?? 0
                o.strategy.legs.append(OptionLeg(kind: kind, quantity: q, strike: k, expiry: nc.expiry, price: px, iv: c.iv ?? o.defaultIV))
            } else if later {
                addTheoreticalLeg(kind, quantity: q, strike: k, expiry: firstExpiry.addingTimeInterval(28 * 86400))
            } else {
                addTheoreticalLeg(kind, quantity: q, strike: k, expiry: firstExpiry)
            }
        }
    }

    /// Annualized volatility of the last 30 daily closes (the volatility futures legs start from).
    static func realizedVol(_ bars: [Bar]) -> Double? {
        let c = bars.suffix(31).map(\.close).filter { $0 > 0 }
        guard c.count > 10 else { return nil }
        let r = zip(c.dropFirst(), c).map { log($0 / $1) }
        let m = r.reduce(0, +) / Double(r.count)
        let v = (r.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(r.count - 1)).squareRoot() * 252.squareRoot()
        return v > 0.01 ? v : nil
    }

    static func niceStep(_ x: Double) -> Double {
        guard x > 0 else { return 1 }
        let p = pow(10, floor(log10(x)))
        for m in [1.0, 2.0, 2.5, 5.0, 10.0] where m * p >= x { return m * p }
        return 10 * p
    }

    func saveStrategy(name: String) {
        let o = options
        var s = o.strategy; s.name = name; s.created = Date()
        if let i = o.saved.firstIndex(where: { $0.name == name && $0.symbol == s.symbol }) { s.id = o.saved[i].id; o.saved[i] = s } else { s.id = UUID(); o.saved.append(s) }
        o.strategy = s
        o.persist()
    }

    func deleteStrategy(_ id: UUID) {
        options.saved.removeAll { $0.id == id }; options.persist()
    }

    func loadStrategy(_ s: OptionStrategy) async {
        if selectedSymbol != s.symbol { selectedSymbol = s.symbol }
        let exp = s.legs.filter { $0.kind != .underlying }.map(\.expiry).min()
        await loadOptionChain(symbol: s.symbol, expiry: exp)
        options.strategy = s
    }
}

/// Expiry dates as shown and passed around: YYYY-MM-DD in New York time, and days left.
enum OptionDays {
    static let nyDay: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/New_York"); return f
    }()

    static func day(_ d: Date) -> String { nyDay.string(from: d) }
    static func dteValue(_ d: Date) -> Double { d.timeIntervalSinceNow / 86400 }
    /// Days to expiry: calendar days from today to the expiry date, both in New York time (Dec 12 → Jan 8 is 27).
    static func dte(_ d: Date, from now: Date = Date()) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return max(cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0, 0)
    }
    /// "Jan 8 '27": the expiry as shown in the app (always with the year, so contracts a year apart don't look alike).
    static func label(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "America/New_York")
        f.dateFormat = "MMM d ''yy"
        return f.string(from: d)
    }
    static func year(_ d: Date) -> Int {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal.component(.year, from: d)
    }
}
