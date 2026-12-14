import XCTest
@testable import Chartizer

/// The feeds that run on chartizer-data (RustData.swift, core/chartizer-ffi/src/swift_data.rs). Their parsing is
/// checked against the Swift answers recorded before the Swift copies went, in the Rust tests
/// (core/chartizer-data/tests: fred, …); here the bridge itself, and with `CHARTIZER_LIVE=1` each feed through the
/// app's URLSession transport.
final class RustDataTests: XCTestCase {
    func testQuoteDecoding() {
        let q = RustData.quotes(["A": [RustCore.hex(1.5), RustCore.hex(1.25)], "B": ["x"], "C": [RustCore.hex(2)]])
        XCTAssertEqual(q.count, 1)
        XCTAssertEqual(q["A"]?.price, 1.5)
        XCTAssertEqual(q["A"]?.previousClose, 1.25)
    }

    func testUnknownSymbolsGiveNothing() async throws {
        let b = try await FREDProvider.shared.bars(symbol: "AAPL", interval: .d1)
        XCTAssertTrue(b.isEmpty)
        let q = try await FREDProvider.shared.quotes(symbols: ["AAPL"])
        XCTAssertTrue(q.isEmpty)
    }

    private var live: Bool { ProcessInfo.processInfo.environment["CHARTIZER_LIVE"] == "1" }

    func testLiveFRED() async throws {
        try XCTSkipUnless(live, "CHARTIZER_LIVE=1")
        let b = try await FREDProvider.shared.bars(symbol: "FRED:DGS10", interval: .d1)
        XCTAssertGreaterThan(b.count, 10_000)
        let w = try await FREDProvider.shared.bars(symbol: "FRED:DGS10", interval: .w1)
        XCTAssertLessThan(w.count, b.count)
        let q = try await FREDProvider.shared.quotes(symbols: ["FRED:DGS10"])
        XCTAssertEqual(q["FRED:DGS10"]?.price, b.last?.close)
    }
}

extension RustDataTests {
    func testLiveCNBC() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CHARTIZER_LIVE"] == "1", "CHARTIZER_LIVE=1")
        let b = try await CNBCProvider.shared.bars(symbol: "US10Y", interval: .d1)
        XCTAssertGreaterThan(b.count, 5000)
        let h = try await CNBCProvider.shared.bars(symbol: "DE10Y", interval: .h1)
        XCTAssertGreaterThan(h.count, 100)
        let q = try await CNBCProvider.shared.quotes(symbols: ["US10Y", "DE10Y", "AAPL"])
        XCTAssertEqual(Set(q.keys), ["US10Y", "DE10Y"])
    }

    func testLiveDVOL() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CHARTIZER_LIVE"] == "1", "CHARTIZER_LIVE=1")
        let b = try await DeribitDVOLProvider().bars(symbol: "DVOL", interval: .d1)
        XCTAssertGreaterThan(b.count, 1000)
        let m = try await DeribitDVOLProvider().bars(symbol: "ETHDVOL", interval: .m15)
        XCTAssertGreaterThan(m.count, 100)
        let q = try await DeribitDVOLProvider().quotes(symbols: ["DERIBIT:DVOL"])
        XCTAssertGreaterThan(q["DERIBIT:DVOL"]?.price ?? 0, 0)
    }
}

extension RustDataTests {
    /// The roll fix through the bridge: fewer than two bars come back as they went; the May 2020 expiry's -37
    /// settlement takes the second month's (live: EIA's table, cached in a scratch folder by the test run).
    func testLiveCryptoCap() async throws {
        try XCTSkipUnless(live, "CHARTIZER_LIVE=1 (with CHARTIZER_CACHE_DIR set: the series are cached on disk)")
        let t = try await CryptoCapProvider.shared.bars(.total, interval: .d1)
        XCTAssertGreaterThan(t.count, 4000)
        let d = try await CryptoCapProvider.shared.bars(.btcD, interval: .m15)
        XCTAssertGreaterThan(d.count, 1000)
        let q = try await CryptoCapProvider.shared.quote(.usdtD)
        XCTAssertGreaterThan(q.price, 1)
    }

