import XCTest
@testable import Chartizer

/// Writes core/golden/symbols.json: what the symbol rules (SymbolMap, Instrument, OCC, the translators, FuturesInfo,
/// CurveSpec, IndexCFD) return for a broad list of real-world symbols. Runs only when asked:
/// `GOLDEN_OUT=core/golden swift test --filter GoldenSymbolsTests`.
final class GoldenSymbolsTests: XCTestCase {
    // The goldens were the Swift code's answers (the reference the Rust core is checked against). The parts with a Swift
    // copy left are still written with the Rust core off (GOLDEN_VIA_RUST=1 writes the Rust core's instead); the rest
    // (indicators, bars, symbols, option math…) only exist in the Rust core now, and must export unchanged.
    override func setUp() {
        super.setUp()
        RustCore.enabled = ProcessInfo.processInfo.environment["GOLDEN_VIA_RUST"] == "1"
    }

    override func tearDown() {
        RustCore.enabled = ProcessInfo.processInfo.environment["CHARTIZER_RUST_CORE_OFF"] != "1"
        super.tearDown()
    }

    static let symbols: [String] = [
        // Stocks and ETFs
        "AAPL", "MSFT", "NVDA", "SPY", "QQQ", "IWM", "GLD", "BRK.B", "BRK-B", "BF.B", "GOLD", "CL", "GE", "ZS", "ES", "C", "F", "T",
        "NASDAQ:AAPL", "NYSE:IBM", "AMEX:SPY", "ARCA:GLD", "BATS:SPY", "CBOE:SPX", "US:AAPL", "NYSE:BRK.B", "NYSE:GOLD",
        "TSX:SHOP", "TSX:RCI.B", "LSE:VOD", "LSE:BP.", "HKEX:700", "HKEX:9988", "HKEX:12345", "SSE:600519", "SZSE:000001",
        "KRX:005930", "TSE:7203", "EURONEXT:MC", "MIL:ENI", "XETR:SAP", "OTC:TCEHY",
        "0700.HK", "005930.KS", "MC.PA", "7203.T", "VOD.L", "SAP.F", "ABC.V", "SHOP.TO", "RCI-B.TO", "SAP.DE", "ENI.MI", "600519.SS",
        "000001.SZ", "BP.L", "A.B.C", "X.YZ", "ZZ.Q",
        // Indices
        "SPX", "NDX", "DJI", "VIX", "RUT", "IXIC", "DXY", "US10Y", "TNX", "^GSPC", "^NDX", "^VIX", "^N225", "^SPX", "^TNX",
        "SP:SPX", "TVC:DXY", "TVC:SPX", "CBOE:VIX", "NASDAQ:NDX", "DJ:DJI", "RUSSELL:RUT", "INDEX:SPX", "NYSE:SPX", "TVC:US10Y",
        "NIKKEI", "NI225", "KOSPI", "MOVE", "SPX500", "NAS100", "US30", "US500", "US100", "USTEC", "US2000", "DJ30", "RUSSELL2000",
        "CAPITALCOM:NAS100", "OANDA:NAS100USD", "PEPPERSTONE:US500", "FX:US30", "NYSE:NAS100", "NAS100.P", "A:B:NAS100",
        "TVC:NI225", "KRX:KOSPI", "DX-Y.NYB",
        // Futures
        "ES1!", "NQ1!", "YM1!", "RTY1!", "CL1!", "CL2!", "CL3!", "CL12!", "GC1!", "GC2!", "SI2!", "NG2!", "ZC1!", "ZC2!", "ZS3!",
        "ZN2!", "6E2!", "6J3!", "ES2!", "ES5!", "MES2!", "MCL2!", "QM2!", "MGC2!", "M6E2!", "FDAX1!", "FDAX2!", "VX1!", "VX2!",
        "BTC1!", "MBT2!", "KC2!", "LE2!", "HE3!", "DX2!", "OJ2!", "ES0!", "ES-1!", "ES+2!", "ES!", "ESZ!", "XX1!",
        "CL=F", "ES=F", "GC=F", "ZC=F", "NQ=F", "XYZ=F",
        "ESZ6", "ESZ5", "ESZ7", "ESZ0", "ESZ9", "ESH6", "ESZ26", "ESZ2025", "ESZ2026", "ESZ025", "ZCZ6", "ZCH7", "MESU6", "6EM7",
        "CLF27", "CLF7", "NGZ26", "GCG27", "SR3H27", "SR3Z6", "FGBLZ6", "M2KU6", "M6EM7", "MESZ6", "ZCA6", "ESZ", "ESZ+6", "ESZ-6",
        "ESZ12345", "ZCZ26.CBT", "CLG27.NYM", "ESZ26.CME", "GCG27.CMX", "KCH27.NYB", "MWEZ26.MGE", "ESZ26.XYZ",
        "CME_MINI:ES1!", "CBOT:ZC1!", "NYMEX:CL2!", "COMEX:GC1!", "CME:ESZ2026", "CBOT:ZCZ26", "ICEUS:KC1!",
        "USOIL", "UKOIL", "SPOTBRENT", "NATURALGAS", "SILVER", "COPPER", "PLATINUM", "SOYBEAN", "CORN", "WHEAT",
        "TVC:GOLD", "TVC:USOIL", "OANDA:XAUUSD", "XAUUSD", "XAGUSD", "WTI", "BRENT", "NATGAS", "CAPITALCOM:GOLD", "NYSE:GOLD",
        // FX
        "EURUSD", "GBPJPY", "USDJPY", "AUDNZD", "USDCNH", "USDTRY", "FX:EURUSD", "OANDA:GBPUSD", "FX_IDC:USDJPY", "FOREXCOM:EURGBP",
        "PEPPERSTONE:EURUSD", "CAPITALCOM:EURUSD", "EURUSD=X", "JPY=X", "EURXYZ", "USDUSD", "EUR/USD", "eurusd",
        // Crypto
        "BTC-USD", "ETH-USD", "SOL-USDT", "BTC-EUR", "ETH-BTC", "BTC-XYZ", "BTC-USD-X", "-USD", "BTC-", "BTCUSD", "BTCUSDT",
        "COINBASE:BTCUSD", "COINBASE:ETHUSD", "COINBASE:SOLUSDC", "COINBASE:BTCEUR", "COINBASE:ETHBTC", "COINBASE:USD",
        "COINBASE:BTC-USD", "NYSE:BTC-USD", "KRAKEN:KASUSD", "KRAKEN:XBTUSD", "BINANCE:ETHUSDT", "BINANCE:BTCUSDT.P",
        "BINANCEUS:BTCUSD", "BITSTAMP:BTCUSD", "GEMINI:ETHUSD", "CRYPTO:BTCUSD", "BITFINEX:BTCUSD", "OKX:BTCUSDT.P", "BYBIT:SOLUSDT.P",
        "KUCOIN:KASUSDT", "MEXC:PEPEUSDT", "GATEIO:XRPUSDT", "BITGET:ETHUSDT", "HTX:BTCUSDT", "CRYPTOCOM:CROUSD",
        "HYPERLIQUID:HYPEUSD.P", "HYPERLIQUID:XYZ100USD.P", "HYPERLIQUID:SP500USD.P", "hyperliquid:hypeusd.p", "BTC-USD.P",
        "COINBASE:BTCGBP", "BINANCE:BTC", "UNKNOWN:BTCUSD", "COINBASE:", "coinbase:btcusd", "XYZ.P", ".P",
        "CRYPTOCAP:TOTAL", "CRYPTOCAP:TOTAL2", "CRYPTOCAP:BTC.D", "CRYPTOCAP:USDT.D", "CRYPTOCAP:BTC", "CRYPTOCAP:XYZ",
        "CRYPTOCAP:OTHERS", "TOTAL", "TOTAL3", "BTC.D", "OTHERS", "OTHERS.D", "cryptocap:eth.d", "DVOL", "DERIBIT:DVOL",
        "ETHDVOL", "DERIBIT:ETHDVOL", "deribit:dvol", "BTCDVOL",
        // Options (OCC)
        "AAPL261218C00200000", "SPY270115P00450500", "AAPL  261218C00200000", "BRK.B261218C00450000", "SPXW261218P05000000",
        "A261218C00001500", "TOOLONG261218C00200000", "AAPL261218X00200000", "AAPL2612A8C00200000", "AAPL261218C0020000A",
        "AAPL261218C+0200000", "AAPL261218C-0200000", "1234261218C00200000", "aapl261218c00200000", "AAPL261218C99999999",
        "AAPL261218C00000001", "OPRA:AAPL261218C00200000",
        // Rates and FRED
        "FRED:SOFR", "FRED:DGS10", "ECONOMICS:USCPI", "FRED:SOFR - FRED:IORB", "US01Y", "US02Y", "US20Y", "DE10Y", "JP10Y", "GB10Y",
        "IT10Y", "FR10Y", "US1M", "US03MY", "US3M", "US06MY", "US05Y", "US07Y", "US30Y", "TVC:US02Y", "CNBC:US10Y", "BONDS:DE10Y",
        "CA10Y", "AU10Y", "CN10Y", "ES10Y", "DE30Y", "NYSE:US10Y", "FRED:A:B", "fred:gdp",
        // Provider formats
        "/ES", "/ESZ26", "/ESZ6", "/CL", "/es", "/XYZ", "$SPX", "$VIX", "BRK/B", "BTC/USD", "ETH/USDT", "SOL/US",
        "AAPL:2026:12:18:CALL:200", "AAPL:2026:12:18:PUT:202.5", "SPY:2027:01:15:PUT:450.5", "AAPL:2026:12:18:CALL:x",
        // Formulas, portfolios, odd input
        "AAPL/MSFT", "(NVDA+AMD)/2", "SPY*2-QQQ", "AAPL+", "PF:Growth", "PFGEO:Growth", "pfgeo:My Mix", "PF:A:B",
        "", " ", "  aapl ", "\tES1!", "aapl", "brk.b", "es1!", "cl=f", "::", ":AAPL", "AAPL:", "A:B:C", "NASDAQ:", "1234", "2330",
        "ÄPFEL", "straße", "XETR:ÄÖÜ", "日経", "EUR€", "A_B:C", "NAS_DAQ:AAPL", "X1:Y", "^", "!", "1!", "=F", "=X", ".", "-",
    ]

