import SwiftUI

// MARK: - Data
//
// earnings view. Sources (all free):
//  • Yahoo fundamentals-timeseries: reported revenue and GAAP diluted EPS, quarterly and annual (no login needed).
//  • Yahoo quoteSummary (needs a cookie + "crumb", fetched anonymously): market cap, trailing/forward P/E,
//    analyst EPS/revenue estimates (avg/high/low/# analysts) for this and next quarter and year,
//    and adjusted EPS actual vs. estimate for the last 4 quarters.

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
    var quarterly: [FinPeriod] = []
    var annual: [FinPeriod] = []
}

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

    func load(_ raw: String) async throws -> Financials {
        let sym = SymbolMap.yahoo(raw)
        if let (t, f) = cache[sym], Date().timeIntervalSince(t) < 30 * 60 { return f }
        async let series = timeseries(sym)
        async let summary = quoteSummary(sym)
        let ts = (try? await series) ?? [:]
        var f = (try? await summary) ?? Financials()
        if ts.isEmpty && f.marketCap == nil { throw DataError.badResponse("No financial data for \(SymbolMap.display(raw))") }
        merge(&f, ts)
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
                c.queryItems = [.init(name: "modules", value: "price,summaryDetail,defaultKeyStatistics,earningsTrend,earningsHistory,calendarEvents"),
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

        // Last 4 quarters: adjusted EPS actual vs. consensus.
        for h in ((r["earningsHistory"] as? [String: Any])?["history"] as? [[String: Any]]) ?? [] {
            guard let t = raw(h, "quarter") else { continue }
            let end = Date(timeIntervalSince1970: t)
            var p = FinPeriod(key: Self.key(end), end: end)
            p.epsActual = raw(h, "epsActual")
            if let e = raw(h, "epsEstimate") { p.epsEst = Estimate(avg: e) }
            f.quarterly.append(p)
        }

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

// MARK: - View

struct FinancialsView: View {
    let symbol: String
    @Environment(\.dismiss) private var dismiss
    @StateVar private var data: Financials?
    @StateVar private var error: String?
    @StateVar private var annual = false
    @StateVar private var hover: String?

    private let blue = Color(hex: "#2962FF"), orange = Color(hex: "#FF9800"), green = Color(hex: "#089981"), red = Color(hex: "#F23645")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(data?.name ?? SymbolMap.display(symbol)).font(.title3.weight(.semibold))
                Text("· Earnings").foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $annual) { Text("Quarterly").tag(false); Text("Annual").tag(true) }
                    .pickerStyle(.segmented).fixedSize()
                Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
            }
            if let data {
                stats(data)
                let periods = visible(data)
                if periods.isEmpty {
                    emptyState("No earnings data", "chart.bar", nil)
                } else {
                    Text("EPS").font(.headline)
                    epsChart(periods).frame(height: 170)
                    Text("Revenue").font(.headline)
                    revenueChart(periods).frame(height: 130)
                    table(periods, currency: data.currency)
                }
            } else if let error {
                emptyState("No financials available for \(SymbolMap.display(symbol))", "chart.bar.doc.horizontal", error)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        // A fixed size: the flexible min/ideal frame made the sheet re-layout forever (100% CPU, frozen app)
        // when the content was an empty state.
        .frame(width: data == nil ? 520 : 860, height: data == nil ? 260 : 680, alignment: .top)
        .task(id: symbol) {
            do { data = try await FinancialsProvider.shared.load(symbol) } catch { self.error = error.localizedDescription }
        }
    }

    private func emptyState(_ title: String, _ icon: String, _ detail: String?) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            Button("Close") { dismiss() }.padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func visible(_ d: Financials) -> [FinPeriod] {
        let list = annual ? d.annual : d.quarterly
        return Array(list.filter { $0.eps != nil || $0.revenue != nil || $0.epsEst != nil || $0.revEst != nil }.suffix(annual ? 6 : 10))
    }

    private func stats(_ d: Financials) -> some View {
        HStack(spacing: 24) {
            stat("Market cap", d.marketCap.map { compact($0) })
            stat("P/E (TTM)", d.trailingPE.map { String(format: "%.2f", $0) })
            stat("Forward P/E", d.forwardPE.map { String(format: "%.2f", $0) })
            stat("EPS (TTM)", d.trailingEPS.map { String(format: "%.2f", $0) })
            stat("Forward EPS", d.forwardEPS.map { String(format: "%.2f", $0) })
            stat("Next earnings", d.nextEarnings.map { $0.formatted(date: .abbreviated, time: .omitted) })
        }
    }

    private func stat(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—").font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
        }
    }

    private func label(_ p: FinPeriod) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = annual ? "yyyy" : "MMM ''yy"
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: p.end) + (p.isEstimate ? " E" : "")
    }

    /// EPS: blue = actual, orange = consensus, shaded bar = analyst high–low range.
    private func epsChart(_ ps: [FinPeriod]) -> some View {
        Canvas { ctx, size in
            let vals: [Double] = ps.flatMap { p -> [Double] in [p.eps, p.epsEst?.avg, p.epsEst?.high, p.epsEst?.low].compactMap { $0 } } + [0]
            guard let lo = vals.min(), let hi = vals.max(), hi > lo else { return }
            let pad = (hi - lo) * 0.12
            let y = { (v: Double) in size.height - 22 - (v - (lo - pad)) / ((hi + pad) - (lo - pad)) * (size.height - 30) }
            let w = size.width / CGFloat(ps.count)
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y(0))); $0.addLine(to: CGPoint(x: size.width, y: y(0))) }, with: .color(.secondary.opacity(0.3)))
            var actualLine = Path(), estLine = Path()
            for (i, p) in ps.enumerated() {
                let x = w * (CGFloat(i) + 0.5)
                if let h = p.epsEst?.high, let l = p.epsEst?.low {
                    ctx.fill(Path(roundedRect: CGRect(x: x - 7, y: y(h), width: 14, height: max(2, y(l) - y(h))), cornerRadius: 3),
                             with: .color(orange.opacity(0.18)))
                }
                if let e = p.epsEst?.avg {
                    let pt = CGPoint(x: x, y: y(e))
                    if estLine.isEmpty { estLine.move(to: pt) } else { estLine.addLine(to: pt) }
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10)), with: .color(orange))
                }
                if let a = p.eps {
                    let pt = CGPoint(x: x, y: y(a))
                    if actualLine.isEmpty { actualLine.move(to: pt) } else { actualLine.addLine(to: pt) }
                    let beat = p.epsEst?.avg.map { a >= $0 }
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12)),
                             with: .color(beat == nil ? blue : (beat! ? green : red)))
                    ctx.draw(Text(String(format: "%.2f", a)).font(.caption2).foregroundColor(.primary), at: CGPoint(x: x, y: pt.y - 14))
                } else if let e = p.epsEst?.avg {
                    ctx.draw(Text(String(format: "%.2f", e)).font(.caption2).foregroundColor(orange), at: CGPoint(x: x, y: y(e) - 14))
                }
                ctx.draw(Text(label(p)).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: x, y: size.height - 8))
            }
            ctx.stroke(actualLine, with: .color(blue.opacity(0.6)), lineWidth: 1.5)
            ctx.stroke(estLine, with: .color(orange), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
    }

    /// Revenue: solid bars = reported, outlined bars = consensus estimate.
    private func revenueChart(_ ps: [FinPeriod]) -> some View {
        Canvas { ctx, size in
            let vals: [Double] = ps.flatMap { p -> [Double] in [p.revenue, p.revEst?.avg, p.revEst?.high].compactMap { $0 } }
            guard let hi = vals.max(), hi > 0 else { return }
            let h = size.height - 22
            let w = size.width / CGFloat(ps.count)
            for (i, p) in ps.enumerated() {
                let x = w * (CGFloat(i) + 0.5)
                let bw = min(w * 0.5, 44)
                if let r = p.revenue {
                    let bh = CGFloat(r / hi) * (h - 14)
                    ctx.fill(Path(roundedRect: CGRect(x: x - bw / 2, y: h - bh, width: bw, height: bh), cornerRadius: 3), with: .color(blue.opacity(0.75)))
                    ctx.draw(Text(compact(r)).font(.caption2), at: CGPoint(x: x, y: h - bh - 8))
                } else if let e = p.revEst?.avg {
                    let bh = CGFloat(e / hi) * (h - 14)
                    ctx.stroke(Path(roundedRect: CGRect(x: x - bw / 2, y: h - bh, width: bw, height: bh), cornerRadius: 3),
                               with: .color(orange), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    ctx.draw(Text(compact(e)).font(.caption2).foregroundColor(orange), at: CGPoint(x: x, y: h - bh - 8))
                }
                ctx.draw(Text(label(p)).font(.caption2).foregroundColor(.secondary), at: CGPoint(x: x, y: size.height - 8))
            }
        }
    }

    private func table(_ ps: [FinPeriod], currency: String?) -> some View {
        let rows: [(String, (FinPeriod) -> String)] = [
            ("EPS actual", { $0.eps.map { String(format: "%.2f", $0) } ?? "—" }),
            ("EPS estimate", { $0.epsEst?.avg.map { String(format: "%.2f", $0) } ?? "—" }),
            ("EPS high / low", { p in p.epsEst?.high.flatMap { h in p.epsEst?.low.map { String(format: "%.2f / %.2f", h, $0) } } ?? "—" }),
            ("Surprise", { p in
                guard let a = p.eps, let e = p.epsEst?.avg, e != 0 else { return "—" }
                return String(format: "%+.1f%%", (a - e) / abs(e) * 100) }),
            ("Revenue", { $0.revenue.map { compact($0) } ?? "—" }),
            ("Revenue estimate", { $0.revEst?.avg.map { compact($0) } ?? "—" }),
            ("# analysts", { $0.epsEst?.count.map(String.init) ?? $0.revEst?.count.map(String.init) ?? "—" }),
        ]
        return ScrollView(.horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text(currency.map { "Currency: \($0)" } ?? "").font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.leading)
                    ForEach(ps) { p in Text(label(p)).font(.caption.weight(.semibold)).foregroundStyle(p.isEstimate ? orange : .primary) }
                }
                Divider()
                ForEach(rows.indices, id: \.self) { i in
                    GridRow {
                        Text(rows[i].0).foregroundStyle(.secondary).gridColumnAlignment(.leading)
                        ForEach(ps) { p in Text(rows[i].1(p)).monospacedDigit() }
                    }
                }
            }
            .font(.callout)
            .padding(.vertical, 4)
        }
    }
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
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
    // Fiscal periods can end a few days into the next month (e.g. Sep 28); shift back a week before bucketing.
    let d = end.addingTimeInterval(-7 * 86400)
    let c = cal.dateComponents([.year, .month], from: d.addingTimeInterval(14 * 86400))
    let q = ((c.month ?? 1) - 1) / 3 + 1
    return "Q\(q) \(c.year ?? 0)"
}

