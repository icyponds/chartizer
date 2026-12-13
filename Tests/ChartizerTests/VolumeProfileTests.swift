import XCTest
@testable import Chartizer

final class VolumeProfileTests: XCTestCase {
    private func bar(_ t: Double, _ lo: Double, _ hi: Double, _ v: Double, up: Bool = true) -> Bar {
        Bar(time: Date(timeIntervalSince1970: t), open: up ? lo : hi, high: hi, low: lo, close: up ? hi : lo, volume: v)
    }

    func testPOCAndValueArea() throws {
        // Most volume between 10 and 11.
        let bars = [bar(0, 10, 11, 1000), bar(60, 9, 12, 300, up: false), bar(120, 10, 11, 800)]
        let p = try XCTUnwrap(VolumeProfile.build(ArraySlice(bars), rows: 6, valueArea: 70))
        XCTAssertEqual(p.lo, 9); XCTAssertEqual(p.step, 0.5)
        XCTAssertTrue((10...11).contains(p.pocPrice))
        XCTAssertEqual(p.total, 2100, accuracy: 0.001)
        XCTAssertLessThanOrEqual(p.val, 10); XCTAssertGreaterThanOrEqual(p.vah, 11)
        XCTAssertEqual(p.rows.reduce(0) { $0 + $1.down }, 300, accuracy: 0.001)
    }

    func testFixedPeriodsSplitByDay() {
        // Hourly bars over two New York days give two daily profiles.
        let start = 1_765_890_000.0   // a weekday, 13:00 UTC
        let bars: [Bar] = (0..<30).map { (i: Int) -> Bar in
            let lo: Double = 100 + Double(i % 5)
            return bar(start + Double(i) * 3600, lo, lo + 1, 10)
        }
        let ps = VolumeProfile.fixed(chart: bars, fine: nil, chartInterval: .h1, period: .d1, rows: 10, valueArea: 70, utc: false)
        XCTAssertEqual(ps.count, 2)
        let total: Double = ps.map { (p: VPProfile) -> Double in p.total }.reduce(0, +)
        XCTAssertEqual(total, 300, accuracy: 0.001)
    }

    func testPeriodShorterThanChartIsPerBar() {
        let bars = (0..<5).map { bar(1_765_890_000 + Double($0) * 86400, 10, 12, 5) }
        let ps = VolumeProfile.fixed(chart: bars, fine: nil, chartInterval: .d1, period: .h1, rows: 4, valueArea: 70, utc: false)
        XCTAssertEqual(ps.count, 0)   // no finer bars: nothing to split a daily bar with
        XCTAssertEqual(VolumeProfile.source(period: .h1, chart: .d1), .m15)
    }

    func testOptionsSavedBeforeExtrasStillLoad() throws {
        let old = #"{"left":false,"split":true,"poc":true,"valueArea":true,"extendPOC":false,"outline":false,"labels":true}"#
        let o = try JSONDecoder().decode(VPOptions.self, from: Data(old.utf8))
        XCTAssertFalse(o.showsPriorLevels); XCTAssertFalse(o.extendsVA)
        let p = try XCTUnwrap(VolumeProfile.build(ArraySlice([bar(0, 10, 14, 5), bar(60, 9, 12, 5)]), rows: 10, valueArea: 70))
        XCTAssertEqual(p.high, 14, accuracy: 1e-9); XCTAssertEqual(p.low, 9)
        XCTAssertEqual(VolumeProfile.levelName(.d1), "D"); XCTAssertEqual(VolumeProfile.levelName(.mo3), "Q")
    }
}
