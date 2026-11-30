import EiderAppStore
import XCTest

final class AppStoreContractTests: XCTestCase {
    func testAnAppWithoutAPriceCountsAsFree() {
        XCTAssertTrue(AppStoreApp(id: 1, bundleID: "a.b", name: "A").isFree)
        XCTAssertFalse(AppStoreApp(id: 1, bundleID: "a.b", name: "A", price: 0.99).isFree)
    }
}