    func testLiveHyperliquid() async throws {
        try XCTSkipUnless(live, "CHARTIZER_LIVE=1 (with CHARTIZER_CACHE_DIR set: the market lists are cached on disk)")
        let m = MultiCryptoProvider()
        let b = try await m.bars(symbol: "HYPERLIQUID:BTCUSD.P", interval: .h1)
        XCTAssertGreaterThan(b.count, 4000)
        let q = try await m.quotes(symbols: ["HYPERLIQUID:BTCUSD.P", "HYPERLIQUID:HYPEUSDC", "HYPERLIQUID:XYZ100USD.P"])
        XCTAssertEqual(q.count, 3)
        let p = try XCTUnwrap(CryptoDirectory.shared.resolve("HYPERLIQUID:BTCUSD.P"))
        let stats = await m.perpStats(p)
        let st = try XCTUnwrap(stats)
        XCTAssertGreaterThan(st["open_interest_usd"] as? Double ?? 0, 1e6)
    }

    func testLiveYahooThroughRust() async throws {
        try XCTSkipUnless(live, "CHARTIZER_LIVE=1")
        let y = YahooProvider()
        let d = try await y.bars(symbol: "AAPL", interval: .d1)
        XCTAssertGreaterThan(d.count, 5000)
        let m = try await y.bars(symbol: "EURUSD", interval: .m15)
        XCTAssertGreaterThan(m.count, 1000)
        do { _ = try await y.bars(symbol: "NOPE_NOT_A_TICKER", interval: .d1); XCTFail("no error") } catch {}
        let ev = try await RoutedProvider(stocks: y).events(symbol: "AAPL")
        XCTAssertTrue(ev.contains { $0.kind == .dividend } && ev.contains { $0.kind == .earnings })
        let q = try await y.quotes(symbols: ["AAPL", "^GSPC", "EURUSD"])
        XCTAssertEqual(q.count, 3)
        XCTAssertGreaterThan(q["AAPL"]?.price ?? 0, 1)
        let sp = try await y.splits(symbol: "AAPL")
        XCTAssertTrue(sp.contains { $0.ratio == "4:1" })
    }

    func testLiveCryptoExchangesThroughRust() async throws {
        try XCTSkipUnless(live, "CHARTIZER_LIVE=1")
        let dir = CryptoDirectory.shared
        await dir.ensureLoaded()
        XCTAssertTrue(dir.isLoaded)
        XCTAssertEqual(dir.resolve("KRAKEN:BTCUSD")?.ws, "BTC/USD")
        XCTAssertEqual(dir.resolve("BINANCE:BTCUSDT")?.ws, "btcusdt")
        XCTAssertTrue(dir.feeds(for: "CRYPTO:BTCUSD").contains { $0.venue == .okx && $0.perp })
        XCTAssertGreaterThan(dir.search("ETH").count, 3)
        let m = MultiCryptoProvider()
        let d = try await m.bars(symbol: "CRYPTO:BTCUSD", interval: .d1)
        XCTAssertGreaterThan(d.count, 3000)      // Coinbase daily history since 2015
        XCTAssertNotNil(CryptoSources.shared.info("CRYPTO:BTCUSD"))
        for (s, iv) in [("KRAKEN:ETHUSD", Interval.h1), ("BINANCE:SOLUSDT", .m15), ("OKX:BTCUSDT.P", .h4), ("COINBASE:ETHUSD", .m5)] {
            let b = try await m.bars(symbol: s, interval: iv)
            XCTAssertGreaterThan(b.count, 100, s)
        }
        let q = try await m.quotes(symbols: ["CRYPTO:BTCUSD", "KRAKEN:ETHUSD", "BINANCE:SOLUSDT", "OKX:BTCUSDT.P"])
        XCTAssertEqual(q.count, 4)
        let p = try XCTUnwrap(dir.resolve("OKX:BTCUSDT.P"))
        let st = await m.perpStats(p)
        XCTAssertEqual(st?["funding_period"] as? String, "8h")
    }

