import XCTest
@testable import Chartizer

/// Option chains (option_chain.rs): Yahoo v7 and Deribit book-summary answers read into chains, the chain's pricing
/// (IV, greeks, theoretical value from the mid), the venue of a chart symbol and the expiry-day helpers, against the
/// Swift answers recorded before the Swift copy went (fixtures/rust-core/testOptionChains.json). The answers are made
/// up here from a seeded generator (shapes as the services send them, plus broken ones), so nothing is fetched.
extension RustCoreTests {
    static let optNow = Date(timeIntervalSince1970: 1_765_000_000)   // Dec 6 2025

    static func optValue(_ g: inout FinGen, _ v: Double) -> Any {
        switch g.int(40) {
        case 0: return String(v)
        case 1: return ["raw": v, "fmt": String(format: "%.2f", v)]
        case 2: return NSNull()
        case 3: return "x"
        case 4: return true
        case 5: return String(format: "0x%llx", Int64(max(0, min(v, 1e9))))
        default: return v
        }
    }

    static func optYahooBodies() -> [Data] {
        var g = FinGen(s: 0x0F7_10C5_A11D_BEEF)
        func body(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
        var out: [Data] = [Data(), Data("garbage".utf8), Data("[]".utf8), Data("{}".utf8),
                           Data("{\"optionChain\":{\"result\":[]}}".utf8), Data("{\"optionChain\":{\"result\":[1]}}".utf8),
                           Data("{\"optionChain\":{\"result\":[{\"expirationDates\":[]}]}}".utf8),
                           Data("{\"optionChain\":{\"result\":[{\"expirationDates\":[\"1766016000\"]}]}}".utf8),
                           Data("{\"optionChain\":{\"result\":[{\"expirationDates\":[1766016000, true]}]}}".utf8),
                           Data("{\"optionChain\":{\"result\":[{\"expirationDates\":[1766016000]}, 2]}}".utf8)]
        for n in 0..<300 {
            let spot = 5 + g.unit() * 600
            var dates: [Double] = []
            var d = 1_765_497_600.0 + 86400 * Double(g.int(10))
            for _ in 0..<(1 + g.int(12)) { dates.append(d); d += 86400 * Double(1 + g.int(30)) }
            let pick = dates[g.int(dates.count)]
            func side(_ right: String) -> [Any] {
                var rows: [Any] = []
                let step = spot < 50 ? 1.0 : (spot < 200 ? 2.5 : 5)
                var k = ((spot * 0.7) / step).rounded() * step
                for _ in 0..<g.int(40) {
                    k += step * Double(1 + (g.chance(0.1) ? g.int(3) : 0))
                    var row: [String: Any] = ["contractSymbol": "SYM\(Int(pick))\(right)\(Int(k * 1000))", "strike": g.chance(0.03) ? optValue(&g, k) : k]
                    let intrinsic = right == "C" ? max(0, spot - k) : max(0, k - spot)
                    let mid = intrinsic + spot * 0.02 * g.unit() + 0.01
                    if !g.chance(0.1) { row["bid"] = g.chance(0.1) ? 0 : optValue(&g, (mid * 0.95 * 100).rounded() / 100) }
                    if !g.chance(0.1) { row["ask"] = g.chance(0.05) ? 0 : optValue(&g, (mid * 1.05 * 100).rounded() / 100) }
                    if !g.chance(0.2) { row["lastPrice"] = optValue(&g, (mid * 100).rounded() / 100) }
                    if !g.chance(0.3) { row["change"] = optValue(&g, (g.unit() - 0.5) * 2) }
                    if !g.chance(0.3) { row["volume"] = g.chance(0.05) ? "12" : Double(g.int(5000)) }
                    if !g.chance(0.3) { row["openInterest"] = Double(g.int(50000)) + (g.chance(0.05) ? 0.7 : 0) }
                    if !g.chance(0.2) { row["impliedVolatility"] = optValue(&g, 0.1 + g.unit()) }
                    if g.chance(0.02) { row["contractSymbol"] = 5 }
                    if g.chance(0.02) { row.removeValue(forKey: "strike") }
                    rows.append(row)
                }
                if g.chance(0.03) { rows.append("junk") }
                return rows
            }
            var quote: [String: Any] = ["regularMarketPrice": optValue(&g, spot)]
            if g.chance(0.6) { quote["dividendYield"] = optValue(&g, g.unit() * 3) }
            if g.chance(0.3) { quote["trailingAnnualDividendYield"] = optValue(&g, g.unit() * 0.03) }
            if g.chance(0.8) { quote["regularMarketTime"] = 1_765_000_000 + Double(g.int(100_000)) }
            if g.chance(0.5) { quote["currency"] = g.pick(["USD", "EUR"]) }
            var opt: [String: Any] = ["calls": side("C"), "puts": side("P")]
            if !g.chance(0.1) { opt["expirationDate"] = optValue(&g, pick) }
            var optList: [Any] = [opt]
            if g.chance(0.05) { optList.append(3) }
            var r: [String: Any] = ["expirationDates": dates, "options": optList]
            if !g.chance(0.05) {
                if g.chance(0.03) { r["quote"] = "q" } else { r["quote"] = quote }
            }
            if g.chance(0.03) { r["options"] = [] as [Any] }
            if g.chance(0.02) { r["expirationDates"] = dates.map { String($0) } }
            out.append(body(["optionChain": ["result": [r], "error": NSNull()]]))
            if n % 50 == 0 { out.append(Data(String(decoding: body(["optionChain": ["result": [r]]]), as: UTF8.self).replacingOccurrences(of: "1.0", with: "1.00000000000000000001").utf8)) }
        }
        return out
    }

    static func optDeribitName(_ g: inout FinGen, _ cur: String, _ day: Date, _ k: Double, _ right: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "dMMMyy"
        let ds = f.string(from: day).uppercased()
        let ks = k == k.rounded() ? String(Int(k)) : String(k)
        switch g.int(60) {
        case 0: return "\(cur)-\(ds.lowercased())-\(ks)-\(right)"
        case 1: return "\(cur)--\(ds)-\(ks)-\(right)"
        case 2: return "\(cur)-\(ds)-\(ks)-\(right)-"
        case 3: return "\(cur)-\(ds)-\(ks)-X"
        case 4: return "\(cur)-0\(ds)-\(ks)-\(right)"
        case 5: return "\(cur)-\(ds)-\(ks)"
        case 6: return "\(cur)-\(ds.replacingOccurrences(of: "DEC", with: "DECEMBER"))-\(ks)-\(right)"
        case 7: return "\(cur)-\(ds.replacingOccurrences(of: "SEP", with: "SEPT"))-\(ks)-\(right)"
        case 8: return "\(cur)-32DEC26-\(ks)-\(right)"
        case 9: return "\(cur)-29FEB28-\(ks)-\(right)"
        case 10: return "\(cur)-\(ds)-1e5-\(right)"
        case 11: return "\(cur)-\(ds)-0x10-\(right)"
        case 12: return "\(cur)-\(ds)- 5-\(right)"
        case 13: return "\(cur)-\(String(ds.dropLast(2)))2027-\(ks)-\(right)"
        case 14: return "\(cur)-\(String(ds.dropLast(2)))7-\(ks)-\(right)"
        case 15: return "\(cur)-\(String(ds.dropLast(2)))49-\(ks)-\(right)"
        case 16: return "\(cur)-\(String(ds.dropLast(2)))50-\(ks)-\(right)"
        case 17: return "\(cur)-\(ds) -\(ks)-\(right)"
        case 18: return "\(cur)-\(ds.prefix(2)) \(ds.dropFirst(2))-\(ks)-\(right)"
        case 19: return "\(cur)-\(ds)X-\(ks)-\(right)"
        case 20: return "\(cur)-\(ds)-+\(ks)-\(right)"
        case 21: return "\(cur)-\(ds)-\(ks)-c"
        default: return "\(cur)-\(ds)-\(ks)-\(right)"
        }
    }

    static func optDeribitBodies() -> [(Data, String, Date?)] {
        var g = FinGen(s: 0xDE21_B17C_0FFE_E123)
        func body(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }
        var out: [(Data, String, Date?)] = [(Data(), "BTC", nil), (Data("{}".utf8), "BTC", nil), (Data("{\"result\":[]}".utf8), "ETH", nil),
                                            (Data("{\"result\":[1]}".utf8), "BTC", nil), (Data("{\"result\":{}}".utf8), "BTC", nil)]
        for _ in 0..<250 {
            let cur = g.pick(["BTC", "ETH"])
            let index = cur == "BTC" ? 60_000 + g.unit() * 60_000 : 2_000 + g.unit() * 3_000
            var days: [Date] = []
            var t = optNow.timeIntervalSince1970 - 86400 * 3
            for _ in 0..<(1 + g.int(8)) { t += 86400 * Double(1 + g.int(40)); days.append(Date(timeIntervalSince1970: (t / 86400).rounded(.down) * 86400)) }
            var rows: [Any] = []
            for day in days {
                let fwd = index * (1 + 0.01 * g.unit())
                for _ in 0..<g.int(14) {
                    let k = (index * (0.6 + 0.8 * g.unit()) / 1000).rounded() * 1000 + (g.chance(0.05) ? 0.5 : 0)
                    for right in ["C", "P"] where !g.chance(0.1) {
                        var row: [String: Any] = ["instrument_name": optDeribitName(&g, cur, day, k, right)]
                        if !g.chance(0.1) { row["estimated_delivery_price"] = optValue(&g, index) }
                        if !g.chance(0.1) { row["underlying_price"] = optValue(&g, fwd) }
                        let coin = max(0.0001, (right == "C" ? max(0, fwd - k) : max(0, k - fwd)) / index + 0.02 * g.unit())
                        if !g.chance(0.2) { row["bid_price"] = g.chance(0.1) ? NSNull() : optValue(&g, (coin * 0.95 * 10000).rounded() / 10000) }
                        if !g.chance(0.2) { row["ask_price"] = optValue(&g, (coin * 1.05 * 10000).rounded() / 10000) }
                        if !g.chance(0.4) { row["last"] = optValue(&g, (coin * 10000).rounded() / 10000) }
                        if !g.chance(0.2) { row["mark_price"] = optValue(&g, coin) }
                        if !g.chance(0.3) { row["volume"] = optValue(&g, g.unit() * 100) }
                        if !g.chance(0.3) { row["open_interest"] = g.unit() * 1000 }
                        if !g.chance(0.2) { row["mark_iv"] = optValue(&g, 30 + g.unit() * 60) }
                        if g.chance(0.02) { row["instrument_name"] = 7 }
                        rows.append(row)
                    }
                }
            }
            let expiry: Date? = g.chance(0.4) ? nil : Date(timeIntervalSince1970: optNow.timeIntervalSince1970 + 86400 * Double(g.int(200)) - 86400 * 10)
            out.append((body(["result": rows]), cur, expiry))
        }
        return out
    }

    static func optChainPrint(_ c: OptionChain) -> String {
        func contract(_ x: OptionContract) -> [Any] {
            let gr: [Any] = x.greeks.map { [$0.delta, $0.gamma, $0.theta, $0.vega, $0.rho] } ?? ["-"]
            return [x.id, x.right.rawValue, x.strike, x.expiry, x.bid as Any, x.ask as Any, x.last as Any, x.change as Any,
                    x.volume as Any, x.openInterest as Any, x.sourceIV as Any, x.iv as Any, gr, x.theo as Any, x.mid as Any]
        }
        let head: [Any] = [c.symbol, c.underlying, c.expiries, c.expiry, c.source, c.asOf, c.rate, c.yield, c.model.rawValue,
                           c.multiplier, c.currency, c.strikes, c.carry, c.atmStrike as Any, c.atmIV as Any]
        return fingerprint(head + [c.calls.map(contract), c.puts.map(contract)] as [Any])
    }

    func testOptionChains() {
        var chains: [OptionChain] = []
        for (i, d) in Self.optYahooBodies().enumerated() {
            let rate = [0.04, 0, 0.0525][i % 3]
            check("opt.yahoo", "\(i)", rust: { () -> String in
                do {
                    let c = try OptionsProvider.parseYahoo(d, symbol: "SYM", rate: rate, now: Self.optNow)
                    chains.append(c)
                    return Self.optChainPrint(c)
                } catch { return "error: \(error.localizedDescription)" }
            })
        }
        for (i, (d, cur, e)) in Self.optDeribitBodies().enumerated() {
            check("opt.deribit", "\(i)", rust: { () -> String in
                do {
                    let c = try OptionsProvider.parseDeribit(d, symbol: cur + "USD", cur: cur, expiry: e, now: Self.optNow)
                    chains.append(c)
                    return Self.optChainPrint(c)
                } catch { return "error: \(error.localizedDescription)" }
            })
        }
        for (i, c0) in chains.enumerated() {
            let shifts: [Double] = [0, 3600, 86400 * 3, -86400]
            for (j, dt) in shifts.enumerated() {
                var c = c0
                c.price(now: Self.optNow.addingTimeInterval(dt))
                check("opt.price", "\(i)|\(j)", rust: { Self.optChainPrint(c) })
            }
        }
        let syms = ["AAPL", "NASDAQ:AAPL", "^GSPC", "SPX", "SPY", "BTC", "ETH", "BTCUSD", "COINBASE:BTCUSD", "BINANCE:ETHUSDT", "SOLUSD",
                    "BTC-USD", "ETH-USDC", "DOGE-USD", "CL1!", "ES2!", "GC=F", "CLZ26", "US10Y", "FRED:SOFR", "DXY", "AAPL/MSFT",
                    "CRYPTOCAP:TOTAL", "DERIBIT:DVOL", "BINANCE:BTCUSDT.P", "EURUSD=X", "7203.T", "SAP.DE", "^VIX", "VIX", "", " ",
                    "brk.b", "KRAKEN:XBTUSD", "XBTUSD", "BTCUSDT", "ETHBTC", "ethusd", "TOTAL", "NVDA*2", "PF:Main"]
        for s in syms {
            check("opt.venue", s, rust: { () -> String in String(describing: OptionVenue.of(s)) })
        }
        var g = FinGen(s: 0x0DA7_E5EE_D123_4567)
        for i in 0..<3000 {
            let t = Date(timeIntervalSince1970: Double(g.int(3_000_000_000)) - 500_000_000 + (g.chance(0.3) ? g.unit() : 0))
            check("opt.closeOf", "\(i)", rust: { OptionsProvider.closeOf(t) })
            check("opt.closeOfNy", "\(i)", rust: { OptionsProvider.closeOf(nyDay: t) })
            check("opt.utcDay", "\(i)", rust: { OptionsProvider.utcDay(t) })
        }
        report()
    }
}
