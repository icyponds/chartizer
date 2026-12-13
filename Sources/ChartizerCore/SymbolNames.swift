import Foundation

// Plain names for symbols: a table of futures roots (with contract months decoded), the built-in instruments, and
// names Yahoo sends with quotes (company names), remembered for the session.

struct FuturesInfo: Equatable {
    let root: String
    let name: String          // "Corn"
    let exchange: String      // "CBOT"
    let month: String?        // "2nd month", "Dec 2026"; nil for the front month (N = 1)
    var nth: Int? = nil       // continuous: 1 for ZC1!, 2 for ZC2!
    var contract: (month: Int, year: Int)? = nil   // dated: ZCZ6 → (12, 2026)

    static func == (a: Self, b: Self) -> Bool { a.root == b.root && a.month == b.month }

    /// "Corn · Dec 2026", or just "Corn" for the front month.
    var label: String { month.map { "\(name) · \($0)" } ?? name }

    private static let monthCodes: [Character: Int] = ["F": 1, "G": 2, "H": 3, "J": 4, "K": 5, "M": 6, "N": 7, "Q": 8, "U": 9, "V": 10, "X": 11, "Z": 12]

    /// root: (name, exchange)
    static let roots: [String: (String, String)] = [
        // Equity indices
        "ES": ("E-mini S&P 500", "CME"), "MES": ("Micro E-mini S&P 500", "CME"), "NQ": ("E-mini Nasdaq-100", "CME"),
        "MNQ": ("Micro E-mini Nasdaq-100", "CME"), "YM": ("E-mini Dow", "CBOT"), "MYM": ("Micro E-mini Dow", "CBOT"),
        "RTY": ("E-mini Russell 2000", "CME"), "M2K": ("Micro E-mini Russell 2000", "CME"), "EMD": ("E-mini S&P MidCap 400", "CME"),
        "NKD": ("Nikkei 225 (USD)", "CME"), "NIY": ("Nikkei 225 (Yen)", "CME"),
        "FDAX": ("DAX", "Eurex"), "FDXM": ("Mini-DAX", "Eurex"), "FESX": ("Euro Stoxx 50", "Eurex"), "FSMI": ("SMI", "Eurex"),
        // Rates
        "ZT": ("2-Year T-Note", "CBOT"), "Z3N": ("3-Year T-Note", "CBOT"), "ZF": ("5-Year T-Note", "CBOT"), "ZN": ("10-Year T-Note", "CBOT"),
        "TN": ("Ultra 10-Year T-Note", "CBOT"), "ZB": ("30-Year T-Bond", "CBOT"), "UB": ("Ultra T-Bond", "CBOT"),
        "ZQ": ("30-Day Fed Funds", "CBOT"), "SR3": ("3-Month SOFR", "CME"), "SR1": ("1-Month SOFR", "CME"), "GE": ("Eurodollar", "CME"),
        "FGBL": ("Euro-Bund", "Eurex"), "FGBM": ("Euro-Bobl", "Eurex"), "FGBS": ("Euro-Schatz", "Eurex"), "FGBX": ("Euro-Buxl", "Eurex"),
        "FOAT": ("Euro-OAT", "Eurex"), "FBTP": ("Euro-BTP", "Eurex"),
        // Currencies
        "6E": ("Euro FX", "CME"), "M6E": ("Micro EUR/USD", "CME"), "6J": ("Japanese Yen", "CME"), "6B": ("British Pound", "CME"),
        "M6B": ("Micro GBP/USD", "CME"), "6A": ("Australian Dollar", "CME"), "M6A": ("Micro AUD/USD", "CME"), "6C": ("Canadian Dollar", "CME"),
        "6S": ("Swiss Franc", "CME"), "6N": ("New Zealand Dollar", "CME"), "6M": ("Mexican Peso", "CME"), "6L": ("Brazilian Real", "CME"),
        "DX": ("US Dollar Index", "ICE US"),
        // Energy
        "CL": ("WTI Crude Oil", "NYMEX"), "MCL": ("Micro WTI Crude Oil", "NYMEX"), "QM": ("E-mini Crude Oil", "NYMEX"),
        "BZ": ("Brent Crude Oil", "NYMEX"), "NG": ("Natural Gas", "NYMEX"), "QG": ("E-mini Natural Gas", "NYMEX"),
        "RB": ("RBOB Gasoline", "NYMEX"), "HO": ("Heating Oil (ULSD)", "NYMEX"),
        // Metals
        "GC": ("Gold", "COMEX"), "MGC": ("Micro Gold", "COMEX"), "SI": ("Silver", "COMEX"), "SIL": ("Micro Silver", "COMEX"),
        "HG": ("Copper", "COMEX"), "MHG": ("Micro Copper", "COMEX"), "ALI": ("Aluminum", "COMEX"),
        "PL": ("Platinum", "NYMEX"), "PA": ("Palladium", "NYMEX"),
        // Grains and oilseeds
        "ZC": ("Corn", "CBOT"), "XC": ("Mini Corn", "CBOT"), "ZW": ("Chicago Wheat", "CBOT"), "XW": ("Mini Wheat", "CBOT"),
        "KE": ("KC HRW Wheat", "CBOT"), "MWE": ("Spring Wheat", "MGEX"), "ZS": ("Soybeans", "CBOT"), "XK": ("Mini Soybeans", "CBOT"),
        "ZM": ("Soybean Meal", "CBOT"), "ZL": ("Soybean Oil", "CBOT"), "ZO": ("Oats", "CBOT"), "ZR": ("Rough Rice", "CBOT"),
        // Livestock and dairy
        "LE": ("Live Cattle", "CME"), "GF": ("Feeder Cattle", "CME"), "HE": ("Lean Hogs", "CME"), "DC": ("Class III Milk", "CME"),
        "LBR": ("Lumber", "CME"), "LBS": ("Lumber", "CME"),
        // Softs
        "KC": ("Coffee", "ICE US"), "CC": ("Cocoa", "ICE US"), "SB": ("Sugar No. 11", "ICE US"), "CT": ("Cotton", "ICE US"),
        "OJ": ("Orange Juice", "ICE US"),
        // Volatility and crypto
        "VX": ("VIX Futures", "Cboe CFE"), "VXM": ("Mini VIX Futures", "Cboe CFE"),
        "BTC": ("Bitcoin (CME)", "CME"), "MBT": ("Micro Bitcoin", "CME"), "ETH": ("Ether (CME)", "CME"), "MET": ("Micro Ether", "CME"),
    ]

