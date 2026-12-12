import XCTest
@testable import Chartizer

final class VWAPTests: XCTestCase {
    private func bar(_ t: Double, _ p: Double, _ v: Double) -> Bar {
        Bar(time: Date(timeIntervalSince1970: t), open: p, high: p, low: p, close: p, volume: v)
    }

    func testVolumeWeightedMeanAndDeviation() {
        // Prices 10 (volume 1) and 20 (volume 3): VWAP 17.5, variance (100 + 1200) / 4 − 17.5² = 18.75.
        let r = VWAPCalc.run([bar(0, 10, 1), bar(60, 20, 3)])
        XCTAssertEqual(r.vwap[1], 17.5, accuracy: 1e-9)
        XCTAssertEqual(r.sd[1], 18.75.squareRoot(), accuracy: 1e-9)
    }

    func testSessionAnchorStartsAgainEachDay() {
        // Hourly bars across two UTC days: the first bar of day two is a gap, then it starts again from its price.
        let day = 1_765_843_200.0   // 00:00 UTC
        let bars = (0..<30).map { bar(day + Double($0) * 3600, $0 < 24 ? 10 : 50, 1) }
        let r = VWAPCalc.compute(bars, anchor: .period(.d1), utc: true)
        XCTAssertEqual(r.vwap[23], 10, accuracy: 1e-9)
        XCTAssertTrue(r.vwap[24].isNaN)
        XCTAssertEqual(r.vwap[25], 50, accuracy: 1e-9)
    }

    func testDateAnchorAndBands() {
        let bars = (0..<10).map { bar(Double($0) * 86400, Double(10 + $0), 1) }
        let r = VWAPCalc.compute(bars, anchor: .date(Date(timeIntervalSince1970: 5 * 86400)), utc: true)
        XCTAssertTrue(r.vwap[4].isNaN)
        XCTAssertEqual(r.vwap[5], 15, accuracy: 1e-9)
        XCTAssertEqual(r.vwap[9], 17, accuracy: 1e-9)
        var st = Study(.vwap); st.vw?.bands = [true, true, true]
        let out = VWAPCalc.output(r, study: st)
        XCTAssertEqual(out.lines.count, 7)
        XCTAssertEqual(out.lines[5].values[9], 17 + 3 * r.sd[9], accuracy: 1e-9)
        XCTAssertEqual(VWAPAnchor("t:432000", intraday: false), .date(Date(timeIntervalSince1970: 432000)))
        XCTAssertEqual(VWAPAnchor(nil, intraday: true), .period(.d1))
        XCTAssertEqual(VWAPAnchor(nil, intraday: false), .period(.mo12))
    }
}