    static func f(_ x: Double) -> String { String(format: "%016llx", x.bitPattern) }
    static func o(_ s: String?) -> Any { s ?? NSNull() }
    static func o(_ x: Int?) -> Any { x ?? NSNull() }

    /// Absent fields are left out, to keep the file small.
    static func j(_ i: Instrument?) -> Any {
        guard let i else { return NSNull() }
        let d: [String: Any?] = ["class": i.assetClass.rawValue, "root": i.root, "venue": i.venue, "currency": i.currency,
                                 "continuous": i.continuous, "contract_month": i.contractMonth, "contract_year": i.contractYear,
                                 "expiry": i.expiry, "right": i.right?.rawValue, "strike": i.strike.map(f), "perp": i.perp ? true : nil,
                                 "symbol": i.symbol, "occ": OCC.symbol(i, padded: false), "occ_padded": OCC.symbol(i, padded: true)]
        return d.compactMapValues { $0 }
    }

    static func j(_ f: FuturesInfo?) -> Any {
        guard let f else { return NSNull() }
        return ["root": f.root, "name": f.name, "exchange": f.exchange, "month": o(f.month), "nth": o(f.nth),
                "contract": f.contract.map { [$0.month, $0.year] } ?? NSNull(), "label": f.label] as [String: Any]
    }

