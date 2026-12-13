import XCTest
@testable import Chartizer

/// Magnet mode: the point a drawing gets is the snapped high/low/open/close that was previewed, wherever the click
/// event reports the pointer, and the bar under the pointer is the nearest one (bars are centred on their index).
final class MagnetTests: XCTestCase {
    // A plot where index i is centred at x = 100 + 10 i and price p is drawn at y = 500 - p.
    private func fIndex(_ x: CGFloat) -> Double { Double((x - 100) / 10) }
    private func y(_ p: Double) -> CGFloat { CGFloat(500 - p) }
    private let bars: [Bar] = (0..<5).map { (i: Int) -> Bar in
        let d = Double(i)
        let t = Date(timeIntervalSince1970: d * 86400)
        return Bar(time: t, open: 100 + d, high: 120 + d, low: 90 + d, close: 110 + d, volume: 0)
    }

    /// The point placed for a pointer position, with magnet mode on.
    private func snapped(_ p: CGPoint) -> (Int, Double) {
        let i = Magnet.barIndex(fIndex: fIndex(p.x), count: bars.count)
        return (i, Magnet.snapPrice(bars[i], pointerY: p.y, y: y))
    }

    func testLeftHalfOfACandleSnapsToThatCandle() {
        // x = 126 is bar 3's slot (centre 130, slot 125–135), left of its centre.
        XCTAssertEqual(Magnet.barIndex(fIndex: fIndex(126), count: bars.count), 3)
        XCTAssertEqual(Magnet.barIndex(fIndex: fIndex(134), count: bars.count), 3)
        XCTAssertEqual(Magnet.barIndex(fIndex: fIndex(-50), count: bars.count), 0)
        XCTAssertEqual(Magnet.barIndex(fIndex: fIndex(900), count: bars.count), 4)
    }

    func testSnapsToNearestOHLC() {
        // Bar 2: high 122 (y 378), close 112 (y 388), open 102 (y 398), low 92 (y 408).
        XCTAssertEqual(Magnet.snapPrice(bars[2], pointerY: 380, y: y), 122)
        XCTAssertEqual(Magnet.snapPrice(bars[2], pointerY: 390, y: y), 112)
        XCTAssertEqual(Magnet.snapPrice(bars[2], pointerY: 450, y: y), 92)
    }

    /// Down, drag with ⌘ held, up: the committed point equals the snapped point the preview showed, even when the
    /// click reports a spot a few points away (or the next bar's slot).
    func testCommittedPointEqualsPreviewedSnap() {
        let hover = CGPoint(x: 133.5, y: 381)          // last preview position, in bar 3's slot
        let preview = snapped(hover)
        XCTAssertEqual(preview.0, 3); XCTAssertEqual(preview.1, 123)
        let release = CGPoint(x: 136, y: 384)          // the up event lands in bar 4's slot
        let committed = snapped(Magnet.clickLocation(release, hover: hover))
        XCTAssertEqual(committed.0, preview.0)
        XCTAssertEqual(committed.1, preview.1)
        // A click far from the last hover position is taken where it is.
        XCTAssertEqual(Magnet.clickLocation(CGPoint(x: 300, y: 300), hover: hover), CGPoint(x: 300, y: 300))
    }

    @MainActor func testCommandFlipsMagnetMode() {
        let m = MagnetState.shared
        let saved = m.mode
        defer { m.mode = saved; m.held = false }
        m.mode = false; m.held = false; XCTAssertFalse(m.active)
        m.held = true; XCTAssertTrue(m.active)
        m.mode = true; XCTAssertFalse(m.active)        // with magnet mode on, ⌘ places freely
        m.held = false; XCTAssertTrue(m.active)
    }
}
