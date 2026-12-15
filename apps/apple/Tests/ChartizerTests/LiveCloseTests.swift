import XCTest
@testable import Chartizer

/// Store.patchLastBar's price comes from the core (symbols.rs `live_close`): the extended-hours price only on the
/// intraday bar its trade falls in, decided from the quote's own trade times.
final class LiveCloseTests: XCTestCase {
    func testAfterHoursBarTakesTheExtendedPrice() {
        // Monday 2026-12-14, New York UTC-5: 16:00 is 21:00 UTC, 15:30 is 20:30 UTC (test data only).
        let day = 1_797_206_400.0
        let post = Date(timeIntervalSince1970: day + 21 * 3600)
        let regular = Date(timeIntervalSince1970: day + 20.5 * 3600)
        let q = Quote(price: 332.67, previousClose: 338.65, ext: 333.21, extLabel: "post",
                      time: day + 20.5 * 3600 + 1799, extTime: day + 21 * 3600 + 300)
        XCTAssertEqual(RustCore.liveClose(barTime: post, barMinutes: 15, quote: q), 333.21)
        XCTAssertEqual(RustCore.liveClose(barTime: regular, barMinutes: 30, quote: q), 332.67)
        XCTAssertEqual(RustCore.liveClose(barTime: post, barMinutes: nil, quote: q), 332.67)
        XCTAssertEqual(RustCore.liveClose(barTime: post, barMinutes: 15, quote: Quote(price: 332.67, previousClose: 338.65)), 332.67)
    }
}
