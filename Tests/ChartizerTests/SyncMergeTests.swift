import XCTest
@testable import Chartizer

final class SyncMergeTests: XCTestCase {
    @MainActor func testFirstSyncKeepsOneCopyOfEqualUnnamedItems() throws {
        let local = #"{"movingAverages":[{"id":"A","kind":"EMA","length":20},{"id":"B","kind":"SMA","length":50}]}"#
        let remote = #"{"movingAverages":[{"id":"X","kind":"EMA","length":20},{"id":"Y","kind":"SMA","length":50},{"id":"Z","kind":"HMA","length":9}]}"#
        let out = try CloudSync.mergeJSON(base: nil, local: Data(local.utf8), remote: Data(remote.utf8), localNewer: true)
        let d = try JSONSerialization.jsonObject(with: out) as! [String: Any]
        let mas = d["movingAverages"] as! [[String: Any]]
        XCTAssertEqual(mas.count, 3)
        XCTAssertEqual(Set(mas.compactMap { $0["id"] as? String }), ["X", "Y", "Z"])
    }

    @MainActor func testDuplicateAveragesAreDropped() {
        let a = MovingAverage(kind: .ema, length: 20, colorHex: "#111")
        let b = MovingAverage(kind: .ema, length: 20, colorHex: "#111")
        let c = MovingAverage(kind: .sma, length: 20, colorHex: "#111")
        XCTAssertEqual(Store.dedupedAverages([a, b, c]).map(\.id), [a.id, c.id])
    }
}
