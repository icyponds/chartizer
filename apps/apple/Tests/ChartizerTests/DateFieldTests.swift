import XCTest
@testable import Chartizer

/// Typed dates: locale forms, ISO and written forms; junk is rejected.
final class DateFieldTests: XCTestCase {
    func ymd(_ d: Date?) -> String? {
        guard let d else { return nil }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func testFormsUS() {
        let us = Locale(identifier: "en_US")
        for s in ["1/15/2024", "2024-01-15", "Jan 15 2024", "Jan 15, 2024", "15 Jan 2024", "15 Jan 24", "January 15, 2024", "20240115"] {
            XCTAssertEqual(ymd(DateField.parse(s, locale: us)), "2024-01-15", s)
        }
    }

    func testLocaleGerman() {
        XCTAssertEqual(ymd(DateField.parse("15.01.24", locale: Locale(identifier: "de_DE"))), "2024-01-15")
    }

    func testRejects() {
        for s in ["", "hello", "13/45/2024", "2024-13-01"] { XCTAssertNil(DateField.parse(s, locale: Locale(identifier: "en_US")), s) }
    }

    func testTime() {
        let d = DateField.parse("2024-01-15 09:30", time: true, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(d.map { Calendar.current.component(.hour, from: $0) }, 9)
    }
}