    /// ZC1!, ZC2!, ZCZ6, ZCZ26, ZCZ2026, ZC=F, ZCZ26.CBT, CBOT:ZC1!.
    static func of(_ raw: String) -> FuturesInfo? {
        var s = raw.uppercased().trimmingCharacters(in: .whitespaces)
        if let c = s.lastIndex(of: ":") { s = String(s[s.index(after: c)...]) }
        if let d = s.firstIndex(of: ".") { s = String(s[..<d]) }
        if s.hasSuffix("=F") { s = String(s.dropLast(2)) + "1!" }
        // Longest root first, so MES isn't read as ES and M6E not as 6E.
        for len in stride(from: min(4, s.count), through: 1, by: -1) {
            let root = String(s.prefix(len))
            guard let (name, ex) = roots[root] else { continue }
            let rest = s.dropFirst(len)
            // A bare root (CL, GE, ZS…) is a stock ticker, not a future: a contract needs N! or a month and year.
            if rest.hasSuffix("!"), let n = Int(rest.dropLast()), n >= 1 {
                return FuturesInfo(root: root, name: name, exchange: ex, month: n == 1 ? nil : "\(ordinal(n)) month", nth: n)
            }
            if let code = rest.first, let m = monthCodes[code], let yy = Int(rest.dropFirst()), (1...4).contains(rest.count - 1) {
                let year = fullYear(yy, digits: rest.count - 1)
                let mon = DateFormatter().shortMonthSymbols[m - 1]
                return FuturesInfo(root: root, name: name, exchange: ex, month: "\(mon) \(year)", contract: (m, year))
            }
        }
        return nil
    }