struct EventDetailView: View {
    enum Kind { case earnings, upcoming, dividend }
    let kind: Kind
    let date: Date
    let symbol: String
    var amount: Double?            // dividend per share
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
            Text("Earnings").font(.headline)
            if let p { Text(quarterLabel(p.end)).font(.headline).foregroundStyle(.secondary) }
        }
        Text("Reported \(day(date))" + (p.map { " · period ending \(day($0.end))" } ?? "")).font(.caption).foregroundStyle(.secondary)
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
            if p.epsEst == nil || p.revEst == nil {
                Text("Yahoo only keeps estimates for recent quarters.").font(.caption2).foregroundStyle(.secondary)
            }
        } else {
            Text("No reported figures for this quarter in Yahoo's free data.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var upcoming: some View {
        Text("Next earnings").font(.headline)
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
        Text("Dividend").font(.headline)
        Divider()
        row("Ex-dividend date", day(date))
        row("Amount per share", amount.map { String(format: "%.4g", $0) } ?? "n/a")
        if let ex = fin?.exDividendDate, abs(ex.timeIntervalSince(date)) < 4 * 86400, let pay = fin?.dividendPayDate {
            row("Payment date", day(pay))
        }
        if let y = fin?.dividendYield { row("Current yield", String(format: "%.2f%%", y * 100)) }
        if let r = fin?.dividendRate { row("Annual rate", String(format: "%.2f", r)) }
    }
}
