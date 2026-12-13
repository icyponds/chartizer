import SwiftUI

// MARK: - Data
//
// earnings view. Sources (all free):
//  • Yahoo fundamentals-timeseries: reported revenue and GAAP diluted EPS, quarterly and annual (no login needed).
//  • Yahoo quoteSummary (needs a cookie + "crumb", fetched anonymously): market cap, trailing/forward P/E,
//    analyst EPS/revenue estimates (avg/high/low/# analysts) for this and next quarter and year,
//    and adjusted EPS actual vs. estimate for the last 4 quarters; its "earnings" module has revenue from the
//    latest earnings releases, which fills quarters reported before the 10-Q/10-K is filed.
//  • Nasdaq analyst forecasts: consensus EPS for the next ~5 quarters and 2 fiscal years (adds the periods Yahoo
//    doesn't have).

struct Estimate: Sendable { var avg: Double?, high: Double?, low: Double?, count: Int? }

struct FinPeriod: Identifiable, Sendable {
    var id: String { key }
    let key: String          // "yyyy-MM" of the period end
    let end: Date
    var isEstimate = false
    var epsActual: Double?   // adjusted EPS, as analysts report it
    var epsGAAP: Double?     // GAAP diluted EPS from filings
    var epsEst: Estimate?
    var revenue: Double?
    var revEst: Estimate?
    /// Revenue taken from the earnings release because the quarterly filing isn't out yet.
    var revenueFromRelease = false
    var eps: Double? { epsActual ?? epsGAAP }
}

struct Financials: Sendable {
    var name: String?
    var currency: String?
    var marketCap: Double?
    var trailingPE: Double?
    var forwardPE: Double?
    var trailingEPS: Double?
    var forwardEPS: Double?
    var nextEarnings: Date?
    var nextEarningsIsEstimate = false
    var dividendYield: Double?      // fraction, e.g. 0.0052
    var dividendRate: Double?       // annual $ per share
    var exDividendDate: Date?
    var dividendPayDate: Date?
    var payoutRatio: Double?        // fraction of earnings paid as dividends
    var quarterly: [FinPeriod] = []
    var annual: [FinPeriod] = []
    /// Reported line items by series name ("quarterlyTotalRevenue", "annualNetIncome", …), oldest first.
    var statements: [String: [FinPoint]] = [:]
    var fromSEC = false
    /// Revenue per quarter from Yahoo's earnings module (latest releases), oldest first.
    var releaseRevenue: [Double] = []
    /// Where forward estimates came from ("Yahoo", "Nasdaq").
    var estimateSources: [String] = []
}

struct FinPoint: Sendable { let date: Date; let value: Double }

