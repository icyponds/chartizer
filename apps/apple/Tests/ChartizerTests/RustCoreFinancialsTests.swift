import XCTest
@testable import Chartizer

/// Financials parsing and assembly (financials.rs): Yahoo's timeseries and quoteSummary answers, Nasdaq's forecasts and
/// SEC company facts, merged as the financials sheet and the MCP get_financials / get_estimates show them, against the
/// Swift answers recorded before the Swift copy went (fixtures/rust-core/testFinancials.json). The answers are made up
/// here from a seeded generator (shapes as the services send them, plus broken ones), so nothing is fetched.
extension RustCoreTests {
    struct FinGen {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
        mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
        mutating func chance(_ p: Double) -> Bool { Double(next() % 10_000) / 10_000 < p }
        mutating func unit() -> Double { Double(next() % 1_000_000) / 1_000_000 }
        mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
    }

    static func finYMD(_ y: Int, _ m: Int, _ d: Int) -> String { String(format: "%04d-%02d-%02d", y, m, d) }

    /// A quarter end near month `m` of year `y`: the month's last days or the first days of the next month.
    static func finQuarterEnd(_ g: inout FinGen, _ y: Int, _ m: Int) -> (String, Int, Int, Int) {
        let last = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
        if g.chance(0.2) {
            let (ny, nm) = m == 12 ? (y + 1, 1) : (y, m + 1)
            let d = 1 + g.int(3)
            return (finYMD(ny, nm, d), ny, nm, d)
        }
        let d = last - g.int(5)
        return (finYMD(y, m, d), y, m, d)
    }

    static func finNumber(_ g: inout FinGen, _ v: Double) -> Any {
        switch g.int(20) {
        case 0: return String(v)
        case 1: return ["raw": v, "fmt": String(format: "%.2f", v)]
        case 2: return (v * 1e6).rounded() / 1e6 + 0.12345678901234567
        default: return v
        }
    }

    static func finWrapped(_ g: inout FinGen, _ v: Double) -> Any {
        if g.chance(0.08) { return v }
        if g.chance(0.04) { return ["raw": String(v)] }
        if g.chance(0.02) { return ["fmt": "1.0"] }
        return ["raw": v, "fmt": String(format: "%.2f", v)]
    }

    static func finDateText(_ g: inout FinGen, _ s: String) -> String {
        switch g.int(40) {
        case 0: return " " + s
        case 1: return s.replacingOccurrences(of: "-0", with: "-")
        case 2: return s.replacingOccurrences(of: "-", with: "/")
        case 3: return String(s.prefix(8)) + "30"
        case 4: return s + "x"
        case 5: return String(s.prefix(5)) + "13-01"
        default: return s
        }
    }

    struct FinCase { var timeseries: Data?; var summary: Data?; var sec: Data?; var nasdaq: Data? }

