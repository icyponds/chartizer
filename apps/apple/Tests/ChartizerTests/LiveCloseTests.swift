import XCTest
@testable import Chartizer

/// Store.patchLastBar's price comes from the core (symbols.rs `live_close`): the after-hours price only on an
/// after-hours intraday bar.
final class LiveCloseTests: XCTestCase {
    func testAfterHoursBarTakesTheExtendedPrice() {
        // Monday 2026-12-14, New York UTC-5: 16:00 is 21:00 UTC, 15:30 is 20:30 UTC.
        let post = Date(timeIntervalSince1970: 1_797_206_400 + 21 * 3600)
        let regular = Date(timeIntervalSince1970: 1_797_206_400 + 20.5 * 3600)
        let q = Quote(price: 332.67, previousClose: 338.65, ext: 333.21, extLabel: "post")
        XCTAssertEqual(RustCore.liveClose(barTime: post, intraday: true, quote: q), 333.21)
        XCTAssertEqual(RustCore.liveClose(barTime: regular, intraday: true, quote: q), 332.67)
        XCTAssertEqual(RustCore.liveClose(barTime: post, intraday: false, quote: q), 332.67)
        XCTAssertEqual(RustCore.liveClose(barTime: post, intraday: true, quote: Quote(price: 332.67, previousClose: 338.65)), 332.67)
    }
}
