import XCTest
@testable import Chartizer

final class DividendTests: XCTestCase {
    private func d(_ s: String, _ v: Double) -> ChartEvent {
        ChartEvent(time: ISO8601DateFormatter().date(from: s + "T00:00:00Z")!, kind: .dividend, value: v, estimate: nil)
    }

    func testQuarterlyFillsGapsAndYearlyMarksYTD() {
        let divs = [d("2025-02-07", 1), d("2025-08-01", 1), d("2025-10-31", 1), d("2026-01-30", 1.5), d("2026-03-01", 10)]
        let q = FinancialsView.dividendGroups(divs, annual: false)
        XCTAssertEqual(q.map(\.label), ["Q1 '25", "Q2 '25", "Q3 '25", "Q4 '25", "Q1 '26"])
        XCTAssertEqual(q.map(\.reported), [1, 0, 1, 1, 11.5])
        let now = ISO8601DateFormatter().date(from: "2026-06-01T00:00:00Z")!
        let y = FinancialsView.dividendGroups(divs, annual: true, now: now)
        XCTAssertEqual(y.map(\.label), ["2025", "2026 YTD"])
        XCTAssertEqual(y.map(\.reported), [3, 11.5])
    }

    func testSpecialsAreFlagged() {
        let divs = (0..<8).map { d("202\(4 + $0 / 4)-0\(1 + ($0 % 4) * 2)-01", 1.3) } + [d("2026-11-24", 30)]
        XCTAssertEqual(FinancialsView.specials(divs).map(\.value), [30])
    }
}
