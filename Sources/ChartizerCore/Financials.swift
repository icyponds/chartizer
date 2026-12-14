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

    /// `yahooJSON`'s answer as the bytes fetched (a JSON object, else it's asked again with a new crumb).
    func yahooData(_ comps: URLComponents) async throws -> Data {
        // chartizer-data's crumb session (yahoo_crumb_bytes) when the data feeds run on the core.
        if RustCore.enabled, RustCore.dataFeeds, let url = comps.url {
            let r = try await RustData.call("yahooCrumbData", ["url": url.absoluteString])
            guard let b = (r["body"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw DataError.badResponse("Unexpected response") }
            return b
        }
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                let crumb = try await getCrumb(force: attempt > 0)
                var c = comps
                c.queryItems = (c.queryItems ?? []) + [.init(name: "crumb", value: crumb)]
                let url = c.url!
                let (d, code) = try await get(url)
                guard code == 200, (try JSONSerialization.jsonObject(with: d)) is [String: Any] else {
                    throw DataError.badResponse("HTTP \(code) from \(url.host ?? "Yahoo")")
                }
                return d
            } catch { lastError = error }
        }
        throw lastError ?? DataError.badResponse("Yahoo request failed")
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

    /// The financials last loaded, from the core's disk copy (no network): the window shows them at once while
    /// `load` refreshes. Nil without one (or with the Rust data feeds off).
    func cached(_ raw: String) async -> Financials? {
        if let (_, f) = cache[SymbolMap.yahoo(raw)] { return f }
        guard RustCore.enabled, RustCore.dataFeeds, let r = try? await RustData.call("finCached", ["symbol": raw]),
              let o = r["r"] as? [String: Any] else { return nil }
        return RustFinancials.financials(o)
    }

    /// "Clear cache": the copies kept in memory go too.
    func forget() { cache.removeAll() }

    func load(_ raw: String) async throws -> Financials {
        let sym = SymbolMap.yahoo(raw)
        if let (t, f) = cache[sym], Date().timeIntervalSince(t) < 30 * 60 { return f }
        // Fetched and merged by chartizer-data (financials(): Yahoo in its crumb session, SEC filings kept a day on
        // disk, Nasdaq); the Swift fetches below are the CHARTIZER_RUST_DATA=0 / RUST_CORE_OFF path.
        if RustCore.enabled, RustCore.dataFeeds {
            let r = try await RustData.call("finLoad", ["symbol": raw, "contact": LocalPrefs.shared.string("secContact")])
            guard let o = r["r"] as? [String: Any] else { throw DataError.badResponse("No financial data for \(SymbolMap.display(raw))") }
            let f = RustFinancials.financials(o)
            cache[sym] = (Date(), f)
            return f
        }
        async let series = timeseries(sym)
        async let summary = quoteSummary(sym)
        async let filings = SECFacts.shared.series(raw)
        async let forecasts = nasdaqForecasts(sym)
        let (ts, sm, sec, fc) = (await series, await summary, await filings, await forecasts)
        guard let f = Self.assemble(timeseries: ts, summary: sm, sec: sec, nasdaq: fc) else {
            throw DataError.badResponse("No financial data for \(SymbolMap.display(raw))")
        }
        cache[sym] = (Date(), f)
        return f
    }

    /// The financials from what was fetched (each nil when its fetch failed): Yahoo's timeseries and quoteSummary
    /// answers, the SEC series (`SECFacts.parse`) and Nasdaq's forecasts. Nil when there is nothing at all.
    static func assemble(timeseries: Data?, summary: Data?, sec: [String: [(Date, Double)]], nasdaq: Data?) -> Financials? {
        var a: [String: Any] = ["sec": RustFinancials.encode(sec)]
        if let timeseries { a["timeseries"] = timeseries.base64EncodedString() }
        if let summary { a["summary"] = summary.base64EncodedString() }
        if let nasdaq { a["nasdaq"] = nasdaq.base64EncodedString() }
        guard let reply = RustCore.call("finAssemble", a) else { return nil }
        return (reply["r"] as? [String: Any]).map(RustFinancials.financials)
    }

    private func data(_ url: URL) async throws -> Data {
        let (d, code) = try await get(url)
        guard code == 200 else { throw DataError.badResponse("HTTP \(code) from \(url.host ?? "Yahoo")") }
        return d
    }

    // MARK: timeseries

    typealias Series = [String: [(Date, Double)]]

    private func timeseries(_ sym: String) async -> Data? {
        let types = ["quarterlyDilutedEPS", "quarterlyTotalRevenue", "annualDilutedEPS", "annualTotalRevenue"]
        var c = URLComponents(string: "https://query2.finance.yahoo.com/ws/fundamentals-timeseries/v1/finance/timeseries/\(sym)")!
        c.queryItems = [.init(name: "symbol", value: sym), .init(name: "type", value: types.joined(separator: ",")),
                        .init(name: "period1", value: "493590046"),
                        .init(name: "period2", value: String(Int(Date().timeIntervalSince1970)))]
        return try? await data(c.url!)
    }

    // MARK: quoteSummary

    private func quoteSummary(_ sym: String) async -> Data? {
        for attempt in 0..<2 {
            do {
                let crumb = try await getCrumb(force: attempt > 0)
                var c = URLComponents(string: "https://query2.finance.yahoo.com/v10/finance/quoteSummary/\(sym)")!
                c.queryItems = [.init(name: "modules", value: "price,summaryDetail,defaultKeyStatistics,earningsTrend,earningsHistory,calendarEvents,earnings"),
                                .init(name: "crumb", value: crumb)]
                let d = try await data(c.url!)
                if Self.hasSummary(d) { return d }
            } catch {}
        }
        return nil
    }

    /// Whether a quoteSummary answer has a result (else it's asked again with a new session).
    static func hasSummary(_ d: Data?) -> Bool {
        guard let d else { return false }
        return (RustCore.r("finSummaryOK", ["summary": d.base64EncodedString()]) as? Bool) == true
    }

    // MARK: releases and forecasts

    /// Nasdaq's consensus EPS forecasts (US listings): fills periods Yahoo has no estimate for, and adds the later ones.
    private func nasdaqForecasts(_ sym: String) async -> Data? {
        guard !sym.contains("."), !sym.contains("^"), !sym.contains("="), !sym.contains("-"),
              let url = URL(string: "https://api.nasdaq.com/api/analyst/\(sym)/earnings-forecast") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return try? await session.data(for: req).0
    }

    static func key(_ d: Date) -> String {
        if RustCore.enabled, let r = RustCore.finKey(d) { return r }
        // Fiscal periods end on slightly different days (e.g. Sep 28 vs Sep 30); key by the nearest month end.
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let shifted = d.addingTimeInterval(86400 * 7)
        let c = cal.dateComponents([.year, .month], from: shifted)
        let prev = cal.date(byAdding: .month, value: -1, to: cal.date(from: c)!)!
        let p = cal.dateComponents([.year, .month], from: prev)
        return String(format: "%04d-%02d", p.year!, p.month!)
    }
}

