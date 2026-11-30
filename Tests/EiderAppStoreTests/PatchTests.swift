import Foundation
@testable import EiderAppStore
import XCTest
import ZIPFoundation

final class PatchTests: XCTestCase {
    private let metadata = plist(["itemId": 42, "apple-id": "owner@example.com"])

    func testWithoutAManifestTheSinfGoesBesideTheExecutable() throws {
        let ipa = try temporaryDirectory().appendingPathComponent("info.ipa")
        try makeIPA(at: ipa)
        let result = try IPAPatcher.patch(ipa, metadata: metadata, sinfs: [Data("one".utf8)])

        XCTAssertEqual(result, IPAPatcher.Result(bundleID: "com.example.test", displayVersion: "2.0"))
        XCTAssertEqual(try entryData("Payload/Test.app/SC_Info/Test.sinf", in: ipa), Data("one".utf8))
        XCTAssertEqual(try entryData("iTunesMetadata.plist", in: ipa), metadata)
        XCTAssertNil(try entryData("Payload/Test.app/PlugIns/Widget.appex/SC_Info/Widget.sinf", in: ipa))
    }

    func testAManifestPlacesEachSinfAtItsPath() throws {
        let ipa = try temporaryDirectory().appendingPathComponent("manifest.ipa")
        try makeIPA(at: ipa, sinfPaths: ["SC_Info/Test.sinf", "PlugIns/Widget.appex/SC_Info/Widget.sinf"])
        _ = try IPAPatcher.patch(ipa, metadata: metadata, sinfs: [Data("app".utf8), Data("widget".utf8)])

        XCTAssertEqual(try entryData("Payload/Test.app/SC_Info/Test.sinf", in: ipa), Data("app".utf8))
        XCTAssertEqual(try entryData("Payload/Test.app/PlugIns/Widget.appex/SC_Info/Widget.sinf", in: ipa),
                       Data("widget".utf8))
        XCTAssertNotNil(try entryData("iTunesMetadata.plist", in: ipa))
    }

    func testAManifestAndSinfCountMismatchIsRefused() throws {
        let ipa = try temporaryDirectory().appendingPathComponent("mismatch.ipa")
        try makeIPA(at: ipa, sinfPaths: ["SC_Info/Test.sinf", "SC_Info/Other.sinf"])
        XCTAssertThrowsError(try IPAPatcher.patch(ipa, metadata: metadata, sinfs: [Data("one".utf8)])) {
            XCTAssertEqual($0 as? AppStoreError, .server("Apple sent 1 sinf(s) for a package that expects 2."))
        }
    }

    func testPatchingTwiceLeavesOneEntryEach() throws {
        let ipa = try temporaryDirectory().appendingPathComponent("twice.ipa")
        try makeIPA(at: ipa)
        _ = try IPAPatcher.patch(ipa, metadata: metadata, sinfs: [Data("one".utf8)])
        _ = try IPAPatcher.patch(ipa, metadata: metadata, sinfs: [Data("two".utf8)])

        let paths = try Archive(url: ipa, accessMode: .read).map(\.path)
        XCTAssertEqual(paths.filter { $0 == "Payload/Test.app/SC_Info/Test.sinf" }.count, 1)
        XCTAssertEqual(paths.filter { $0 == "iTunesMetadata.plist" }.count, 1)
        XCTAssertEqual(try entryData("Payload/Test.app/SC_Info/Test.sinf", in: ipa), Data("two".utf8))
    }

    func testAPackageForAnotherPlatformIsRefused() throws {
        let ipa = try temporaryDirectory().appendingPathComponent("tv.ipa")
        try makeIPA(at: ipa, info: ["CFBundleExecutable": "Test", "CFBundleSupportedPlatforms": ["AppleTVOS"]])
        XCTAssertThrowsError(try IPAPatcher.patch(ipa, metadata: metadata, sinfs: [Data("one".utf8)])) {
            XCTAssertEqual($0 as? AppStoreError, .unavailable("This package is not an iPhone or iPad app."))
        }
    }