    /// Yahoo's suffix for dated contracts of each exchange (ZCZ26.CBT).
    private static let yahooSuffix = ["CBOT": "CBT", "CME": "CME", "NYMEX": "NYM", "COMEX": "CMX", "ICE US": "NYB", "MGEX": "MGE"]
    private static let monthLetters = Array("FGHJKMNQUVXZ")
    /// Micro and mini contracts list the same months as their full-size root.
    private static let curveRoot = ["MES": "ES", "MNQ": "NQ", "M2K": "RTY", "MYM": "YM", "MCL": "CL", "QM": "CL", "QG": "NG",
                                    "MGC": "GC", "SIL": "SI", "MHG": "HG", "M6E": "6E", "M6B": "6B"]

    /// The Yahoo ticker of a dated contract (ZCZ6 → ZCZ26.CBT) or of the Nth nearest contract (CL2! → CLG27.NYM);
    /// nil for front months (Yahoo's ZC=F) and for exchanges Yahoo doesn't carry.
    static func yahooContract(_ raw: String, now: Date = Date()) -> String? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.optString("yahooContract", raw, now: now) { return r }
        #endif
        guard let f = of(raw), let sfx = yahooSuffix[f.exchange] else { return nil }
        if let (m, y) = f.contract {
            return "\(f.root)\(monthLetters[m - 1])\(String(format: "%02d", y % 100)).\(sfx)"
        }
        guard let n = f.nth, n >= 2, let spec = CurveSpec.of("\(curveRoot[f.root] ?? f.root)1!") else { return nil }
        let live = spec.contracts(from: now).filter { !expired(root: spec.root, month: $0.month, now: now) }
        guard live.count >= n else { return nil }
        // Same month as the full-size curve, with this root and its exchange.
        let code = live[n - 1].symbol.dropFirst(spec.root.count).prefix(3)
        return "\(f.root)\(code).\(sfx)"
    }

    /// Whether a contract month is no longer the one traded, matching when Yahoo's front month (=F) rolls: energy
    /// expires late in the month before delivery; index and currency futures trade into mid-month of their own;
    /// physically delivered grains, softs, metals, livestock and Treasuries roll before their month begins.
    private static func expired(root: String, month: Date, now: Date) -> Bool {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: now)
        let cm = cal.dateComponents([.year, .month], from: month)
        let monthsAhead = (cm.year! - c.year!) * 12 + (cm.month! - c.month!)
        if ["CL", "BZ", "NG", "RB", "HO"].contains(root) {
            return monthsAhead <= 0 || (monthsAhead == 1 && c.day! >= 19)
        }
        if ["ES", "NQ", "RTY", "YM", "6E", "6J", "6B"].contains(root) {
            return monthsAhead < 0 || (monthsAhead == 0 && c.day! >= 14)
        }
        return monthsAhead <= 0
    }

    private static func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }

    /// One digit: the year of this decade or the next that is closest ahead (Z6 in 2026 is 2026, Z5 is 2035
    /// unless that is far off; contracts trade at most a few years out).
    private static func fullYear(_ y: Int, digits: Int) -> Int {
        let now = Calendar.current.component(.year, from: Date())
        switch digits {
        case 4: return y
        case 2: return 2000 + y
        default:
            let base = now - now % 10 + y
            return base < now - 1 ? base + 10 : base
        }
    }
}

