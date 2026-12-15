import XCTest
@testable import Chartizer

/// A symbol switch paints once (FirstPaint): extras back in time go into the paint, late ones don't hold it, and the
/// room for the next earnings date is the core's rule.
@MainActor
final class FirstPaintTests: XCTestCase {
    func testExtrasBackInTimeJoinThePaint() async {
        let t = Task<Int?, Never> { 7 }
        let v = await FirstPaint.value(of: t, by: .now + .milliseconds(300))
        XCTAssertEqual(v, 7)
    }

    func testLateExtrasDontHoldThePaint() async {
        let t = Task<Int?, Never> { try? await Task.sleep(for: .seconds(2)); return 7 }
        let start = ContinuousClock.now
        let v = await FirstPaint.value(of: t, by: .now + .milliseconds(100))
        XCTAssertNil(v)
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(1000))
        t.cancel()
    }

    func testEarningsRoomIsTheCoreRule() {
        XCTAssertEqual(ChartViewport.earningsRoom(home: -6, ahead: 20, count: 150), -23)
        XCTAssertEqual(ChartViewport.earningsRoom(home: -6, ahead: 2, count: 150), -6)
        XCTAssertEqual(ChartViewport.earningsRoom(home: -6, ahead: 60, count: 150), -6)
        XCTAssertEqual(ChartViewport.earningsRoom(home: -6, ahead: -1, count: 150), -6)
    }
}
