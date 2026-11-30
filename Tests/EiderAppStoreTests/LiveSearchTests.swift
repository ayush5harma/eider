import EiderAppStore
import Foundation
import XCTest

/// The public iTunes Search API only; never signs in. Runs with EIDER_APPSTORE_LIVE=1.
final class LiveSearchTests: XCTestCase {
    private func liveClient() throws -> AppStoreClient {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["EIDER_APPSTORE_LIVE"] == "1",
                          "set EIDER_APPSTORE_LIVE=1 to query the real App Store search")
        return AppStoreClient(guid: AppStoreDeviceGUID.random())
    }

    func testLiveSearchFindsAFreeApp() async throws {
        let apps = try await liveClient().search("Signal Private Messenger", countryCode: "US", limit: 5)
        let signal = try XCTUnwrap(apps.first { $0.bundleID == "org.whispersystems.signal" })
        XCTAssertTrue(signal.isFree)
        XCTAssertNotNil(signal.version)
        XCTAssertNotNil(signal.artworkURL)
    }

    func testLiveLookupByBundleID() async throws {
        let client = try liveClient()
        let app = try await client.lookup(bundleID: "org.whispersystems.signal", countryCode: "IN")
        XCTAssertEqual(app?.id, 874_139_669)
        let missing = try await client.lookup(bundleID: "org.eider.does-not-exist-\(UUID().uuidString)", countryCode: "US")
        XCTAssertNil(missing)
    }
}