extension SymbolMap {
    /// Contract multiplier of a future (dollars per point of its quoted price); 1 when unknown.
    static func futuresMultiplier(_ s: String) -> Double {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.num(RustCore.symbol("multiplier", s)) { return r }
        #endif
        let m: [String: Double] = [
            "ES": 50, "MES": 5, "NQ": 20, "MNQ": 2, "YM": 5, "MYM": 0.5, "RTY": 50, "M2K": 5, "EMD": 100, "NKD": 5,
            "CL": 1000, "MCL": 100, "QM": 500, "BZ": 1000, "NG": 10000, "QG": 2500, "RB": 42000, "HO": 42000,
            "GC": 100, "MGC": 10, "SI": 5000, "SIL": 1000, "HG": 25000, "MHG": 2500, "PL": 50, "PA": 100,
            "ZC": 50, "ZW": 50, "ZS": 50, "KE": 50, "ZM": 100, "ZL": 600, "ZO": 50,
            "ZT": 2000, "ZF": 1000, "ZN": 1000, "TN": 1000, "ZB": 1000, "UB": 1000, "SR3": 2500, "ZQ": 4167,
            "6E": 125000, "6J": 12_500_000, "6B": 62500, "6A": 100000, "6C": 100000, "6S": 125000,
            "LE": 400, "GF": 500, "HE": 400, "KC": 375, "CC": 10, "SB": 1120, "CT": 500, "OJ": 150,
            "VX": 1000, "BTC": 5, "MBT": 0.1, "ETH": 50, "MET": 0.1,
        ]
        return FuturesInfo.of(s).flatMap { m[$0.root] } ?? 1
    }
}

/// Names Yahoo sends with quotes: company or fund name and exchange.
final class SymbolNames: @unchecked Sendable {
    static let shared = SymbolNames()
    private let lock = NSLock()
    private var names: [String: (name: String, exchange: String?)] = [:]

    func note(_ symbol: String, name: String?, exchange: String?) {
        guard let n = name?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return }
        lock.lock(); names[symbol.uppercased()] = (n, exchange); lock.unlock()
    }

    /// The currency a symbol trades in, as the quote said ("USD", "EUR", "GBp" for pence).
    private var currencies: [String: String] = [:]
    func noteCurrency(_ symbol: String, _ cur: String?) {
        guard let c = cur?.trimmingCharacters(in: .whitespaces), !c.isEmpty else { return }
        lock.lock(); currencies[symbol.uppercased()] = c; lock.unlock()
    }
    /// What a symbol is priced in: crypto from its quote currency (stablecoins count as USD), else what its quotes
    /// said, nil when not known yet.
    func currency(_ symbol: String) -> String? {
        if let i = Instrument.parse(symbol), i.assetClass == .crypto { return ["USDT", "USDC", "USD", nil].contains(i.currency) ? "USD" : i.currency }
        lock.lock(); defer { lock.unlock() }
        return currencies[symbol.uppercased()]
    }

    private func cached(_ s: String) -> (name: String, exchange: String?)? {
        lock.lock(); defer { lock.unlock() }; return names[s.uppercased()]
    }

    /// Name, exchange and contract month (futures) for a symbol, when known.
    func describe(_ symbol: String) -> (name: String, exchange: String?, month: String?)? {
        if let f = FuturesInfo.of(symbol) {
            return (f.name + " Futures", f.exchange, f.month)
        }
        if let b = builtInName(symbol) { return (b, cached(symbol)?.exchange, nil) }
        // Aliases of a continuous future (GOLD, USOIL → GC=F, CL=F): the contract's name, not Yahoo's "Gold Feb 27".
        let y = SymbolMap.yahoo(symbol)
        if y.hasSuffix("=F"), let f = FuturesInfo.of(String(y.dropLast(2)) + "1!") {
            return (f.name + " Futures", f.exchange, nil)
        }
        // Broker index names (NAS100, US500…): the index, and the source the app shows it from.
        if let f = IndexCFD.family(symbol) {
            let k = IndexCFD.choice(symbol) ?? IndexCFD.automatic(f)
            return (f.name, IndexCFD.sourceTitle(f, k), nil)
        }
        if let c = cached(symbol) { return (c.name, c.exchange, nil) }
        return nil
    }

    /// "Corn Futures · CBOT", "Apple Inc. · NasdaqGS".
    func legendLabel(_ symbol: String) -> String? {
        guard let d = describe(symbol) else { return nil }
        return ([d.name + (d.month.map { ", \($0)" } ?? "")] + [d.exchange].compactMap { $0 }).joined(separator: " · ")
    }
}
