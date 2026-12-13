import XCTest
@testable import Chartizer

/// The Client Portal Gateway adapter against documented responses (not yet run against a live account).
final class IBKRTests: XCTestCase {
    func testSnapshotParsesPrefixedValues() {
        let o: [[String: Any]] = [["conid": 265598, "31": "C189.50", "7741": "187.25"], ["conid": "8314", "31": "4,512.10"],
                                  ["conid": 999]]   // no values yet (first call only subscribes)
        let q = IBKRClient.parseSnapshot(o, ["265598": "AAPL", "8314": "IBM", "999": "X"])
        XCTAssertEqual(q["AAPL"]?.price, 189.5)
        XCTAssertEqual(q["AAPL"]?.previousClose, 187.25)
        XCTAssertEqual(q["IBM"]?.price, 4512.1)
        XCTAssertNil(q["X"])
    }

    func testHistory() {
        let o: [String: Any] = ["data": [["t": 1_700_000_060_000, "o": 2, "h": 3, "l": 1, "c": 2.5, "v": 10],
                                         ["t": 1_700_000_000_000, "o": 1, "h": 2, "l": 0.5, "c": 1.5, "v": 5]]]
        let b = IBKRClient.parseHistory(o)
        XCTAssertEqual(b.count, 2)
        XCTAssertEqual(b[0].time, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(b[1].close, 2.5)
    }

    func testPickConidPrefersUSListing() {
        let hits: [[String: Any]] = [["conid": "123", "description": "LSE"], ["conid": 265598, "description": "NASDAQ"]]
        XCTAssertEqual(IBKRClient.pickConid(hits, secType: "STK"), "265598")
        XCTAssertNil(IBKRClient.pickConid([[String: Any]](), secType: "STK"))
    }

    func testHistoryRequestsStayUnderTheCap() {
        XCTAssertEqual(IBKRClient.historyRequest(.m5).bar, "5min")
        XCTAssertEqual(IBKRClient.historyRequest(.h2).bar, "1h")
        XCTAssertEqual(IBKRClient.historyRequest(.d1).bar, "1d")
        XCTAssertEqual(IBKRClient.historyRequest(.mo1).bar, "1w")
    }

    func testOnlyUSStocksGoToIBKR() {
        XCTAssertEqual(BrokerHub.brokerSymbol("AAPL", .ibkr), "AAPL")
        XCTAssertNil(BrokerHub.brokerSymbol("COINBASE:BTCUSD", .ibkr))
    }
}
