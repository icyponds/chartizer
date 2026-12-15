import XCTest
@testable import Chartizer

/// Save as + rename (the iOS gesture test's steps) through the core's layout edits and the user-file save / read:
/// the built-in Default stays in the menu's list, and the saved file reads back with the renamed layout.
final class LayoutsKeepDefaultTests: XCTestCase {
    func testSaveAsAndRenameKeepDefault() throws {
        var layouts: [ChartLayout] = [], current = ChartLayout.defaultID
        func apply(_ op: [String: Any]) {
            let r = RustCore.call("layoutsApply", ["layouts": RustCore.encoded(layouts)!, "current": current.uuidString, "op": op])!
            layouts = try! JSONDecoder().decode([ChartLayout].self, from: Data((r["layouts"] as! String).utf8))
            current = UUID(uuidString: r["current"] as! String)!
        }
        var swing = ChartLayout.builtInDefault
        swing.id = UUID(); swing.name = "Swing"
        apply(["op": "saveAs", "layout": RustCore.encoded(swing)!])
        XCTAssertEqual(layouts.map(\.name), ["Swing"])
        apply(["op": "rename", "id": current.uuidString, "name": "Swing 2"])
        let menu = [ChartLayout.builtInDefault] + layouts
        XCTAssertEqual(menu.map(\.name), [ChartLayout.builtInDefault.name, "Swing 2"])

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cz-layouts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let u = dir.appendingPathComponent("layouts.json")
        let text = try XCTUnwrap(LayoutFile.text(.init(layouts: layouts, current: current, includeSymbol: false)))
        XCTAssertTrue(UserFile.write(Data(text.utf8), to: u))
        let back = try JSONDecoder().decode(LayoutFile.Contents.self, from: XCTUnwrap(UserFile.read(u)))
        XCTAssertEqual(back.layouts.map(\.name), ["Swing 2"])
        XCTAssertEqual(back.current, current)
        XCTAssertEqual(([ChartLayout.builtInDefault] + back.layouts).first?.id, ChartLayout.defaultID)
    }
}
