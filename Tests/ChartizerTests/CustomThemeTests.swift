import XCTest
@testable import Chartizer

final class CustomThemeTests: XCTestCase {
    func testApplyColorsByKey() {
        var t = ChartTheme.paper
        let unknown = CustomTheme.apply(["background": "#123", "ma3": "abcdef", "series15": "#00FF00", "nope": "#000000", "text": "red"], to: &t)
        XCTAssertEqual(t.background, "#112233")
        XCTAssertEqual(t.movingAverages[2], "#ABCDEF")
        XCTAssertEqual(t.series[14], "#00FF00")
        XCTAssertEqual(Set(unknown), ["nope", "text"])
    }

    func testVariantIdsFollowTheFamily() {
        var c = CustomTheme(id: "custom-abc", name: "Forest", light: .paper, dark: ChartTheme.named("midnight")!)
        c.normalize()
        XCTAssertEqual(c.light.id, "custom-abc-light")
        XCTAssertEqual(c.dark.id, "custom-abc-dark")
        XCTAssertEqual(c.dark.family, "custom-abc")
        XCTAssertTrue(c.dark.dark)
        XCTAssertFalse(c.light.dark)
    }

    func testColorsRoundTrip() {
        let d = CustomTheme.colors(of: ChartTheme.named("midnight")!)
        var t = ChartTheme.paper
        _ = CustomTheme.apply(d, to: &t)
        XCTAssertEqual(CustomTheme.colors(of: t), d)
    }
}
