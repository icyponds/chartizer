import XCTest
@testable import Chartizer

/// Settings panels bind to an indicator by id: after it is removed (or another moves into its place) a late read or
/// write from a field that ends editing must neither crash nor touch a different indicator.
final class StudyRemovalTests: XCTestCase {
    func testBindingByIdAfterRemoval() {
        var studies = [Study(.vwap), Study(.bb)]
        let gone = studies[0].id, other = studies[1]
        studies.removeAll { $0.id == gone }
        _ = studies[id: gone]                       // a late read: no crash
        var st = studies[id: gone]; st.params = [99]
        studies[id: gone] = st                      // a late write: ignored
        XCTAssertEqual(studies, [other])
    }

    func testWriteByIdReachesTheRightStudy() {
        var studies = [Study(.vwap), Study(.bb)]
        let id = studies[1].id
        var st = studies[id: id]; st.colorHex = "#123456"; studies[id: id] = st
        XCTAssertEqual(studies[1].colorHex, "#123456")
        XCTAssertNotEqual(studies[0].colorHex, "#123456")
    }
}
