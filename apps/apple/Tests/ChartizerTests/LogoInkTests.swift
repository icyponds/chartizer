import XCTest
import SwiftUI
@testable import Chartizer

/// Validation 2026-12-16: QQQ's logo (white marks on transparency) was a blank white circle on light themes. The disc
/// behind a logo follows its ink (the rule Android's LogoInk.kt and Windows' LogoInk.cs share).
final class LogoInkTests: XCTestCase {
    /// 24 × 24 premultiplied RGBA: `ink` pixels of (v, v, v) opaque, the rest transparent.
    private func logo(_ v: UInt8, ink: Int) -> [UInt8] {
        (0..<576).flatMap { (i: Int) -> [UInt8] in i < ink ? [v, v, v, 255] : [0, 0, 0, 0] }
    }

    func testClassify() {
        XCTAssertEqual(LogoInk.classify(rgba: logo(255, ink: 244)), .light, "QQQ: white marks, 332 of 576 transparent")
        XCTAssertEqual(LogoInk.classify(rgba: logo(10, ink: 300)), .dark)
        XCTAssertEqual(LogoInk.classify(rgba: logo(150, ink: 300)), .mixed)
        XCTAssertEqual(LogoInk.classify(rgba: logo(255, ink: 576)), .opaque, "its own background")
        XCTAssertEqual(LogoInk.classify(rgba: logo(0, ink: 0)), .mixed, "nothing drawn")
    }

    func testDisc() {
        let darkGrey = Color(red: 66 / 255, green: 66 / 255, blue: 66 / 255)
        XCTAssertEqual(LogoInk.disc(dark: false, ink: .light), darkGrey)
        for i in [LogoInk.dark, .mixed, .opaque] { XCTAssertEqual(LogoInk.disc(dark: false, ink: i), .white) }
        XCTAssertEqual(LogoInk.disc(dark: true, ink: .dark), Color.white.opacity(0.85))
        XCTAssertEqual(LogoInk.disc(dark: true, ink: .light), Color.white.opacity(0.08))
    }
}
