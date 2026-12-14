import XCTest
@testable import Chartizer

final class VWAPTests: XCTestCase {
    private func bar(_ t: Double, _ p: Double, _ v: Double) -> Bar {
        Bar(time: Date(timeIntervalSince1970: t), open: p, high: p, low: p, close: p, volume: v)
    }

    func testVolumeWeightedMeanAndDeviation() {
        // Prices 10 (volume 1) and 20 (volume 3): VWAP 17.5, variance (100 + 1200) / 4 − 17.5² = 18.75.
        var st = Study(.vwap); st.vw?.bands = [true, false, false]
        let out = RustCore.visibleVWAP(st, [bar(0, 10, 1), bar(60, 20, 3)], from: 0, utc: true)!
        XCTAssertEqual(out.lines[0].values[1], 17.5, accuracy: 1e-9)
        XCTAssertEqual(out.lines[1].values[1] - 17.5, 18.75.squareRoot(), accuracy: 1e-9)
    }

    func testSessionAnchorStartsAgainEachDay() {
        // Hourly bars across two UTC days: the first bar of day two is a gap, then it starts again from its price.
        let day = 1_765_843_200.0   // 00:00 UTC
        let bars = (0..<30).map { bar(day + Double($0) * 3600, $0 < 24 ? 10 : 50, 1) }
        var st = Study(.vwap); st.vw?.anchor = "D"
        let r = st.compute(bars, intraday: true, utcSessions: true).lines[0].values
        XCTAssertEqual(r[23], 10, accuracy: 1e-9)
        XCTAssertTrue(r[24].isNaN)
        XCTAssertEqual(r[25], 50, accuracy: 1e-9)
    }

    func testDateAnchorAndBands() {
        let bars = (0..<10).map { bar(Double($0) * 86400, Double(10 + $0), 1) }
        var st = Study(.vwap); st.vw?.anchor = "t:432000"; st.vw?.bands = [true, true, true]
        let out = st.compute(bars, intraday: false, utcSessions: true)
        let r = out.lines[0].values, sd = out.lines[1].values[9] - r[9]
        XCTAssertTrue(r[4].isNaN)
        XCTAssertEqual(r[5], 15, accuracy: 1e-9)
        XCTAssertEqual(r[9], 17, accuracy: 1e-9)
        XCTAssertEqual(out.lines.count, 7)
        XCTAssertEqual(out.lines[5].values[9], 17 + 3 * sd, accuracy: 1e-9)
        XCTAssertEqual(VWAPAnchor("t:432000", intraday: false), .date(Date(timeIntervalSince1970: 432000)))
        XCTAssertEqual(VWAPAnchor(nil, intraday: true), .period(.d1))
        XCTAssertEqual(VWAPAnchor(nil, intraday: false), .period(.mo12))
    }
}