    static func finCases() -> [FinCase] {
        var g = FinGen(s: 0x9E3779B97F4A7C15)
        func body(_ o: Any) -> Data? { try? JSONSerialization.data(withJSONObject: o) }
        let broken: [Data?] = [nil, Data(), Data("garbage".utf8), Data("[]".utf8), Data("{}".utf8), Data("{\"a\":1,}".utf8)]
        var out: [FinCase] = []
        for n in 0..<260 {
            let fyEnd = g.pick([12, 12, 12, 9, 6, 3, 1])           // fiscal year's last month
            let years = 2 + g.int(10)
            let firstYear = 2026 - years
            let scale = g.pick([1e6, 1e8, 1e9, 4e10])
            let eps0 = g.unit() * 4 - 0.5
            // Quarter ends, oldest first.
            var quarters: [(text: String, y: Int, m: Int, d: Int, rev: Double, eps: Double, adj: Double)] = []
            for y in firstYear...2026 {
                for k in 0..<4 {
                    var m = fyEnd - 9 + 3 * k
                    var yy = y
                    while m <= 0 { m += 12; yy -= 1 }
                    let e = finQuarterEnd(&g, yy, m)
                    let rev = scale * (1 + g.unit()) * (1 + Double(y - firstYear) * 0.05)
                    let eps = eps0 * (0.8 + 0.4 * g.unit())
                    quarters.append((e.0, e.1, e.2, e.3, rev, eps, eps * (1 + 0.15 * g.unit())))
                }
            }
            // The last few quarters are in the future (estimates); "now" in the generator is late 2025.
            let reported = quarters.filter { $0.y < 2025 || ($0.y == 2025 && $0.m <= 9) }
            let future = quarters.filter { !($0.y < 2025 || ($0.y == 2025 && $0.m <= 9)) }

            // Yahoo fundamentals-timeseries.
            var ts: Data?
            if g.chance(0.7) {
                var results: [[String: Any]] = []
                for (type, annual, isEPS) in [("quarterlyDilutedEPS", false, true), ("quarterlyTotalRevenue", false, false),
                                              ("annualDilutedEPS", true, true), ("annualTotalRevenue", true, false)] where !g.chance(0.15) {
                    var rows: [Any] = []
                    let src = annual ? Array(reported.enumerated().filter { $0.offset % 4 == 3 }.map(\.element)) : Array(reported.suffix(5 + g.int(4)))
                    for q in src {
                        if g.chance(0.05) { rows.append(NSNull()); continue }
                        let v = isEPS ? (annual ? q.eps * 4 : q.eps) : (annual ? q.rev * 4 : q.rev)
                        var row: [String: Any] = ["asOfDate": finDateText(&g, q.text), "periodType": annual ? "12M" : "3M"]
                        if !g.chance(0.04) { row["reportedValue"] = ["raw": finNumber(&g, v), "fmt": "x"] }
                        rows.append(row)
                    }
                    var meta: [String: Any] = ["symbol": ["X"], "type": [type]]
                    if g.chance(0.03) { meta["type"] = [type, 3] as [Any] }
                    results.append(["meta": meta, type: rows, "timestamp": [1, 2]])
                }
                if g.chance(0.05) { results.append(["meta": ["type": ["quarterlyNetIncome"]]]) }
                var r: Any = results
                if g.chance(0.03) { r = (results as [Any]) + [7] }
                ts = body(["timeseries": ["result": r, "error": NSNull()]])
            } else { ts = g.pick(broken) }

            // Yahoo quoteSummary.
            var sm: Data?
            if g.chance(0.8) {
                var r: [String: Any] = [:]
                var price: [String: Any] = ["currency": g.pick(["USD", "EUR", "JPY"])]
                if g.chance(0.8) { price["longName"] = "Company \(n)" } else if g.chance(0.5) { price["shortName"] = "Co \(n)" }
                if g.chance(0.3) { price["financialCurrency"] = "USD" }
                if g.chance(0.8) { price["marketCap"] = finWrapped(&g, scale * 40 * (1 + g.unit())) }
                r["price"] = price
                var sd: [String: Any] = [:]
                for k in ["trailingPE", "forwardPE", "dividendYield", "trailingAnnualDividendYield", "dividendRate",
                          "trailingAnnualDividendRate", "payoutRatio", "marketCap"] where g.chance(0.6) {
                    sd[k] = finWrapped(&g, g.unit() * 40)
                }
                if g.chance(0.05) { sd["trailingPE"] = ["raw": "Infinity", "fmt": "∞"] }
                r["summaryDetail"] = sd
                var ks: [String: Any] = [:]
                for k in ["forwardPE", "trailingEps", "forwardEps"] where g.chance(0.6) { ks[k] = finWrapped(&g, g.unit() * 10) }
                r["defaultKeyStatistics"] = g.chance(0.05) ? "none" as Any : ks
                var cal: [String: Any] = [:]
                if let nf = future.first, g.chance(0.8) {
                    let t = Double(ISO8601DateFormatter().date(from: nf.text.prefix(10) + "T00:00:00Z")?.timeIntervalSince1970 ?? 0) + Double(20 + g.int(30)) * 86400
                    var ce: [String: Any] = ["earningsDate": [["raw": t, "fmt": "x"]]]
                    switch g.int(6) {
                    case 0: ce["isEarningsDateEstimate"] = true
                    case 1: ce["isEarningsDateEstimate"] = 1
                    case 2: ce["isEarningsDateEstimate"] = 2
                    case 3: ce["isEarningsDateEstimate"] = "true"
                    default: ce["isEarningsDateEstimate"] = false
                    }
                    if g.chance(0.05) { ce["earningsDate"] = [] as [Any] }
                    if g.chance(0.03) { ce["earningsDate"] = [5] }
                    cal["earnings"] = ce
                }
                if g.chance(0.5) { cal["exDividendDate"] = finWrapped(&g, 1_750_000_000 + g.unit() * 1e7) }
                if g.chance(0.5) { cal["dividendDate"] = finWrapped(&g, 1_750_000_000 + g.unit() * 1e7) }
                r["calendarEvents"] = cal
                // Last 4 quarters, adjusted EPS vs estimate.
                var hist: [Any] = []
                for q in reported.suffix(4) {
                    let t = ISO8601DateFormatter().date(from: q.text.prefix(10) + "T00:00:00Z")?.timeIntervalSince1970 ?? 0
                    var h: [String: Any] = ["quarter": finWrapped(&g, t + (g.chance(0.3) ? -3 * 86400 : 0))]
                    if g.chance(0.9) { h["epsActual"] = finWrapped(&g, q.adj) }
                    if g.chance(0.85) { h["epsEstimate"] = finWrapped(&g, q.adj * (0.95 + 0.1 * g.unit())) }
                    hist.append(h)
                }
                if g.chance(0.03) { hist.append("bad") }
                r["earningsHistory"] = ["history": hist]
                // Release revenue: the last 4 quarters, sometimes one more recent than the filings.
                if g.chance(0.7) {
                    let shift = g.chance(0.4) ? 1 : 0
                    let qs = Array(quarters.prefix(reported.count + shift).suffix(4))
                    var chart: [Any] = qs.map { q -> Any in ["date": "x", "revenue": finWrapped(&g, q.rev * (g.chance(0.1) ? 1.05 : 1.002))] }
                    if g.chance(0.03) { chart.append(3) }
                    r["earnings"] = ["financialsChart": ["quarterly": chart]]
                }
                // Forward estimates.
                var trend: [Any] = []
                let periods: [(String, String)] = [("0q", future.first?.text ?? "2025-12-31"), ("+1q", future.dropFirst().first?.text ?? "2026-03-31"),
                                                   ("0y", future.last?.text ?? "2026-09-30"), ("+1y", "2027-" + String((future.last?.text ?? "2026-09-30").suffix(5))),
                                                   ("-5d", "2025-10-01"), ("+5y", "2030-12-31")]
                for (p, e) in periods where !g.chance(0.1) {
                    func est(_ v: Double) -> [String: Any] {
                        var d: [String: Any] = [:]
                        if !g.chance(0.1) { d["avg"] = finWrapped(&g, v) }
                        if g.chance(0.8) { d["high"] = finWrapped(&g, v * 1.1) }
                        if g.chance(0.8) { d["low"] = finWrapped(&g, v * 0.9) }
                        if g.chance(0.8) { d["numberOfAnalysts"] = finWrapped(&g, Double(1 + g.int(40)) + (g.chance(0.1) ? 0.6 : 0)) }
                        return d
                    }
                    let annual = p.hasSuffix("y")
                    trend.append(["period": p, "endDate": finDateText(&g, e), "growth": ["raw": 0.1],
                                  "earningsEstimate": est(eps0 * (annual ? 4 : 1)), "revenueEstimate": est(scale * (annual ? 6 : 1.5))])
                }
                if g.chance(0.03) { trend.append(NSNull()) }
                r["earningsTrend"] = ["trend": trend]
                var res: Any = [r]
                if g.chance(0.04) { res = [] as [Any] }
                if g.chance(0.03) { res = [r, 1] as [Any] }
                sm = body(["quoteSummary": ["result": res, "error": NSNull()]])
            } else { sm = g.pick(broken) }

            // Nasdaq forecasts.
            var nd: Data?
            if g.chance(0.6) {
                let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
                func label(_ y: Int, _ m: Int) -> String {
                    switch g.int(30) {
                    case 0: return ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][m - 1] + " \(y)"
                    case 1: return months[m - 1].uppercased() + " \(y)"
                    case 2: return " " + months[m - 1] + "  \(y) "
                    case 3: return "Sept \(y)"
                    case 4: return months[m - 1] + "\(y)"
                    default: return months[m - 1] + " \(y)"
                    }
                }
                func row(_ q: (text: String, y: Int, m: Int, d: Int, rev: Double, eps: Double, adj: Double), annual: Bool) -> Any {
                    let (y, m) = q.d < 10 ? (q.m == 1 ? (q.y - 1, 12) : (q.y, q.m - 1)) : (q.y, q.m)
                    let v = q.adj * (annual ? 4 : 1) * (g.chance(0.15) ? 1.3 : 1.0 + 0.04 * g.unit())
                    var r: [String: Any] = ["fiscalEnd": label(y, m), "consensusEPSForecast": finNumber(&g, v)]
                    if g.chance(0.8) { r["highEPSForecast"] = finNumber(&g, v * 1.1) }
                    if g.chance(0.8) { r["lowEPSForecast"] = finNumber(&g, v * 0.9) }
                    if g.chance(0.8) { r["noOfEstimates"] = g.chance(0.2) ? String(3 + g.int(9)) as Any : 3 + g.int(9) }
                    if g.chance(0.03) { r["consensusEPSForecast"] = "--" }
                    return r
                }
                var qrows: [Any] = (future + []).prefix(5).map { row($0, annual: false) }
                if g.chance(0.3), let last = reported.last { qrows.insert(row(last, annual: false), at: 0) }
                var yrows: [Any] = future.enumerated().filter { $0.offset % 4 == 3 || $0.offset == future.count - 1 }.map { row($0.element, annual: true) }
                if g.chance(0.03) { qrows.append(4) }
                if g.chance(0.03) { yrows = [] }
                var data: [String: Any] = ["quarterlyForecast": ["rows": qrows], "yearlyForecast": ["rows": yrows]]
                if g.chance(0.05) { data["yearlyForecast"] = "none" }
                let nullData: [String: Any] = ["data": NSNull()]
                let full: [String: Any] = ["data": data, "message": NSNull()]
                nd = body(g.chance(0.04) ? nullData : full)
            } else { nd = g.pick(broken) }

            // SEC company facts.
            var sec: Data?
            if g.chance(0.5) {
                var facts: [String: Any] = [:]
                let metrics: [(String, String, Bool)] = [("RevenueFromContractWithCustomerExcludingAssessedTax", "USD", false), ("Revenues", "USD", false),
                                                         ("SalesRevenueNet", "USD", false), ("EarningsPerShareDiluted", "USD/shares", true),
                                                         ("EarningsPerShareBasicAndDiluted", "USD/shares", true), ("GrossProfit", "USD", false),
                                                         ("OperatingIncomeLoss", "USD", false), ("NetIncomeLoss", "USD", false), ("ProfitLoss", "USD", false)]
                for (tag, unit, isEPS) in metrics where g.chance(0.45) {
                    var list: [Any] = []
                    var fiscal: [(String, Double)] = []      // (start, value) of the year's first 3 quarters
                    for (i, q) in reported.enumerated() {
                        let v = isEPS ? q.eps : q.rev * (tag.hasPrefix("Gross") ? 0.4 : tag.hasPrefix("Op") ? 0.2 : tag.hasPrefix("Net") || tag.hasPrefix("Profit") ? 0.15 : 1)
                        let prev = i > 0 ? reported[i - 1] : nil
                        let start = prev.map { p -> String in
                            let dt = ISO8601DateFormatter().date(from: p.text.prefix(10) + "T00:00:00Z")!.addingTimeInterval(86400)
                            let c = Calendar.utc.dateComponents([.year, .month, .day], from: dt)
                            return finYMD(c.year!, c.month!, c.day!)
                        } ?? finYMD(q.y, max(1, q.m - 2), 1)
                        let isQ4 = i % 4 == 3
                        let filedY = q.m >= 11 ? q.y + 1 : q.y, filedM = q.m >= 11 ? (q.m + 2) % 12 : q.m + 1
                        let filed = finYMD(filedY, max(filedM, 1), 10 + g.int(15))
                        if !isQ4 || g.chance(0.2) {
                            list.append(["start": start, "end": q.text, "val": v, "form": isQ4 ? "10-K" : "10-Q", "filed": filed, "fy": q.y, "fp": "Q"])
                            if g.chance(0.1) {   // restated in a later filing
                                list.append(["start": start, "end": q.text, "val": v * 1.01, "form": "10-Q/A", "filed": finYMD(filedY + 1, max(filedM, 1), 5), "fy": q.y])
                            }
                            if g.chance(0.1) { list.append(["start": start, "end": q.text, "val": v, "form": "8-K", "filed": filed]) }
                        }
                        fiscal.append((start, v))
                        if isQ4, fiscal.count == 4 {
                            let fyStart = fiscal[0].0
                            let total = fiscal.reduce(0) { $0 + $1.1 } * (g.chance(0.1) ? 1.02 : 1)
                            list.append(["start": fyStart, "end": q.text, "val": total, "form": "10-K", "filed": filed])
                            // Year to date (6 / 9 months): ignored.
                            list.append(["start": fyStart, "end": reported[i - 1].text, "val": total * 0.75, "form": "10-Q", "filed": filed])
                            fiscal = []
                        } else if isQ4 { fiscal = [] }
                        if g.chance(0.02) { list.append(["start": "bad", "end": q.text, "val": v, "form": "10-Q"]) }
                        if g.chance(0.02) { list.append(["start": start, "end": q.text, "val": "12", "form": "10-Q", "filed": filed]) }
                    }
                    var units: [String: Any] = [unit: list]
                    if g.chance(0.05) { units[unit] = list + [1] }
                    if g.chance(0.05) { units = ["EUR": list] }
                    facts[tag] = ["label": tag, "units": units]
                }
                let noGaap: [String: Any] = ["facts": ["dei": [String: Any]()]]
                let withGaap: [String: Any] = ["cik": 1, "facts": ["us-gaap": facts]]
                sec = body(g.chance(0.05) ? noGaap : withGaap)
            } else { sec = g.pick(broken) }
            out.append(FinCase(timeseries: ts, summary: sm, sec: sec, nasdaq: nd))
        }
        return out
    }

    func testFinancials() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)   // Oct 2025: the generator's "now"
        for (i, c) in Self.finCases().enumerated() {
            let sec = c.sec.flatMap { SECFacts.parse($0, now: now) }
            check("fin.sec", "\(i)", rust: { () -> [String: [(Date, Double)]]?? in .some(sec) })
            check("fin.summaryOK", "\(i)", rust: { FinancialsProvider.hasSummary(c.summary) })
            check("fin.assemble", "\(i)", rust: { () -> Financials?? in
                .some(FinancialsProvider.assemble(timeseries: c.timeseries, summary: c.summary, sec: sec ?? [:], nasdaq: c.nasdaq))
            })
            check("fin.timeseriesOnly", "\(i)", rust: { () -> Financials?? in
                .some(FinancialsProvider.assemble(timeseries: c.timeseries, summary: nil, sec: [:], nasdaq: nil))
            })
            check("fin.summaryNasdaq", "\(i)", rust: { () -> Financials?? in
                .some(FinancialsProvider.assemble(timeseries: nil, summary: c.summary, sec: [:], nasdaq: c.nasdaq))
            })
        }
        report()
    }
}
