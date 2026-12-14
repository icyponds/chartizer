import XCTest
@testable import Chartizer

final class ElapsedTests: XCTestCase {
    func testDaysOnDailyCharts() {
        XCTAssertEqual(Elapsed.format(92 * 86400 + 3600, intraday: false), "92d")
    }
    func testTwoLargestUnitsIntraday() {
        XCTAssertEqual(Elapsed.format(3 * 86400 + 4 * 3600 + 15 * 60, intraday: true), "3d 4h")
        XCTAssertEqual(Elapsed.format(4 * 3600 + 15 * 60, intraday: true), "4h 15m")
        XCTAssertEqual(Elapsed.format(45 * 60, intraday: true), "45m")
        XCTAssertEqual(Elapsed.format(-2 * 86400, intraday: true), "2d")
    }
}