    static func j(_ c: CurveSpec?) -> Any {
        guard let c else { return NSNull() }
        return ["root": c.root, "exchange": c.exchange, "name": c.name, "months": c.months, "count": c.count] as [String: Any]
    }

    func testSymbols() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["GOLDEN_OUT"] == nil, "set GOLDEN_OUT to write goldens")
        // FuturesInfo reads the year in the device's zone, and SymbolMap.yahoo the clock: pin the zone, record the clock.
        let savedTZ = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        defer { NSTimeZone.default = savedTZ }
        let now = Date()
        let f = Self.f

        var rows: [[String: Any]] = []
        for raw in Self.symbols {
            let inst = Instrument.parse(raw)
            var r: [String: Any] = [
                "raw": raw,
                "is_perp": SymbolMap.isPerp(raw),
                "crypto_parts": SymbolMap.cryptoParts(raw).map { [$0.0, $0.1, $0.2] } ?? NSNull(),
                "crypto_product": Self.o(SymbolMap.cryptoProduct(raw)),
                "yahoo": SymbolMap.yahoo(raw),
                "fred": Self.o(SymbolMap.fredSeries(raw)),
                "cnbc": Self.o(SymbolMap.cnbcSymbol(raw)),
                "dvol": Self.o(SymbolMap.dvolCurrency(raw)),
                "unsupported": SymbolMap.unsupported(raw),
                "display": SymbolMap.display(raw),
                "has_financials": SymbolMap.hasFinancials(raw),
                "has_extended": SymbolMap.hasExtendedSession(raw),
                "multiplier": f(SymbolMap.futuresMultiplier(raw)),
                "cap": Self.o(CapSeries.of(raw)?.rawValue),
                "futures": Self.j(FuturesInfo.of(raw)),
                "yahoo_contract": Self.o(FuturesInfo.yahooContract(raw)),
                "curve": Self.j(CurveSpec.of(raw)),
                "index_family": Self.o(IndexCFD.family(raw)?.name),
                "occ": Self.j(OCC.parse(raw)),
                "instrument": Self.j(inst),
                "reparsed": Self.j(inst.flatMap { Instrument.parse($0.symbol) }),
            ]
            var ts: [String: Any] = [:]
            for t in SymbolTranslators.all {
                var x: [String: Any] = ["from": Self.j(t.instrument(from: raw))]
                if let inst {
                    let s = t.symbol(for: inst)
                    x["symbol"] = Self.o(s)
                    x["lookup"] = t.needsLookup(inst)
                    x["back"] = Self.j(s.flatMap { t.instrument(from: $0) })
                    if let ib = t as? IBKRTranslator { x["key"] = ib.searchKey(inst) ?? NSNull() }
                }
                ts[t.provider] = x
            }
            r["translators"] = ts
            rows.append(r)
        }

        // Fixed clocks, around the roll days (14th, 19th) and the turn of the year.
        let clocks: [Double] = [1_767_225_600, 1_767_225_599, 1_768_348_800, 1_768_435_199, 1_768_435_200, 1_768_780_800,
                                1_768_867_199, 1_768_867_200, 1_773_446_400, 1_781_222_400, 1_796_947_200, 1_798_675_200,
                                1_798_761_599, 1_800_000_000, 1_700_000_000]
        let nths = ["CL2!", "CL3!", "CL12!", "CL30!", "BZ2!", "NG5!", "RB2!", "HO2!", "ES2!", "ES3!", "NQ2!", "RTY2!", "YM2!",
                    "6E2!", "6J2!", "6B2!", "MES2!", "MCL2!", "QM2!", "QG2!", "MGC2!", "SIL2!", "MHG2!", "M6E2!", "M6B2!", "GC2!",
                    "SI2!", "HG3!", "PL2!", "PA2!", "ZC2!", "ZW2!", "ZS2!", "ZL2!", "ZM2!", "KC2!", "SB2!", "CC2!", "CT2!",
                    "LE2!", "HE2!", "ZN2!", "ZB2!", "ZF2!", "ZT2!", "6A2!", "FDAX2!", "ZO2!", "ZC11!"]
        var contracts: [[String: Any]] = []
        for t in clocks {
            let d = Date(timeIntervalSince1970: t)
            for n in nths { contracts.append(["raw": n, "t": f(t), "out": Self.o(FuturesInfo.yahooContract(n, now: d))]) }
        }
        let roots = ["CL", "BZ", "NG", "RB", "HO", "GC", "SI", "HG", "PL", "PA", "ZC", "ZW", "ZS", "ZL", "ZM", "KC", "SB", "CC", "CT",
                     "LE", "HE", "ES", "NQ", "RTY", "YM", "ZN", "ZB", "ZF", "ZT", "6E", "6J", "6B"]
        var curves: [[String: Any]] = []
        for t in clocks.prefix(6) {
            for r in roots {
                let spec = CurveSpec.of("\(r)1!")!
                curves.append(["root": r, "t": f(t),
                               "out": spec.contracts(from: Date(timeIntervalSince1970: t)).map { [$0.symbol, f($0.month.timeIntervalSince1970)] }])
            }
        }

        // US session of times across a day, both DST changes and fractional / negative seconds.
        var sessions: [[String: Any]] = []
        for base in [1_710_000_000.0, 1_710_050_400, 1_730_600_000, 1_752_000_000, -86_400.5] {
            for k in 0..<120 {
                let t = base + Double(k) * 900 + (k % 3 == 0 ? 0.75 : 0)
                let s: String
                switch USSession.of(Date(timeIntervalSince1970: t)) {
                case .regular: s = "regular"; case .pre: s = "pre"; case .post: s = "post"; case .overnight: s = "overnight"
                }
                sessions.append(["t": f(t), "s": s])
            }
        }

        // Curve shapes: hand-made curves and seeded random ones.
        var seed: UInt64 = 99
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        var priceSets: [[Double]] = [[], [70], [70, 70], [70, 71], [71, 70], [70, 70.05], [0, 0, 0], [0, 1e-12, 0], [-5, -4, -3],
                                     (0..<12).map { 60 + Double($0) }, (0..<20).map { 80 - Double($0) * 0.5 },
                                     [1, 2, 1, 2, 1, 2, 1, 2], [100, 100.1, 100.2, 99, 100.3, 100.4, 100.5, 100.6, 100.7]]
        for k in 0..<40 {
            let n = k % 15 + 1, drift = (rnd() - 0.5) * 0.02, noise = rnd() * 0.01
            var p = 50 + rnd() * 100
            priceSets.append((0..<n).map { _ in p *= 1 + drift + (rnd() - 0.5) * noise; return p })
        }
        let structures = priceSets.map { p -> [String: Any] in
            let s = CurveStructure(p)
            return ["prices": p.map(f), "label": s.label, "up": s.up, "down": s.down, "flat": s.flat]
        }

        // Strike text (Swift's own Double description, as the E*TRADE and IBKR keys use it).
        let xs: [Double] = [0, -0.0, 0.5, 2.25, 200, 202.5, 450.5, 0.1 + 0.2, 1e-4, 9.99e-5, 1e-5, 1.5e-7, 123456.789, 99999.999,
                            1e15, 1e16, 1.5e16, 9007199254740992, 4503599627370495.5, 123456789012.25, -3.75, 1e21, 5e-324,
                            1.7976931348623157e308, 0.001, 1 / 3, 2.0 / 3, 1e-300, 12345678.9, .nan, .infinity, -.infinity, 1e17,
                            1234567890123456.7, 0.000123, 100000, 1e6, 0.3]
        let doubles = xs.map { x -> [String: Any] in
            var d: [String: Any] = ["x": f(x), "desc": String(x)]
            if x.isNaN || (x.isFinite && abs(x) < 9e18) { 
                // The strike part of an E*TRADE option symbol.
                let o = Instrument(assetClass: .option, root: "X", expiry: "2026-12-18", right: .call, strike: x)
                d["etrade"] = RuleTranslator.etrade.symbol(for: o).map { String($0.split(separator: ":").last ?? "") } ?? NSNull()
            }
            return d
        }

        let titles = IndexCFD.families.flatMap { fam in
            IndexCFD.Kind.allCases.map { ["family": fam.name, "kind": $0.rawValue, "title": IndexCFD.sourceTitle(fam, $0)] }
        }
        let families = IndexCFD.families.map { fam -> [String: Any] in
            ["name": fam.name, "kinds": fam.kinds.map(\.rawValue),
             "symbols": IndexCFD.Kind.allCases.map { Self.o(fam.symbol($0)) }]
        }
        let named = ["yahoo", "Yahoo", "SCHWAB", "e*trade", "E*TRADE", "Tradier", "alpaca", "TASTYTRADE", "ibkr", "nope", ""]
            .map { ["name": $0, "provider": Self.o(SymbolTranslators.named($0)?.provider)] }

        let obj: [String: Any] = ["now": f(now.timeIntervalSince1970), "tz": "America/New_York", "symbols": rows,
                                  "contracts": contracts, "curves": curves, "sessions": sessions, "structures": structures,
                                  "doubles": doubles, "index_titles": titles, "families": families, "named": named]
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GOLDEN_OUT"]!)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let d = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try d.write(to: out.appendingPathComponent("symbols.json"))
    }
}