    /// Yahoo's crumb session through URLSession's jar (net::send_in's session header), SEC filings, Deribit and a
    /// futures contract, all fetched by chartizer-data.
    func testLiveSessionFetchesThroughRust() async throws {
        try XCTSkipUnless(live, "CHARTIZER_LIVE=1")
        let f = try await FinancialsProvider.shared.load("AAPL")
        XCTAssertGreaterThan(f.marketCap ?? 0, 1e11)
        XCTAssertFalse(f.quarterly.isEmpty)
        XCTAssertTrue(f.fromSEC)
        let c = try await OptionsProvider.shared.chain("AAPL", expiry: nil, rate: 0.04, maxAge: 0)
        XCTAssertFalse(c.calls.isEmpty)
        let d = try await OptionsProvider.shared.chain("COINBASE:BTCUSD", expiry: nil, rate: 0, maxAge: 0)
        XCTAssertFalse(d.calls.isEmpty)
        let spec = try XCTUnwrap(CurveSpec.of("CL1!"))
        let curve = await CurveProvider.shared.load(spec)
        XCTAssertGreaterThan(curve.count, 6)
        let hits = await searchSymbols("apple")
        XCTAssertTrue(hits.contains { $0.symbol == "AAPL" })
        XCTAssertNotNil(searchContinuousCandidate("HE1!"))     // lean hogs: not built in, so Yahoo's chart is asked
        let fut = await searchSymbols("HE1!")
        XCTAssertEqual(fut.first?.symbol, "HE1!")
    }

