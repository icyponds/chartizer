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
}