actor FinancialsProvider {
    static let shared = FinancialsProvider()
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral          // in-memory cookies only
        c.timeoutIntervalForRequest = 15
        c.httpCookieAcceptPolicy = .always
        return URLSession(configuration: c)
    }()
    private let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    private var crumb: String?
    private var cache: [String: (Date, Financials)] = [:]

    private func get(_ url: URL) async throws -> (Data, Int) {
        var r = URLRequest(url: url)
        r.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (d, resp) = try await session.data(for: r)
        return (d, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func json(_ url: URL) async throws -> [String: Any] {
        let (d, code) = try await get(url)
        guard code == 200, let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            throw DataError.badResponse("HTTP \(code) from \(url.host ?? "Yahoo")")
        }
        return o
    }

    private func getCrumb(force: Bool = false) async throws -> String {
        if let crumb, !force { return crumb }
        _ = try? await get(URL(string: "https://fc.yahoo.com")!)             // sets the anonymous session cookie
        let (d, code) = try await get(URL(string: "https://query1.finance.yahoo.com/v1/test/getcrumb")!)
        let c = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard code == 200, !c.isEmpty, !c.contains("<") else { throw DataError.badResponse("Yahoo refused the session (HTTP \(code))") }
        crumb = c
        return c
    }

    /// A Yahoo API call with the session crumb (retried once with a new session). Also used by the options chain.
    func yahooJSON(_ comps: URLComponents) async throws -> [String: Any] {
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let crumb = try await getCrumb(force: attempt > 0)
                var c = comps
                c.queryItems = (c.queryItems ?? []) + [.init(name: "crumb", value: crumb)]
                return try await json(c.url!)
            } catch { lastError = error }
        }
        throw lastError ?? DataError.badResponse("Yahoo request failed")
    }

    func load(_ raw: String) async throws -> Financials {
        let sym = SymbolMap.yahoo(raw)
        if let (t, f) = cache[sym], Date().timeIntervalSince(t) < 30 * 60 { return f }
        async let series = timeseries(sym)
        async let summary = quoteSummary(sym)
        async let filings = SECFacts.shared.series(raw)
        async let forecasts = nasdaqForecasts(sym)
        var ts = (try? await series) ?? [:]
        var f = (try? await summary) ?? Financials()
        // SEC filings: up to ~10 years of quarterly/annual revenue, GAAP EPS and income lines. They replace Yahoo's
        // timeseries, which is often empty or only covers the last 4–5 quarters.
        let sec = await filings
        for (k, v) in sec where !v.isEmpty { ts[k] = v }
        f.fromSEC = !sec.isEmpty
        f.statements = ts.mapValues { $0.map { FinPoint(date: $0.0, value: $0.1) } }
        if ts.isEmpty && f.marketCap == nil { throw DataError.badResponse("No financial data for \(SymbolMap.display(raw))") }
        merge(&f, ts)
        fillFromReleases(&f)
        addForecasts(&f, await forecasts)
        cache[sym] = (Date(), f)
        return f
    }

    // MARK: timeseries

    private typealias Series = [String: [(Date, Double)]]

    private func timeseries(_ sym: String) async throws -> Series {
        let types = ["quarterlyDilutedEPS", "quarterlyTotalRevenue", "annualDilutedEPS", "annualTotalRevenue"]
        var c = URLComponents(string: "https://query2.finance.yahoo.com/ws/fundamentals-timeseries/v1/finance/timeseries/\(sym)")!
        c.queryItems = [.init(name: "symbol", value: sym), .init(name: "type", value: types.joined(separator: ",")),
                        .init(name: "period1", value: "493590046"),
                        .init(name: "period2", value: String(Int(Date().timeIntervalSince1970)))]
        let o = try await json(c.url!)
        let results = ((o["timeseries"] as? [String: Any])?["result"] as? [[String: Any]]) ?? []
        var out: Series = [:]
        for r in results {
            guard let type = ((r["meta"] as? [String: Any])?["type"] as? [String])?.first,
                  let rows = r[type] as? [Any] else { continue }
            out[type] = rows.compactMap { row in
                guard let row = row as? [String: Any], let d = row["asOfDate"] as? String, let date = Self.ymd.date(from: d),
                      let v = num((row["reportedValue"] as? [String: Any])?["raw"]) else { return nil }
                return (date, v)
            }
        }
        return out
    }

    // MARK: quoteSummary

    private func quoteSummary(_ sym: String) async throws -> Financials {
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let crumb = try await getCrumb(force: attempt > 0)
                var c = URLComponents(string: "https://query2.finance.yahoo.com/v10/finance/quoteSummary/\(sym)")!
                c.queryItems = [.init(name: "modules", value: "price,summaryDetail,defaultKeyStatistics,earningsTrend,earningsHistory,calendarEvents,earnings"),
                                .init(name: "crumb", value: crumb)]
                let o = try await json(c.url!)
                guard let r = ((o["quoteSummary"] as? [String: Any])?["result"] as? [[String: Any]])?.first else {
                    throw DataError.badResponse("No summary for \(sym)")
                }
                return parseSummary(r)
            } catch { lastError = error }
        }
        throw lastError ?? DataError.badResponse("Yahoo summary failed")
    }

    /// Yahoo wraps numbers as {"raw": 1.23, "fmt": "1.23"}; accept either that or a bare number.
    private func raw(_ d: Any?, _ key: String) -> Double? {
        guard let v = (d as? [String: Any])?[key] else { return nil }
        if let wrapped = v as? [String: Any] { return num(wrapped["raw"]) }
        return num(v)
    }

    private func parseSummary(_ r: [String: Any]) -> Financials {
        var f = Financials()
        let price = r["price"] as? [String: Any]
        let sd = r["summaryDetail"]
        let ks = r["defaultKeyStatistics"]
        f.name = price?["longName"] as? String ?? price?["shortName"] as? String
        f.currency = price?["financialCurrency"] as? String ?? price?["currency"] as? String
        f.marketCap = raw(price, "marketCap") ?? raw(sd, "marketCap")
        f.trailingPE = raw(sd, "trailingPE")
        f.forwardPE = raw(sd, "forwardPE") ?? raw(ks, "forwardPE")
        f.trailingEPS = raw(ks, "trailingEps")
        f.forwardEPS = raw(ks, "forwardEps")
        if let ce = (r["calendarEvents"] as? [String: Any])?["earnings"] as? [String: Any],
           let first = (ce["earningsDate"] as? [Any])?.first, let t = num((first as? [String: Any])?["raw"]) {
            f.nextEarnings = Date(timeIntervalSince1970: t)
            f.nextEarningsIsEstimate = (ce["isEarningsDateEstimate"] as? Bool) ?? false
        }
        let cal = r["calendarEvents"]
        f.exDividendDate = raw(cal, "exDividendDate").map { Date(timeIntervalSince1970: $0) }
        f.dividendPayDate = raw(cal, "dividendDate").map { Date(timeIntervalSince1970: $0) }
        f.dividendYield = raw(sd, "dividendYield") ?? raw(sd, "trailingAnnualDividendYield")
        f.dividendRate = raw(sd, "dividendRate") ?? raw(sd, "trailingAnnualDividendRate")
        f.payoutRatio = raw(sd, "payoutRatio")

        // Last 4 quarters: adjusted EPS actual vs. consensus.
        for h in ((r["earningsHistory"] as? [String: Any])?["history"] as? [[String: Any]]) ?? [] {
            guard let t = raw(h, "quarter") else { continue }
            let end = Date(timeIntervalSince1970: t)
            var p = FinPeriod(key: Self.key(end), end: end)
            p.epsActual = raw(h, "epsActual")
            if let e = raw(h, "epsEstimate") { p.epsEst = Estimate(avg: e) }
            f.quarterly.append(p)
        }

        // Revenue in the latest earnings releases (last 4 quarters, oldest first).
        let chart = ((r["earnings"] as? [String: Any])?["financialsChart"] as? [String: Any])?["quarterly"] as? [[String: Any]]
        f.releaseRevenue = (chart ?? []).compactMap { raw($0, "revenue") }

        // Forward estimates: this/next quarter (0q, +1q) and this/next fiscal year (0y, +1y).
        for t in ((r["earningsTrend"] as? [String: Any])?["trend"] as? [[String: Any]]) ?? [] {
            guard let period = t["period"] as? String, let ed = t["endDate"] as? String, let end = Self.ymd.date(from: ed) else { continue }
            let ee = t["earningsEstimate"], re = t["revenueEstimate"]
            func est(_ d: Any?) -> Estimate? {
                let e = Estimate(avg: raw(d, "avg"), high: raw(d, "high"), low: raw(d, "low"), count: raw(d, "numberOfAnalysts").map { Int($0) })
                return e.avg == nil ? nil : e
            }
            var p = FinPeriod(key: Self.key(end), end: end, isEstimate: true)
            p.epsEst = est(ee)
            p.revEst = est(re)
            if period.hasSuffix("q") { f.quarterly.append(p) } else if period.hasSuffix("y") { f.annual.append(p) }
        }
        return f
    }

    // MARK: releases and forecasts

    /// Quarters reported in an earnings release but not yet filed (no 10-Q/10-K, so no revenue from SEC or Yahoo's
    /// timeseries): take revenue from the release. The release's quarters line up with the latest reported quarters;
    /// that alignment is only trusted when the quarters both sources have agree within 1%.
    private func fillFromReleases(_ f: inout Financials) {
        let rel = f.releaseRevenue
        guard !rel.isEmpty else { return }
        let reported = f.quarterly.indices.filter { !f.quarterly[$0].isEstimate }.sorted { f.quarterly[$0].end < f.quarterly[$1].end }
        let tail = Array(reported.suffix(rel.count))
        guard tail.count == rel.count else { return }
        var matches = 0
        for (i, v) in zip(tail, rel) {
            if let known = f.quarterly[i].revenue {
                guard abs(known - v) <= 0.01 * abs(known) else { return }
                matches += 1
            }
        }
        guard matches > 0 else { return }
        for (i, v) in zip(tail, rel) where f.quarterly[i].revenue == nil {
            f.quarterly[i].revenue = v
            f.quarterly[i].revenueFromRelease = true
        }
        // A fiscal year whose 4 quarters are all reported but whose annual report isn't filed: revenue is their sum.
        for i in f.annual.indices where f.annual[i].revenue == nil {
            let end = f.annual[i].end
            let qs = f.quarterly.filter { !$0.isEstimate && $0.end <= end.addingTimeInterval(86400 * 5) && $0.end > end.addingTimeInterval(-86400 * 360) }
            let revs = qs.compactMap(\.revenue)
            guard qs.count == 4, revs.count == 4, qs.contains(where: \.revenueFromRelease) else { continue }
            f.annual[i].revenue = revs.reduce(0, +)
            f.annual[i].revenueFromRelease = true
            f.annual[i].isEstimate = false
        }
    }

    private struct Forecast { let end: Date; let annual: Bool; let est: Estimate }

    /// Nasdaq's consensus EPS forecasts (US listings): fills periods Yahoo has no estimate for, and adds the later ones.
    private func nasdaqForecasts(_ sym: String) async -> [Forecast] {
        guard !sym.contains("."), !sym.contains("^"), !sym.contains("="), !sym.contains("-"),
              let url = URL(string: "https://api.nasdaq.com/api/analyst/\(sym)/earnings-forecast") else { return [] }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (d, _) = try? await session.data(for: req),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let data = o["data"] as? [String: Any] else { return [] }
        let monthYear: DateFormatter = {
            let f = DateFormatter(); f.dateFormat = "MMM yyyy"; f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC"); return f
        }()
        var out: [Forecast] = []
        for (key, annual) in [("quarterlyForecast", false), ("yearlyForecast", true)] {
            for row in ((data[key] as? [String: Any])?["rows"] as? [[String: Any]]) ?? [] {
                guard let label = row["fiscalEnd"] as? String, let start = monthYear.date(from: label),
                      let avg = num(row["consensusEPSForecast"]) else { continue }
                // The period ends on the last day of that month.
                let end = Calendar.utc.date(byAdding: DateComponents(month: 1, day: -1), to: start) ?? start
                out.append(Forecast(end: end, annual: annual,
                                    est: Estimate(avg: avg, high: num(row["highEPSForecast"]), low: num(row["lowEPSForecast"]),
                                                  count: num(row["noOfEstimates"]).map { Int($0) })))
            }
        }
        return out
    }

    private func addForecasts(_ f: inout Financials, _ list: [Forecast]) {
        if f.quarterly.contains(where: \.isEstimate) || f.annual.contains(where: \.isEstimate) { f.estimateSources.append("Yahoo") }
        var used = false
        // Different sources sometimes count EPS differently (GAAP vs adjusted, or a shifted fiscal year). Only add
        // Nasdaq's periods when it agrees with Yahoo within 8% on the periods both have.
        func agrees(_ periods: [FinPeriod], annual: Bool) -> Bool {
            for fc in list where fc.annual == annual {
                guard let y = periods.first(where: { $0.key == Self.key(fc.end) && $0.isEstimate })?.epsEst?.avg, let n = fc.est.avg else { continue }
                if abs(y - n) > 0.08 * max(abs(y), abs(n), 0.05) { return false }
            }
            return true
        }
        let okQ = agrees(f.quarterly, annual: false), okY = agrees(f.annual, annual: true)
        for fc in list where fc.annual ? okY : okQ {
            let k = Self.key(fc.end)
            func apply(_ periods: inout [FinPeriod]) {
                if let i = periods.firstIndex(where: { $0.key == k }) {
                    guard periods[i].isEstimate, periods[i].epsEst == nil else { return }
                    periods[i].epsEst = fc.est; used = true
                } else if !periods.contains(where: { !$0.isEstimate && $0.end >= fc.end }) {
                    periods.append(FinPeriod(key: k, end: fc.end, isEstimate: true, epsEst: fc.est)); used = true
                }
            }
            if fc.annual { apply(&f.annual) } else { apply(&f.quarterly) }
        }
        if used {
            f.estimateSources.append("Nasdaq")
            f.quarterly.sort { $0.end < $1.end }
            f.annual.sort { $0.end < $1.end }
        }
    }

    // MARK: merge

    private func merge(_ f: inout Financials, _ ts: Series) {
        func fold(_ list: inout [FinPeriod], eps: [(Date, Double)]?, rev: [(Date, Double)]?) {
            var byKey: [String: FinPeriod] = [:]
            for p in list {
                if var q = byKey[p.key] {
                    q.epsActual = q.epsActual ?? p.epsActual
                    if let e = p.epsEst { q.epsEst = (q.epsEst?.high != nil) ? q.epsEst : e }
                    q.revEst = q.revEst ?? p.revEst
                    q.isEstimate = q.isEstimate && p.isEstimate
                    byKey[p.key] = q
                } else { byKey[p.key] = p }
            }
            for (d, v) in eps ?? [] {
                let k = Self.key(d)
                var p = byKey[k] ?? FinPeriod(key: k, end: d)
                p.epsGAAP = v; p.isEstimate = false
                byKey[k] = p
            }
            for (d, v) in rev ?? [] {
                let k = Self.key(d)
                var p = byKey[k] ?? FinPeriod(key: k, end: d)
                p.revenue = v; p.isEstimate = false
                byKey[k] = p
            }
            // A period with an actual number is reported, even if an estimate also exists for it.
            for (k, var p) in byKey where p.epsActual != nil || p.revenue != nil { p.isEstimate = false; byKey[k] = p }
            list = byKey.values.sorted { $0.end < $1.end }
        }
        fold(&f.quarterly, eps: ts["quarterlyDilutedEPS"], rev: ts["quarterlyTotalRevenue"])
        fold(&f.annual, eps: ts["annualDilutedEPS"], rev: ts["annualTotalRevenue"])
        // Annual adjusted EPS: sum of the 4 adjusted quarters in that fiscal year, when all 4 are known.
        for i in f.annual.indices where f.annual[i].epsActual == nil {
            let end = f.annual[i].end
            let qs = f.quarterly.filter { $0.end <= end.addingTimeInterval(86400 * 5) && $0.end > end.addingTimeInterval(-86400 * 360) }
            let adj = qs.compactMap(\.epsActual)
            if qs.count == 4, adj.count == 4 { f.annual[i].epsActual = adj.reduce(0, +) }
        }
    }

    static let ymd: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC"); return f
    }()
    static func key(_ d: Date) -> String {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.finKey(d) { return r }
        #endif
        // Fiscal periods end on slightly different days (e.g. Sep 28 vs Sep 30); key by the nearest month end.
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let shifted = d.addingTimeInterval(86400 * 7)
        let c = cal.dateComponents([.year, .month], from: shifted)
        let prev = cal.date(byAdding: .month, value: -1, to: cal.date(from: c)!)!
        let p = cal.dateComponents([.year, .month], from: prev)
        return String(format: "%04d-%02d", p.year!, p.month!)
    }
}

