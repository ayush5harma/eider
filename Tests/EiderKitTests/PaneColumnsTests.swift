import EiderCore
import XCTest

final class PaneColumnsTests: XCTestCase {
    private func count(_ width: Double, items: Int = 100) -> Int {
        PaneColumns.count(width: width, minimum: 340, spacing: 12, items: items)
    }

    func testAddsColumnsAsThePaneWidens() {
        // An 11-inch iPad: portrait, landscape beside the sidebar, landscape without it.
        XCTAssertEqual(count(794), 2)
        XCTAssertEqual(count(1088), 3)
        XCTAssertEqual(count(1456), 4)
    }

    func testNeverMoreColumnsThanItems() {
        // One card takes the whole width rather than a third of it.
        XCTAssertEqual(count(1088, items: 1), 1)
        XCTAssertEqual(count(1088, items: 2), 2)
    }

    func testAlwaysAtLeastOneColumn() {
        XCTAssertEqual(count(200), 1)
        XCTAssertEqual(count(0), 1)
        XCTAssertEqual(count(1088, items: 0), 1)
    }
}