    /// RoutedProvider's leaves routed by the core against the Swift routing, side by side on the same answers (each
    /// request fetched once, replayed for the second path): bars on four timeframes and quotes for every kind of source
    /// (stocks, FX, futures with the WTI fix, CNBC and FRED yields, DVOL, market caps and dominance, crypto on several
    /// exchanges, an index name, an unknown symbol), with the names, currencies and crypto sources noted.
    func testLiveRoutingMatchesSwift() async throws {
        try XCTSkipUnless(live, "CHARTIZER_LIVE=1")
        BrokerSecrets.store = MemorySecretStore()
        RustData.memo = RustData.Memo()
        defer { RustData.memo = nil; RustRoute.off = false }
        let p = RoutedProvider(stocks: BrokerFirstProvider(fallback: YahooProvider()))
        let syms = ["AAPL", "SPY", "FX:EURUSD", "CL1!", "ES1!", "GC1!", "US10Y", "DE10Y", "FRED:DGS10", "DVOL", "CRYPTOCAP:TOTAL",
                    "BTC.D", "USDT.D", "COINBASE:BTC-USD", "BINANCE:ETHUSDT", "KRAKEN:XBTUSD", "NAS100", "ZZZZQQX",
                    // Formulas (phase C: combined by the core's router).
                    "AAPL/COST", "(NVDA+AMD)/2", "SPY/FX:EURUSD", "COINBASE:BTC-USD/SPY", "US10Y-DE10Y", "AAPL/ZZZZQQX",
                    // Portfolios (phase D: built by the core's router from the book PortfolioBook.set hands it).
                    "PF:TESTMIX", "PFGEO:TESTMIX", "PF:TESTGBP", "PF:TESTBAD", "PF:NOSUCH"]
        let start = Date(timeIntervalSince1970: 1717372800)   // 2024-06-03
        let book = [
            Portfolio(name: "TESTMIX", holdings: [Holding(symbol: "AAPL", weight: 40), Holding(symbol: "7203.T", weight: 20),
                                                  Holding(symbol: "COINBASE:BTC-USD", weight: 20), Holding(symbol: "SPY", weight: 10, short: true)],
                      start: start, rebalance: .monthly, dividends: true),
            Portfolio(name: "TESTGBP", holdings: [Holding(symbol: "VOD.L", weight: 50), Holding(symbol: "AAPL", weight: 50)],
                      start: start, rebalance: .quarterly, base: "GBP"),
            Portfolio(name: "TESTBAD", holdings: [Holding(symbol: "AAPL", weight: 50), Holding(symbol: "ZZZZQQX", weight: 50)], start: start),
        ]
        PortfolioBook.shared.set(book)
        defer { PortfolioBook.shared.set([]) }
        let ivs: [Interval] = [.d1, .w1, .h1, .m5]
        let formulas = syms.filter { Expr.parse($0) != nil || Portfolio.isPortfolio($0) }
        func run() async -> [String: Any] {
            var o: [String: Any] = [:]
            // Daily formulas match their tickers by date in the device's zone: once more in Tokyo.
            let zone = NSTimeZone.default
            NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
            for s in formulas {
                for iv in [Interval.d1, .w1] {
                    do { o["tokyo \(s) \(iv.rawValue)"] = BrokerRecordTests.enc(try await p.bars(symbol: s, interval: iv)) }
                    catch { o["tokyo \(s) \(iv.rawValue)"] = "error: \(error.localizedDescription)" }
                }
            }
            NSTimeZone.default = zone
            for s in syms {
                for iv in ivs {
                    do { o["bars \(s) \(iv.rawValue)"] = BrokerRecordTests.enc(try await p.bars(symbol: s, interval: iv)) }
                    catch { o["bars \(s) \(iv.rawValue)"] = "error: \(error.localizedDescription)" }
                }
            }
            o["quotes"] = BrokerRecordTests.enc((try? await p.quotes(symbols: syms)) ?? [:])
            for p in book {
                let r = PortfolioBook.shared.result(p.id)
                o["result \(p.name)"] = r.map { (x: PortfolioResult) -> [String: Any] in
                    ["bars": BrokerRecordTests.enc(x.bars), "shares": x.shares, "cash": x.cash, "fx": x.fxRates, "pnl": x.pnl] } ?? "-"
            }
            for s in syms where Expr.parse(s) == nil && !Portfolio.isPortfolio(s) {
                o["currency \(s)"] = SymbolNames.shared.currency(s) ?? "-"
                o["crypto \(s)"] = CryptoSources.shared.info(s) ?? "-"
            }
            return o
        }
        RustRoute.off = true
        let old = await run()
        RustRoute.off = false
        let new = await run()
        // The Swift engine worded a holding's failure with the raw error (badResponse("…")); the core with its text.
        let oldText = old.mapValues { (v: Any) -> Any in
            guard let t = v as? String else { return v }
            return t.replacingOccurrences(of: #"badResponse\("(.*)"\)"#, with: "$1", options: .regularExpression)
        }
        var diffs: [String] = []
        BrokerRecordTests.diff("route", BrokerRecordTests.normal(oldText), BrokerRecordTests.normal(new), &diffs)
        // The stablecoin dominance's last point is worked out from the live market caps when asked (time and value).
        diffs.removeAll { $0.hasPrefix("route.quotes.USDT.D.") }
        diffs.removeAll { (d: String) -> Bool in
            guard d.hasPrefix("route.bars USDT.D ") || d.hasPrefix("route.tokyo USDT.D ") else { return false }
            let key = String(d.dropFirst("route.".count).prefix { $0 != "[" })
            let n = (new[key] as? [Any])?.count ?? 0
            return d.contains("[\(n - 1)]")
        }
        XCTAssertEqual(diffs.count, 0, diffs.prefix(20).joined(separator: "\n"))
        // The portfolios built (both runs: the diff is empty), the bad one failed with its holding named.
        for k in ["bars PF:TESTMIX D", "bars PFGEO:TESTMIX 1h", "bars PF:TESTGBP W", "result TESTMIX", "result TESTGBP"] {
            XCTAssertFalse(new[k] is String, "\(k): \(new[k] ?? "nil")")
        }
        XCTAssertTrue((new["bars PF:TESTBAD D"] as? String)?.contains("ZZZZQQX in TESTBAD") == true, "\(new["bars PF:TESTBAD D"] ?? "nil")")
        XCTAssertEqual(new["bars PF:NOSUCH D"] as? String, "error: No portfolio called NOSUCH")
        XCTAssertNotNil((new["quotes"] as? [String: Any])?["PF:TESTMIX"], "the portfolio's quote")
        let bars = old.filter { $0.key.hasPrefix("bars") && !($0.value is String) }.count
        XCTAssertGreaterThan(bars, 50, "most series loaded")
    }

    func testWTIFixShortInput() async {
        let one = [Bar(time: Date(timeIntervalSince1970: 1587355200), open: 18, high: 18, low: -40, close: -37.63, volume: 1)]
        let out = await WTIRoll.fix(one)
        XCTAssertEqual(out.map(\.close), [-37.63])
        XCTAssertTrue(WTIRoll.applies("CL=F"))
        XCTAssertFalse(WTIRoll.applies("CL1!") && WTIRoll.applies("AAPL"))
    }

    func testLiveWTIFix() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CHARTIZER_LIVE"] == "1", "CHARTIZER_LIVE=1")
        let t0 = Date(timeIntervalSince1970: 1587268800), t1 = Date(timeIntervalSince1970: 1587355200)   // Apr 19 and 20, 2020
        let b = [Bar(time: t0, open: 18, high: 18.5, low: 17, close: 18.27, volume: 1), Bar(time: t1, open: 17.7, high: 17.9, low: -40.3, close: -37.63, volume: 1)]
        let out = await WTIRoll.fix(b)
        XCTAssertGreaterThan(out[1].close, 0)
        XCTAssertEqual(out[1].open, 18.27)
    }
}