private func num(_ any: Any?) -> Double? {
    if let d = any as? Double { return d }
    if let n = any as? NSNumber { return n.doubleValue }
    if let s = any as? String { return Double(s) }
    return nil
}

// MARK: - E / D marker popovers

extension Financials {
    /// The reported quarter an earnings release on `date` belongs to: the latest period ending within ~100 days before it.
    func quarter(reportedOn date: Date) -> FinPeriod? {
        quarterly.filter { !$0.isEstimate && $0.end < date && date.timeIntervalSince($0.end) <= 100 * 86400 }
            .max { $0.end < $1.end }
    }
    /// Consensus for the upcoming report: the first estimate period ending within ~100 days before the next date.
    func upcomingQuarter() -> FinPeriod? {
        guard let next = nextEarnings else { return quarterly.first { $0.isEstimate } }
        return quarterly.filter { $0.isEstimate && $0.end < next.addingTimeInterval(86400 * 5) && next.timeIntervalSince($0.end) <= 100 * 86400 }
            .max { $0.end < $1.end } ?? quarterly.first { $0.isEstimate }
    }
}

func quarterLabel(_ end: Date) -> String {
    #if RUST_CORE
    if RustCore.enabled, let r = RustCore.quarterLabel(end) { return r }
    #endif
    // Fiscal quarters end on or near a month end (e.g. Sep 26 for "September"); bucket by that month.
    let k = FinancialsProvider.key(end)                  // "2026-09"
    let y = Int(k.prefix(4)) ?? 0, m = Int(k.suffix(2)) ?? 1
    return "Q\((m - 1) / 3 + 1) \(y)"
}

