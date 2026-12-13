import XCTest
@testable import Chartizer

final class FXDailyTests: XCTestCase {
    /// Yahoo's daily FX close is the day's open; each day should close where the next opens, the last at the live price.
    func testClosesComeFromNextOpen() {
        let d0 = Date(timeIntervalSince1970: 1_796_000_000)
        let bars = [
            Bar(time: d0, open: 1.0890, high: 1.0891, low: 1.0782, close: 1.0892, volume: 0),
            Bar(time: d0.addingTimeInterval(86400), open: 1.0767, high: 1.0848, low: 1.0765, close: 1.0762, volume: 0),
        ]
        let fixed = YahooProvider.fixFXDailyCloses(bars, last: 1.0791)
        XCTAssertEqual(fixed[0].close, 1.0767, accuracy: 1e-9)
        XCTAssertEqual(fixed[1].close, 1.0791, accuracy: 1e-9)
        XCTAssertEqual(fixed[0].low, 1.0767, accuracy: 1e-9)
        XCTAssertEqual(fixed[1].high, 1.0848, accuracy: 1e-9)
    }
}

final class InstrumentAliasTests: XCTestCase {
    func testAliasesAreWhatTheyChart() {
        XCTAssertEqual(Instrument.parse("GOLD")?.assetClass, .future)
        XCTAssertEqual(Instrument.parse("GOLD")?.root, "GC")
        XCTAssertEqual(Instrument.parse("USOIL")?.root, "CL")
        XCTAssertEqual(Instrument.parse("CRYPTOCAP:TOTAL")?.assetClass, .index)
        XCTAssertEqual(Instrument.parse("AAPL")?.assetClass, .equity)
        XCTAssertEqual(Instrument.parse("SPX")?.assetClass, .index)
    }
}