    func testAManifestCannotPointOutsideTheApp() throws {
        let ipa = try temporaryDirectory().appendingPathComponent("escape.ipa")
        try makeIPA(at: ipa, sinfPaths: ["../../evil.sinf"])
        XCTAssertThrowsError(try IPAPatcher.patch(ipa, metadata: metadata, sinfs: [Data("one".utf8)]))
    }
}

final class SupportTests: XCTestCase {
    func testGUIDsHaveIpatoolsFormat() {
        XCTAssertEqual(AppStoreDeviceGUID.normalized("0a:1b:2c:3d:4e:5f"), "0A1B2C3D4E5F")
        XCTAssertNil(AppStoreDeviceGUID.normalized("0A1B2C3D4E"))
        XCTAssertNil(AppStoreDeviceGUID.normalized("0A1B2C3D4E5G"))
        XCTAssertNil(AppStoreDeviceGUID.normalized("０１２３４５６７８９ＡＢ"))
        XCTAssertEqual(Store.buyHost(pod: "２５"), "buy.itunes.apple.com")
        XCTAssertFalse(Store.isBuyHost("p２５-buy.itunes.apple.com"))
        let random = AppStoreDeviceGUID.random()
        XCTAssertEqual(AppStoreDeviceGUID.normalized(random), random)
        XCTAssertNotEqual(random, AppStoreDeviceGUID.random())
        if let hardware = AppStoreDeviceGUID.hardwareAddress() {
            XCTAssertEqual(AppStoreDeviceGUID.normalized(hardware), hardware)
        }
    }

    func testTheStableGUIDIsSavedWhenThereIsNoHardwareAddress() throws {
        let suite = "EiderAppStoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AppStoreDeviceGUID.stable(defaults: defaults)
        XCTAssertEqual(AppStoreDeviceGUID.stable(defaults: defaults), first)
        if AppStoreDeviceGUID.hardwareAddress() == nil {
            XCTAssertEqual(defaults.string(forKey: "EiderAppStoreGUID"), first)
        } else {
            XCTAssertEqual(first, AppStoreDeviceGUID.hardwareAddress())
        }
    }

    func testCookiesGoBackOnlyWhereTheyBelong() {
        var jar = StoreCookieJar()
        let auth = URL(string: "https://auth.itunes.apple.com/auth/v1/native")!
        jar.store(AppStoreHTTPResponse(statusCode: 200, headers: [
            "Set-Cookie": "mz_at0-1=a; Domain=.apple.com; Path=/; Secure, hostonly=b; Path=/auth",
        ]), from: auth)
        XCTAssertEqual(jar.header(for: URL(string: "https://p25-buy.itunes.apple.com/x")!), "mz_at0-1=a")
        XCTAssertEqual(jar.header(for: auth), "mz_at0-1=a; hostonly=b")
        XCTAssertNil(jar.header(for: URL(string: "http://p25-buy.itunes.apple.com/x")!))
        XCTAssertNil(jar.header(for: URL(string: "https://example.com/")!))

        var ignored = StoreCookieJar()
        ignored.store(AppStoreHTTPResponse(statusCode: 200, headers: ["Set-Cookie": "x=1; Path=/"]),
                      from: URL(string: "https://example.com/")!)
        XCTAssertTrue(ignored.cookies.isEmpty)
    }

    func testContentRangeAndRetryAfterParse() {
        XCTAssertEqual(ContentRange("bytes 0-0/1234"), ContentRange("bytes 0-0/1234"))
        XCTAssertEqual(ContentRange("bytes 10-19/100")?.start, 10)
        XCTAssertEqual(ContentRange("bytes */100")?.total, 100)
        XCTAssertNil(ContentRange("items 0-1/2"))
        XCTAssertEqual(AppStoreClient.retryAfter("7"), .seconds(7))
        XCTAssertNil(AppStoreClient.retryAfter("soon"))
    }

    func testFileNamesStayInTheirDirectory() {
        XCTAssertEqual(AppStoreClient.fileSafe("com.example.app"), "com.example.app")
        XCTAssertEqual(AppStoreClient.fileSafe("../x/y"), "..-x-y")
        XCTAssertEqual(AppStoreClient.fileSafe(".."), "app")
    }
}