struct EventDetailView: View {
    enum Kind: Equatable { case earnings, upcoming, dividend }
    let kind: Kind
    let date: Date
    let symbol: String
    var amount: Double?            // dividend per share
    var accent: Color = .primary   // the title, in the color of the chart's bubble
    @StateVar private var fin: Financials?
    @StateVar private var loading = true

    private let green = Color(hex: "#089981"), red = Color(hex: "#F23645")

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch kind {
            case .dividend: dividend
            case .earnings: earnings
            case .upcoming: upcoming
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .frame(width: 270, alignment: .leading)
        .task {
            fin = try? await FinancialsProvider.shared.load(symbol)
            loading = false
        }
    }

    private func day(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }
    private func money(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "n/a" }
    private func big(_ v: Double?) -> String { v.map { compact($0) } ?? "n/a" }

    private func row(_ title: String, _ value: String, color: Color = .primary) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit().foregroundStyle(color) }
    }

    private func surprise(_ a: Double?, _ e: Double?, money: Bool) -> some View {
        Group {
            if let a, let e, e != 0 {
                let d = a - e, pctv = d / abs(e) * 100
                row("Surprise", (money ? String(format: "%+.2f", d) : (d >= 0 ? "+" : "−") + compact(abs(d)))
                    + String(format: " (%+.1f%%)", pctv), color: d >= 0 ? green : red)
            }
        }
    }

    @ViewBuilder private var earnings: some View {
        let p = fin?.quarter(reportedOn: date)
        HStack(alignment: .firstTextBaseline) {
            Text("Earnings").font(.headline).foregroundStyle(accent)
            if let p { Text(quarterLabel(p.end)).font(.headline).foregroundStyle(.secondary) }
        }
        Text("Reported \(day(date))" + (p.map { " · period ending \(utcDay($0.end))" } ?? "")).font(.caption).foregroundStyle(.secondary)
        if loading { ProgressView().controlSize(.small) }
        else if let p {
            Divider()
            Text("EPS").font(.subheadline.weight(.semibold))
            row("Reported", money(p.eps))
            row("Estimate", money(p.epsEst?.avg))
            surprise(p.eps, p.epsEst?.avg, money: true)
            Divider()
            Text("Revenue").font(.subheadline.weight(.semibold))
            row("Reported", big(p.revenue))
            row("Estimate", big(p.revEst?.avg))
            surprise(p.revenue, p.revEst?.avg, money: false)
            if p.revenueFromRelease {
                Text("Revenue from the earnings release; the quarterly filing isn't out yet.").font(.caption2).foregroundStyle(.secondary)
            }
            if p.epsEst == nil || p.revEst == nil {
                Text("Free sources only keep estimates for recent quarters.").font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            Text("No reported figures for this quarter in Yahoo's free data.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var upcoming: some View {
        Text("Next earnings").font(.headline).foregroundStyle(accent)
        Text(day(fin?.nextEarnings ?? date) + ((fin?.nextEarningsIsEstimate ?? false) ? " (estimated date)" : ""))
            .foregroundStyle(.secondary)
        if loading { ProgressView().controlSize(.small) }
        else if let p = fin?.upcomingQuarter() {
            Text(quarterLabel(p.end)).font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("EPS estimate").font(.subheadline.weight(.semibold))
            estimate(p.epsEst, fmt: money)
            Divider()
            Text("Revenue estimate").font(.subheadline.weight(.semibold))
            estimate(p.revEst, fmt: big)
        }
    }

    @ViewBuilder private func estimate(_ e: Estimate?, fmt: (Double?) -> String) -> some View {
        row("Average", fmt(e?.avg))
        row("Low – high", e?.low != nil || e?.high != nil ? "\(fmt(e?.low)) – \(fmt(e?.high))" : "n/a")
        row("Analysts", e?.count.map(String.init) ?? "n/a")
    }

    @ViewBuilder private var dividend: some View {
        Text("Dividend").font(.headline).foregroundStyle(accent)
        Divider()
        row("Ex-dividend date", day(date))
        row("Amount per share", amount.map { String(format: "%.4g", $0) } ?? "n/a")
        if let ex = fin?.exDividendDate, abs(ex.timeIntervalSince(date)) < 4 * 86400, let pay = fin?.dividendPayDate {
            row("Payment date", utcDay(pay))
        }
        if let y = fin?.dividendYield { row("Current yield", String(format: "%.2f%%", y * 100)) }
        if let r = fin?.dividendRate { row("Annual rate", String(format: "%.2f", r)) }
    }
}


// MARK: - SEC EDGAR company facts (XBRL from 10-Q / 10-K filings)

/// Reported revenue, GAAP diluted EPS, gross profit, operating and net income from SEC filings. Free and official.
/// Quarterly values are 3-month facts; Q4 (not filed on its own) is derived as fiscal year minus Q1–Q3.
/// Raw JSON is cached on disk for 24 hours.
actor SECFacts {
    static let shared = SECFacts()
    private var mem: [Int: [String: [(Date, Double)]]] = [:]
    private let dir: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Chartizer/sec", isDirectory: true)

    private static let metrics: [(key: String, unit: String, tags: [String])] = [
        ("TotalRevenue", "USD", ["RevenueFromContractWithCustomerExcludingAssessedTax", "Revenues", "SalesRevenueNet",
                                 "RevenueFromContractWithCustomerIncludingAssessedTax", "SalesRevenueGoodsNet"]),
        ("DilutedEPS", "USD/shares", ["EarningsPerShareDiluted", "EarningsPerShareBasicAndDiluted"]),
        ("GrossProfit", "USD", ["GrossProfit"]),
        ("OperatingIncome", "USD", ["OperatingIncomeLoss"]),
        ("NetIncome", "USD", ["NetIncomeLoss", "ProfitLoss"]),
    ]

    func series(_ symbol: String) async -> [String: [(Date, Double)]] {
        guard SymbolMap.hasFinancials(symbol), let cik = await SECEarnings.shared.cikNumber(symbol) else { return [:] }
        if let m = mem[cik] { return m }
        let file = dir.appendingPathComponent(String(format: "CIK%010d.json", cik))
        var data: Data?
        if let mod = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(mod) < 86400 { data = try? Data(contentsOf: file) }
        if data == nil {
            var req = URLRequest(url: URL(string: String(format: "https://data.sec.gov/api/xbrl/companyfacts/CIK%010d.json", cik))!)
            req.timeoutInterval = 30
            for (k, v) in await SECEarnings.shared.requestHeaders { req.setValue(v, forHTTPHeaderField: k) }
            if let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 {
                data = d
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? d.write(to: file)
            } else {
                data = try? Data(contentsOf: file)          // a stale copy beats nothing
            }
        }
        guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let facts = (o["facts"] as? [String: Any])?["us-gaap"] as? [String: Any] else { return [:] }
        var out: [String: [(Date, Double)]] = [:]
        for m in Self.metrics {
            let (q, a) = Self.split(Self.rows(facts, tags: m.tags, unit: m.unit))
            if !q.isEmpty { out["quarterly" + m.key] = q }
            if !a.isEmpty { out["annual" + m.key] = a }
        }
        mem[cik] = out
        return out
    }

    private struct Row { let start: Date; let end: Date; let val: Double; let filed: String }

    /// All duration facts for the first tags that have them; earlier tags win for the same period.
    private static func rows(_ facts: [String: Any], tags: [String], unit: String) -> [Row] {
        var byPeriod: [String: Row] = [:]
        for tag in tags {
            guard let units = (facts[tag] as? [String: Any])?["units"] as? [String: Any],
                  let list = units[unit] as? [[String: Any]] else { continue }
            var mine: [String: Row] = [:]
            for r in list {
                guard let form = r["form"] as? String, form.hasPrefix("10-Q") || form.hasPrefix("10-K"),
                      let s = (r["start"] as? String).flatMap(FinancialsProvider.ymd.date(from:)),
                      let e = (r["end"] as? String).flatMap(FinancialsProvider.ymd.date(from:)),
                      let v = num(r["val"]) else { continue }
                let filed = r["filed"] as? String ?? ""
                let k = "\(Int(s.timeIntervalSince1970 / 86400))-\(Int(e.timeIntervalSince1970 / 86400))"
                if let old = mine[k], old.filed >= filed { continue }     // latest filing (restatements) wins
                mine[k] = Row(start: s, end: e, val: v, filed: filed)
            }
            for (k, r) in mine where byPeriod[k] == nil { byPeriod[k] = r }
        }
        return Array(byPeriod.values)
    }

    /// 3-month rows → quarterly, 12-month rows → annual (last ~12 years), plus derived Q4s.
    private static func split(_ rows: [Row]) -> (q: [(Date, Double)], a: [(Date, Double)]) {
        let cutoff = Date().addingTimeInterval(-12 * 366 * 86400)
        func days(_ r: Row) -> Double { r.end.timeIntervalSince(r.start) / 86400 }
        func dedupe(_ rs: [Row]) -> [Row] {
            var m: [Int: Row] = [:]
            for r in rs {
                let k = Int(r.end.timeIntervalSince1970 / 86400 / 7)      // same week = same period
                if let o = m[k], o.filed >= r.filed { continue }
                m[k] = r
            }
            return m.values.sorted { $0.end < $1.end }
        }
        var q = dedupe(rows.filter { (80...100).contains(days($0)) && $0.end > cutoff })
        let a = dedupe(rows.filter { (350...380).contains(days($0)) && $0.end > cutoff })
        for y in a where !q.contains(where: { abs($0.end.timeIntervalSince(y.end)) < 10 * 86400 }) {
            let inYear = q.filter { $0.end > y.start.addingTimeInterval(20 * 86400) && $0.end < y.end.addingTimeInterval(-20 * 86400) }
            guard inYear.count == 3 else { continue }
            q.append(Row(start: inYear.last!.end, end: y.end, val: y.val - inYear.reduce(0) { $0 + $1.val }, filed: y.filed))
        }
        q.sort { $0.end < $1.end }
        return (q.map { ($0.end, $0.val) }, a.map { ($0.end, $0.val) })
    }
}
