import XCTest
@testable import Chartizer

/// The Mac's MCP tool list (AppCommands.all: names, descriptions, input schemas, mutates) is the reference every
/// platform serves: core/chartizer-ffi/tests/fixtures/swift-tools.json holds it, and the Rust core's control tests
/// compare its registry with it. `RECORD_SWIFT_TOOLS=1 swift test --filter ControlToolsTests` rewrites the file;
/// otherwise this test fails when the Swift list moved away from the recorded one (re-record, then port the change).
@MainActor final class ControlToolsTests: XCTestCase {
    static var fixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("core/chartizer-ffi/tests/fixtures/swift-tools.json")
    }

    func testToolListMatchesFixture() throws {
        let tools = AppCommands.all.sorted { $0.name < $1.name }
            .map { ["name": $0.name, "description": $0.summary, "inputSchema": $0.schema, "mutates": $0.mutates] as [String: Any] }
        let data = try JSONSerialization.data(withJSONObject: tools, options: [.prettyPrinted, .sortedKeys])
        if ProcessInfo.processInfo.environment["RECORD_SWIFT_TOOLS"] != nil {
            try (data + Data("\n".utf8)).write(to: Self.fixture)
            return
        }
        let recorded = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixture)) as! [[String: Any]]
        let now = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        XCTAssertEqual(recorded.count, now.count)
        for (a, b) in zip(recorded, now) { XCTAssertEqual(a as NSDictionary, b as NSDictionary, "\(b["name"] ?? "")") }
    }
}