// MARK: - E / D marker popovers

extension Financials {
    /// The reported quarter an earnings release on `date` belongs to: the latest period ending within ~100 days before it.
    func quarter(reportedOn date: Date) -> FinPeriod? {
        let a: [String: Any] = ["fin": RustFinancials.json(self), "t": RustCore.hex(date.timeIntervalSince1970)]
        return quarterAt(RustCore.call("finQuarterOf", a)?["r"])
    }
    /// Consensus for the upcoming report: the first estimate period ending within ~100 days before the next date.
    func upcomingQuarter() -> FinPeriod? {
        quarterAt(RustCore.call("finUpcoming", ["fin": RustFinancials.json(self)])?["r"])
    }
    private func quarterAt(_ v: Any?) -> FinPeriod? {
        guard let i = (v as? NSNumber)?.intValue, i >= 0, i < quarterly.count else { return nil }
        return quarterly[i]
    }
}

func quarterLabel(_ end: Date) -> String {
    if RustCore.enabled, let r = RustCore.quarterLabel(end) { return r }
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
/// The CHARTIZER_RUST_DATA=0 path (chartizer-data's sec_series otherwise): the parsed series are kept on disk for
/// 24 hours in the core's compact file (`CIK….series.json`, a few KB), not SEC's multi-MB raw answer.
actor SECFacts {
    static let shared = SECFacts()
    private var mem: [Int: [String: [(Date, Double)]]] = [:]
    private let dir: URL = Platform.cacheDir.appendingPathComponent("sec", isDirectory: true)

    func series(_ symbol: String) async -> [String: [(Date, Double)]] {
        guard SymbolMap.hasFinancials(symbol), let cik = await SECEarnings.shared.cikNumber(symbol) else { return [:] }
        if let m = mem[cik] { return m }
        let file = dir.appendingPathComponent(String(format: "CIK%010d.series.json", cik))
        let disk = Self.readCompact(file)
        if let disk, Date().timeIntervalSince(disk.fetched) < 86400 { mem[cik] = disk.series; return disk.series }
        var req = URLRequest(url: URL(string: String(format: "https://data.sec.gov/api/xbrl/companyfacts/CIK%010d.json", cik))!)
        req.timeoutInterval = 30
        for (k, v) in await SECEarnings.shared.requestHeaders { req.setValue(v, forHTTPHeaderField: k) }
        var out: [String: [(Date, Double)]]?
        if let (d, r) = try? await Platform.session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200, let parsed = Self.parse(d, now: Date()) {
            out = parsed
            Self.writeCompact(parsed, to: file)
        } else {
            out = disk?.series                       // a stale copy beats nothing
        }
        guard let out else { return [:] }
        mem[cik] = out
        return out
    }

    /// `{"fetched": t, "series": {name: [[t, v]]}}` (chartizer-data's sec_compact_json).
    static func writeCompact(_ s: [String: [(Date, Double)]], to file: URL) {
        let series = s.mapValues { (pts: [(Date, Double)]) -> [[Double]] in pts.map { (p: (Date, Double)) -> [Double] in [p.0.timeIntervalSince1970, p.1] } }
        let o: [String: Any] = ["fetched": Date().timeIntervalSince1970, "series": series]
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: file, options: .atomic)
    }

    static func readCompact(_ file: URL) -> (series: [String: [(Date, Double)]], fetched: Date)? {
        guard let d = try? Data(contentsOf: file), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let t = (o["fetched"] as? NSNumber)?.doubleValue, let s = o["series"] as? [String: [[Double]]] else { return nil }
        let series = s.mapValues { (pts: [[Double]]) -> [(Date, Double)] in
            pts.compactMap { (p: [Double]) -> (Date, Double)? in p.count == 2 ? (Date(timeIntervalSince1970: p[0]), p[1]) : nil }
        }
        return (series, Date(timeIntervalSince1970: t))
    }

    /// companyfacts JSON to the quarterly and annual series (financials.rs); nil when it has no us-gaap facts.
    static func parse(_ data: Data, now: Date) -> [String: [(Date, Double)]]? {
        let a: [String: Any] = ["body": data.base64EncodedString(), "t": RustCore.hex(now.timeIntervalSince1970)]
        guard let reply = RustCore.call("finSec", a), let r = reply["r"] as? [String: Any] else { return nil }
        return RustFinancials.series(r)
    }
}

