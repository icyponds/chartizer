import XCTest
@testable import Chartizer

/// Chartizer symbols parse into instruments by rules, and every source's translator round-trips them.
final class InstrumentTests: XCTestCase {
    private let matrix = ["AAPL", "BRK.B", "TSX:SHOP", "LSE:VOD", "HKEX:700", "SPX", "EURUSD", "ESZ6", "ES1!", "CL2!", "ZCH7",
                          "MESU6", "6EM7", "AAPL261218C00200000", "SPY270115P00450500", "COINBASE:BTCUSD", "BINANCE:BTCUSDT.P",
                          "HYPERLIQUID:HYPEUSD.P", "FRED:SOFR", "US10Y"]

    func testParse() {
        let es = Instrument.parse("ESZ6")!
        XCTAssertEqual(es.assetClass, .future); XCTAssertEqual(es.root, "ES"); XCTAssertEqual(es.venue, "CME")
        XCTAssertEqual(es.contractMonth, 12); XCTAssertEqual(es.contractYear, 2026)
        XCTAssertEqual(Instrument.parse("MESU6")?.root, "MES")
        XCTAssertEqual(Instrument.parse("CL2!")?.continuous, 2)
        let o = Instrument.parse("AAPL261218C00200000")!
        XCTAssertEqual(o.assetClass, .option); XCTAssertEqual(o.expiry, "2026-12-18"); XCTAssertEqual(o.right, .call); XCTAssertEqual(o.strike, 200)
        let p = Instrument.parse("BINANCE:BTCUSDT.P")!
        XCTAssertEqual(p.assetClass, .crypto); XCTAssertTrue(p.perp); XCTAssertEqual(p.currency, "USDT")
        XCTAssertEqual(Instrument.parse("EURUSD")?.assetClass, .fx)
        XCTAssertEqual(Instrument.parse("SPX")?.assetClass, .index)
        XCTAssertEqual(Instrument.parse("FRED:SOFR")?.assetClass, .econ)
        XCTAssertEqual(Instrument.parse("US10Y")?.assetClass, .rate)
        XCTAssertNil(Instrument.parse("AAPL/MSFT"))
    }

    func testCanonicalSymbolRoundTrips() {
        for s in matrix {
            guard let i = Instrument.parse(s) else { return XCTFail("no parse: \(s)") }
            XCTAssertEqual(Instrument.parse(i.symbol), i, s)
        }
    }

    /// Every translator: instrument → provider symbol → instrument gives the same instrument (where it carries it).
    func testTranslatorsRoundTrip() {
        for t in SymbolTranslators.all where !(t is IBKRTranslator) {
            for s in matrix {
                guard let i = Instrument.parse(s), let ps = t.symbol(for: i) else { continue }
                guard var back = t.instrument(from: ps) else { XCTFail("\(t.provider) can't read \(ps)"); continue }
                // The Nth continuous contract resolves to a dated contract (CL2! → CLG27.NYM): by design.
                if (i.continuous ?? 1) > 1, back.contractMonth != nil { continue }
                // Venues that need no prefix (US listings) and the exchange of a futures root come back filled in or empty.
                var want = i
                if want.venue.map(Instrument.homeVenues.contains) ?? false { want.venue = nil }
                if back.assetClass == .future || back.assetClass == .crypto { back.venue = want.venue }
                if back.assetClass == .crypto, want.assetClass == .crypto, t.provider != "Yahoo" { back.currency = back.currency.map { $0 == "USD" && want.currency != "USD" ? want.currency! : $0 } }
                if t.provider == "Yahoo", want.assetClass == .crypto { continue }   // Yahoo folds USDT into USD
                XCTAssertEqual(back, want, "\(t.provider): \(s) → \(ps)")
            }
        }
    }

    func testProviderFormats() {
        let es = Instrument.parse("ESZ6")!, o = Instrument.parse("AAPL261218C00200000")!
        XCTAssertEqual(RuleTranslator.yahoo.symbol(for: es), "ESZ26.CME")
        XCTAssertEqual(RuleTranslator.schwab.symbol(for: es), "/ESZ26")
        XCTAssertEqual(RuleTranslator.schwab.symbol(for: Instrument.parse("ES1!")!), "/ES")
        XCTAssertEqual(RuleTranslator.tastytrade.symbol(for: es), "/ESZ6")
        XCTAssertEqual(RuleTranslator.schwab.symbol(for: o), "AAPL  261218C00200000")
        XCTAssertEqual(RuleTranslator.tradier.symbol(for: o), "AAPL261218C00200000")
        XCTAssertEqual(RuleTranslator.etrade.symbol(for: o), "AAPL:2026:12:18:CALL:200")
        XCTAssertEqual(RuleTranslator.schwab.symbol(for: Instrument.parse("SPX")!), "$SPX")
        XCTAssertEqual(RuleTranslator.tastytrade.symbol(for: Instrument.parse("BRK.B")!), "BRK/B")
        XCTAssertEqual(RuleTranslator.alpaca.symbol(for: Instrument.parse("COINBASE:BTCUSD")!), "BTC/USD")
        XCTAssertNil(RuleTranslator.tradier.symbol(for: es))
        XCTAssertEqual(RuleTranslator.yahoo.instrument(from: "ESZ26.CME"), es)
        XCTAssertEqual(RuleTranslator.yahoo.instrument(from: "SHOP.TO")?.venue, "TSX")
        XCTAssertTrue(IBKRTranslator().needsLookup(es))
        XCTAssertEqual(IBKRTranslator().searchKey(es)?["month"], "DEC26")
    }

    func testResolverFallsBackAndCaches() async {
        let r = SymbolResolver()
        let es = Instrument.parse("ESZ6")!
        let none = await r.resolve(es, with: RuleTranslator.tradier)
        XCTAssertNil(none)
        let conid = await r.resolve(es, with: IBKRTranslator()) { _, _ in "495512572" }
        XCTAssertEqual(conid, "495512572")
        let cached = await r.resolve(es, with: IBKRTranslator()) { _, _ in "changed" }
        XCTAssertEqual(cached, "495512572")
    }
}