/// The financials model from the Rust core's answers (swift_fin.rs: numbers as bit patterns, series as base64).
enum RustFinancials {
    static func encode(_ s: [String: [(Date, Double)]]) -> [String: String] {
        s.mapValues { (pts: [(Date, Double)]) -> String in
            RustCore.enc(pts.flatMap { (p: (Date, Double)) -> [Double] in [p.0.timeIntervalSince1970, p.1] })
        }
    }

    static func series(_ d: [String: Any]) -> [String: [(Date, Double)]] {
        var out: [String: [(Date, Double)]] = [:]
        for (k, v) in d {
            let flat = RustCore.dec(v) ?? []
            out[k] = stride(from: 0, to: flat.count - 1, by: 2).map { (i: Int) -> (Date, Double) in
                (Date(timeIntervalSince1970: flat[i]), flat[i + 1])
            }
        }
        return out
    }

    private static func date(_ v: Any?) -> Date? { RustCore.num(v).map { Date(timeIntervalSince1970: $0) } }

    private static func estimate(_ v: Any?) -> Estimate? {
        guard let e = v as? [String: Any] else { return nil }
        return Estimate(avg: RustCore.num(e["avg"]), high: RustCore.num(e["high"]), low: RustCore.num(e["low"]),
                        count: (e["count"] as? NSNumber)?.intValue)
    }

    private static func period(_ p: [String: Any]) -> FinPeriod {
        var out = FinPeriod(key: (p["key"] as? String) ?? "", end: date(p["end"]) ?? Date(timeIntervalSince1970: 0),
                            isEstimate: (p["isEstimate"] as? Bool) ?? false)
        out.epsActual = RustCore.num(p["epsActual"])
        out.epsGAAP = RustCore.num(p["epsGAAP"])
        out.epsEst = estimate(p["epsEst"])
        out.revenue = RustCore.num(p["revenue"])
        out.revEst = estimate(p["revEst"])
        out.revenueFromRelease = (p["revenueFromRelease"] as? Bool) ?? false
        return out
    }

    static func financials(_ d: [String: Any]) -> Financials {
        var f = Financials()
        f.name = d["name"] as? String
        f.currency = d["currency"] as? String
        f.marketCap = RustCore.num(d["marketCap"])
        f.trailingPE = RustCore.num(d["trailingPE"])
        f.forwardPE = RustCore.num(d["forwardPE"])
        f.trailingEPS = RustCore.num(d["trailingEPS"])
        f.forwardEPS = RustCore.num(d["forwardEPS"])
        f.nextEarnings = date(d["nextEarnings"])
        f.nextEarningsIsEstimate = (d["nextEarningsIsEstimate"] as? Bool) ?? false
        f.dividendYield = RustCore.num(d["dividendYield"])
        f.dividendRate = RustCore.num(d["dividendRate"])
        f.exDividendDate = date(d["exDividendDate"])
        f.dividendPayDate = date(d["dividendPayDate"])
        f.payoutRatio = RustCore.num(d["payoutRatio"])
        f.quarterly = ((d["quarterly"] as? [[String: Any]]) ?? []).map(period)
        f.annual = ((d["annual"] as? [[String: Any]]) ?? []).map(period)
        f.statements = series((d["statements"] as? [String: Any]) ?? [:]).mapValues { (pts: [(Date, Double)]) -> [FinPoint] in
            pts.map { (p: (Date, Double)) -> FinPoint in FinPoint(date: p.0, value: p.1) }
        }
        f.fromSEC = (d["fromSEC"] as? Bool) ?? false
        f.releaseRevenue = RustCore.dec(d["releaseRevenue"]) ?? []
        f.estimateSources = (d["estimateSources"] as? [String]) ?? []
        return f
    }

    private static func opt(_ x: Double?) -> Any { x.map(RustCore.hex) ?? NSNull() }

    private static func json(_ e: Estimate?) -> Any {
        guard let e else { return NSNull() }
        return ["avg": opt(e.avg), "high": opt(e.high), "low": opt(e.low), "count": e.count.map { (c: Int) -> Any in c } ?? NSNull()] as [String: Any]
    }

    static func json(_ p: FinPeriod) -> [String: Any] {
        var d: [String: Any] = ["key": p.key, "end": RustCore.hex(p.end.timeIntervalSince1970), "isEstimate": p.isEstimate]
        d["epsActual"] = opt(p.epsActual)
        d["epsGAAP"] = opt(p.epsGAAP)
        d["epsEst"] = json(p.epsEst)
        d["revenue"] = opt(p.revenue)
        d["revEst"] = json(p.revEst)
        d["revenueFromRelease"] = p.revenueFromRelease
        return d
    }

    /// The parts of the model the sheet's logic reads (swift_fin.rs `fin_from`).
    static func json(_ f: Financials) -> [String: Any] {
        var d: [String: Any] = ["fromSEC": f.fromSEC, "estimateSources": f.estimateSources]
        d["quarterly"] = f.quarterly.map { (p: FinPeriod) -> [String: Any] in json(p) }
        d["annual"] = f.annual.map { (p: FinPeriod) -> [String: Any] in json(p) }
        d["releaseRevenue"] = RustCore.enc(f.releaseRevenue)
        d["nextEarnings"] = opt(f.nextEarnings?.timeIntervalSince1970)
        return d
    }
}
