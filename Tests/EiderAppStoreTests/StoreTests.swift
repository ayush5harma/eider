import Foundation
@testable import EiderAppStore
import XCTest

final class SearchTests: XCTestCase {
    private let searchJSON = """
    {"resultCount": 3, "results": [
      {"kind": "software", "trackId": 6448311069, "bundleId": "com.openai.chat", "trackName": "ChatGPT",
       "sellerName": "OpenAI OpCo, LLC", "version": "1.2026.330", "price": 0.00, "formattedPrice": "Free",
       "artworkUrl512": "https://is1-ssl.mzstatic.com/image/thumb/512x512bb.jpg", "fileSizeBytes": "123456789",
       "minimumOsVersion": "17.0", "releaseNotes": "Fixes.", "description": "The official app."},
      {"kind": "mac-software", "trackId": 1, "bundleId": "com.example.mac", "trackName": "Mac Only"},
      {"kind": "software", "trackId": 284882215, "bundleId": "com.facebook.Facebook", "trackName": "Facebook",
       "price": 4.99, "formattedPrice": "$4.99", "artworkUrl100": "https://is1-ssl.mzstatic.com/image/100x100bb.jpg"}
    ]}
    """

    func testSearchParsesResultsAndEncodesTheTerm() async throws {
        let json = Data(searchJSON.utf8)
        let transport = CannedTransport { _ in AppStoreHTTPResponse(statusCode: 200, body: json) }
        let apps = try await AppStoreClient(transport: transport, guid: testGUID)
            .search("c++ & more", countryCode: "in", limit: 500)

        XCTAssertEqual(apps.map(\.bundleID), ["com.openai.chat", "com.facebook.Facebook"])
        let first = apps[0]
        XCTAssertEqual(first.id, 6_448_311_069)
        XCTAssertEqual(first.name, "ChatGPT")
        XCTAssertEqual(first.sellerName, "OpenAI OpCo, LLC")
        XCTAssertEqual(first.version, "1.2026.330")
        XCTAssertEqual(first.price, 0)
        XCTAssertTrue(first.isFree)
        XCTAssertEqual(first.fileSizeBytes, 123_456_789)
        XCTAssertEqual(first.minimumOSVersion, "17.0")
        XCTAssertEqual(first.summary, "The official app.")
        XCTAssertEqual(first.artworkURL?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/512x512bb.jpg")
        XCTAssertFalse(apps[1].isFree)
        XCTAssertEqual(apps[1].artworkURL?.absoluteString, "https://is1-ssl.mzstatic.com/image/100x100bb.jpg")

        let url = try XCTUnwrap(transport.requests.first?.url.absoluteString)
        XCTAssertEqual(url, "https://itunes.apple.com/search?entity=software%2CiPadSoftware&limit=200&media=software"
            + "&term=c%2B%2B%20%26%20more&country=IN")
    }

    func testLookupFindsOneAppOrNone() async throws {
        let found = Data(#"{"resultCount":1,"results":[{"kind":"software","trackId":42,"bundleId":"com.example.test","trackName":"Test"}]}"#.utf8)
        let none = Data(#"{"resultCount":0,"results":[]}"#.utf8)
        let transport = CannedTransport { request in
            AppStoreHTTPResponse(statusCode: 200, body: request.url.query?.contains("com.example.test") == true ? found : none)
        }
        let client = AppStoreClient(transport: transport, guid: testGUID)
        let app = try await client.lookup(bundleID: "com.example.test", countryCode: "US")
        XCTAssertEqual(app?.id, 42)
        let missing = try await client.lookup(bundleID: "com.example.missing", countryCode: "US")
        XCTAssertNil(missing)
        XCTAssertEqual(transport.requests.first?.url.absoluteString,
                       "https://itunes.apple.com/lookup?entity=software%2CiPadSoftware&limit=1&media=software"
                       + "&bundleId=com.example.test&country=US")
    }

    func testABadCountryIsRefusedBeforeAnyRequest() async {
        let transport = CannedTransport { _ in AppStoreHTTPResponse(statusCode: 200) }
        await assertThrows(.server("\"INDIA\" is not a two-letter country code.")) {
            _ = try await AppStoreClient(transport: transport, guid: testGUID).search("x", countryCode: "india", limit: 5)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }
}

final class LicenseTests: XCTestCase {
    func testAFreeLicenceIsRequestedFromTheAccountsPod() async throws {
        let transport = CannedTransport { _ in plistResponse(["jingleDocType": "purchaseSuccess", "status": 0]) }
        try await AppStoreClient(transport: transport, guid: testGUID).acquireLicense(for: freeApp, account: testAccount())

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url.absoluteString, "https://p25-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct")
        XCTAssertEqual(request.headers["X-Token"], "token-abc")
        XCTAssertEqual(request.headers["X-Dsid"], "8123456789")
        XCTAssertEqual(request.headers["iCloud-DSID"], "8123456789")
        XCTAssertEqual(request.headers["X-Apple-Store-Front"], "143467-2,29")
        XCTAssertEqual(request.headers["Cookie"], "mz_at0-8123456789=AwQAAAEB")
        let sent = body(of: request)
        XCTAssertEqual(sent["salableAdamId"] as? Int64, freeApp.id)
        XCTAssertEqual(sent["pricingParameters"] as? String, "STDQ")
        XCTAssertEqual(sent["price"] as? String, "0")
        XCTAssertEqual(sent["productType"] as? String, "C")
        XCTAssertEqual(sent["guid"] as? String, testGUID)
        XCTAssertEqual(sent["origPage"] as? String, "Software-\(freeApp.id)")
    }

    func testAPaidAppIsNotBought() async throws {
        let transport = CannedTransport { _ in plistResponse([:]) }
        let account = try testAccount()
        await assertThrows(.paidAppNotOwned) {
            try await AppStoreClient(transport: transport, guid: testGUID).acquireLicense(for: paidApp, account: account)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testArcadeGamesAreRetriedWithArcadePricing() async throws {
        let transport = CannedTransport { request in
            body(of: request)["pricingParameters"] as? String == "STDQ"
                ? plistResponse(["failureType": "2059", "customerMessage": "Temporarily unavailable"])
                : plistResponse(["jingleDocType": "purchaseSuccess", "status": 0])
        }
        try await AppStoreClient(transport: transport, guid: testGUID).acquireLicense(for: freeApp, account: testAccount())
        XCTAssertEqual(transport.requests.map { body(of: $0)["pricingParameters"] as? String }, ["STDQ", "GAME"])

        // The same answer on an HTTP 500 still means "try Arcade pricing", not "already licensed".
        let onError = CannedTransport { request in
            body(of: request)["pricingParameters"] as? String == "STDQ"
                ? plistResponse(["failureType": "2059"], status: 500)
                : plistResponse(["jingleDocType": "purchaseSuccess", "status": 0])
        }
        try await AppStoreClient(transport: onError, guid: testGUID).acquireLicense(for: freeApp, account: testAccount())
        XCTAssertEqual(onError.requests.count, 2)
    }

    func testLicenceAnswersMapToErrors() async throws {
        let account = try testAccount()
        let cases: [([String: Any], Int, AppStoreError?)] = [
            (["failureType": "5002", "customerMessage": "An unknown error has occurred"], 200, nil),
            ([:], 500, nil),
            (["failureType": "2034"], 500, .signInExpired),
            (["failureType": "1234", "customerMessage": "Refused."], 500, .server("Refused.")),
            (["failureType": "2034", "customerMessage": "Your password has expired."], 200, .signInExpired),
            (["customerMessage": "Your password has changed."], 200, .signInExpired),
            (["customerMessage": "Subscription Required"], 200, .unavailable("This app needs an Apple Arcade subscription.")),
            (["failureType": "1234", "customerMessage": "Something else."], 200, .server("Something else.")),
            (["jingleDocType": "buyProductFailure", "action": [
                "kind": "Goto",
                "url": "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/com.apple.jingle.app.finance.DirectAction/termsPage",
            ]], 200, .server("Apple wants this account to accept the current App Store terms first. "
                + "Accept them in the App Store app, then try again.")),
        ]
        for (answer, status, expected) in cases {
            // An empty 500 body has no plist at all, which is what Apple sends there.
            let transport = CannedTransport { _ in
                answer.isEmpty && status == 500 ? AppStoreHTTPResponse(statusCode: 500)
                    : plistResponse(answer, status: status)
            }
            let client = AppStoreClient(transport: transport, guid: testGUID)
            if let expected {
                await assertThrows(expected) { try await client.acquireLicense(for: freeApp, account: account) }
            } else {
                try await client.acquireLicense(for: freeApp, account: account)
            }
        }
    }

    func testACountryMismatchIsRetriedWithApplesStorefront() async throws {
        let transport = CannedTransport { request in
            if request.headers["X-Apple-Store-Front"] == "143441-2,29" {
                return plistResponse(["jingleDocType": "purchaseSuccess", "status": 0])
            }
            return plistResponse([
                "failureType": "-128", "metrics": ["dialogId": "MZCommerce.CountryMismatch"],
                "dialog": ["okButtonAction": ["kind": "Goto",
                                              "url": "https://itunes.apple.com/WebObjects/MZStore.woa/wa/resetAndRedirect?dsf=143441"]],
            ])
        }
        try await AppStoreClient(transport: transport, guid: testGUID).acquireLicense(for: freeApp, account: testAccount())
        XCTAssertEqual(transport.requests.map { $0.headers["X-Apple-Store-Front"] }, ["143467-2,29", "143441-2,29"])
    }

    func testAnExpiredSessionIsReportedWithoutARequest() async throws {
        let transport = CannedTransport { _ in plistResponse([:]) }
        let broken = AppStoreAccount(email: "a@b.c", name: "A", directoryServicesID: "1", storeFront: "143441",
                                     countryCode: "US", session: Data("{}".utf8))
        await assertThrows(.signInExpired) {
            try await AppStoreClient(transport: transport, guid: testGUID).acquireLicense(for: freeApp, account: broken)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }
}

final class VersionTests: XCTestCase {
    func testVersionsAreNewestFirst() async throws {
        let transport = CannedTransport { _ in
            plistResponse(["songList": [downloadItem(versions: ["876660700", 876_660_716, 876_660_710])]])
        }
        let versions = try await AppStoreClient(transport: transport, guid: testGUID)
            .versions(of: freeApp, account: testAccount())
        XCTAssertEqual(versions.map(\.id), ["876660716", "876660710", "876660700"])
        XCTAssertTrue(versions.allSatisfy { $0.displayVersion == nil && $0.releaseDate == nil })

        // Out of order from Apple, still newest first.
        let shuffled = CannedTransport { _ in
            plistResponse(["songList": [downloadItem(version: "876660710", versions: [876_660_705, 876_660_700, 876_660_710])]])
        }
        let sorted = try await AppStoreClient(transport: shuffled, guid: testGUID).versions(of: freeApp, account: testAccount())
        XCTAssertEqual(sorted.map(\.id), ["876660710", "876660705", "876660700"])

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url.absoluteString,
                       "https://p25-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/volumeStoreDownloadProduct?guid=\(testGUID)")
        XCTAssertNil(body(of: request)["externalVersionId"])
    }

    func testVersionDetailsReadTheRemoteInfoPlist() async throws {
        let directory = try temporaryDirectory()
        let ipa = directory.appendingPathComponent("remote.ipa")
        try makeIPA(at: ipa, info: ["CFBundleIdentifier": "com.example.test", "CFBundleExecutable": "Test",
                                    "CFBundleShortVersionString": "1.4.2", "releaseDate": "2025-03-04T05:06:07Z"])
        let bytes = try Data(contentsOf: ipa)
        let transport = CannedTransport { request in
            if request.url.host == "iosapps.itunes.apple.com" { return rangeResponse(request, bytes: bytes) }
            return plistResponse(["songList": [downloadItem(version: "876660710")]])
        }
        let details = try await AppStoreClient(transport: transport, guid: testGUID)
            .versionDetails(AppStoreVersion(id: "876660710"), of: freeApp, account: testAccount())
        XCTAssertEqual(details.id, "876660710")
        XCTAssertEqual(details.displayVersion, "1.4.2")
        XCTAssertEqual(details.releaseDate, ISO8601DateFormatter().date(from: "2025-03-04T05:06:07Z"))

        let product = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(body(of: product)["externalVersionId"] as? String, "876660710")
        let ranges = transport.requests.dropFirst().compactMap { $0.headers["Range"] }
        XCTAssertEqual(ranges.first, "bytes=-131072")
        XCTAssertFalse(transport.requests.contains { $0.url.host == "iosapps.itunes.apple.com" && $0.headers["Range"] == nil })
    }

    func testAServerThatIgnoresRangeIsRefused() async throws {
        let transport = CannedTransport { request in
            request.url.host == "iosapps.itunes.apple.com"
                ? AppStoreHTTPResponse(statusCode: 200, body: Data(count: 4096))
                : plistResponse(["songList": [downloadItem()]])
        }
        let account = try testAccount()
        await assertThrows(.server("Could not read the package's Info.plist from Apple.")) {
            _ = try await AppStoreClient(transport: transport, guid: testGUID)
                .versionDetails(AppStoreVersion(id: "876660716"), of: freeApp, account: account)
        }
    }

    func testHostileZIP64OffsetsAreRefusedNotTrapped() async throws {
        // An end of central directory that defers to ZIP64, with a locator pointing past Int64.max.
        var tail = Data(count: 64)
        func put32(_ value: UInt32, _ at: Int) { withUnsafeBytes(of: value.littleEndian) { tail.replaceSubrange(at..<at + 4, with: $0) } }
        func put64(_ value: UInt64, _ at: Int) { withUnsafeBytes(of: value.littleEndian) { tail.replaceSubrange(at..<at + 8, with: $0) } }
        put32(0x0706_4B50, 22)
        put64(UInt64.max, 30)
        put32(0x0605_4B50, 42)
        put32(0xFFFF_FFFF, 54)
        put32(0xFFFF_FFFF, 58)
        let bytes = tail
        let transport = CannedTransport { request in
            request.url.host == "iosapps.itunes.apple.com"
                ? rangeResponse(request, bytes: bytes) : plistResponse(["songList": [downloadItem()]])
        }
        let account = try testAccount()
        await assertThrows(.server("Could not read the package's Info.plist from Apple.")) {
            _ = try await AppStoreClient(transport: transport, guid: testGUID)
                .versionDetails(AppStoreVersion(id: "876660716"), of: freeApp, account: account)
        }
    }

    func testTheZipEntryDateIsUsedWhenInfoPlistHasNone() async throws {
        let directory = try temporaryDirectory()
        let ipa = directory.appendingPathComponent("remote.ipa")
        try makeIPA(at: ipa, info: ["CFBundleShortVersionString": "3.0", "CFBundleExecutable": "Test"])
        let bytes = try Data(contentsOf: ipa)
        let transport = CannedTransport { request in
            request.url.host == "iosapps.itunes.apple.com"
                ? rangeResponse(request, bytes: bytes) : plistResponse(["songList": [downloadItem()]])
        }
        let details = try await AppStoreClient(transport: transport, guid: testGUID)
            .versionDetails(AppStoreVersion(id: "876660716"), of: freeApp, account: testAccount())
        XCTAssertEqual(details.displayVersion, "3.0")
        // ZIPFoundation writes the DOS time in local time and the reader takes it as UTC, as Go does.
        let date = try XCTUnwrap(details.releaseDate)
        XCTAssertLessThan(abs(date.timeIntervalSinceNow), 2 * 86_400)
    }
}

final class DownloadTests: XCTestCase {
    func testDownloadAnswersMapToErrors() async throws {
        let account = try testAccount()
        let cases: [([String: Any], AppStoreApp, AppStoreError)] = [
            (["failureType": "2034", "customerMessage": "Your password has expired."], freeApp, .signInExpired),
            (["failureType": "2042"], freeApp, .signInExpired),
            (["customerMessage": "Sign In to the iTunes Store"], freeApp, .signInExpired),
            (["failureType": "9610", "customerMessage": "License not found"], freeApp, .licenseRequired),
            (["failureType": "9610", "customerMessage": "License not found"], paidApp, .paidAppNotOwned),
            (["customerMessage": "Redownload Unavailable with This Apple Account"], freeApp, .licenseRequired),
            (["dialog": ["message": "Redownload Unavailable with This Apple Account",
                         "explanation": "This redownload is not available for this Apple Account either because it "
                             + "was bought by a different user or the item was refunded or cancelled."]],
             freeApp, .licenseRequired),
            (["metrics": ["messageCode": "2034"]], freeApp, .signInExpired),
            (["customerMessage": "AMD-Action:volumeStoreDownloadProduct:SP"], freeApp,
             AppStoreClient.deviceProofRequired("AMD-Action:volumeStoreDownloadProduct:SP")),
            ([:], freeApp, .unavailable("Apple offers no download of this app in this account's storefront.")),
            (["songList": [downloadItem(for: paidApp)]], freeApp,
             .server("Apple's download answer is for a different app or version.")),
        ]
        for (answer, app, expected) in cases {
            let transport = CannedTransport { _ in plistResponse(answer) }
            let client = AppStoreClient(transport: transport, guid: testGUID)
            await assertThrows(expected) { _ = try await client.versions(of: app, account: account) }
        }
    }

    func testAPinnedVersionFallsBackToRedownload() async throws {
        let transport = CannedTransport { request in
            if let bag = bagResponse(request) { return bag }
            if request.url.host == "downloaddispatch.itunes.apple.com" {
                return plistResponse(["songList": [downloadItem(version: "876660700")]])
            }
            return plistResponse(["customerMessage": "Test No Longer Available"])
        }
        let details = try await AppStoreClient(transport: transport, guid: testGUID)
            .downloadItem(freeApp, account: testAccount(), session: StoreSession.decode(testAccount().session),
                          version: "876660700")
        XCTAssertEqual(details.externalVersionID, "876660700")
        let redownload = try XCTUnwrap(transport.requests.first { $0.url.host == "downloaddispatch.itunes.apple.com" })
        XCTAssertEqual(redownload.url.absoluteString, "https://downloaddispatch.itunes.apple.com/r/redownload?guid=\(testGUID)")
        XCTAssertEqual(body(of: redownload)["appExtVrsId"] as? String, "876660700")
    }

    func testDownloadStreamsPatchesAndNamesTheIPA() async throws {
        let directory = try temporaryDirectory()
        let source = directory.appendingPathComponent("source.ipa")
        try makeIPA(at: source)
        let transport = CannedTransport { _ in plistResponse(["songList": [downloadItem()]]) }
        transport.packageBytes = try Data(contentsOf: source)
        let received = Received()

        let result = try await AppStoreClient(transport: transport, guid: testGUID)
            .download(freeApp, version: nil, account: testAccount(), into: directory.appendingPathComponent("out")) {
                received.add($0, $1)
            }

        XCTAssertEqual(result.bundleID, "com.example.test")
        XCTAssertEqual(result.displayVersion, "2.0")
        XCTAssertEqual(result.externalVersionID, "876660716")
        XCTAssertEqual(result.ipa.lastPathComponent, "com.example.test_6448311069_2.0.ipa")
        XCTAssertEqual(received.last?.0, Int64(transport.packageBytes.count))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: result.ipa.deletingLastPathComponent().path),
                       ["com.example.test_6448311069_2.0.ipa"])
        XCTAssertEqual(transport.downloadRequests.first?.url.host, "iosapps.itunes.apple.com")

        XCTAssertEqual(try entryData("Payload/Test.app/SC_Info/Test.sinf", in: result.ipa), Data("sinf-bytes".utf8))
        let metadataData = try XCTUnwrap(try entryData("iTunesMetadata.plist", in: result.ipa))
        let metadata = try XCTUnwrap(PlistDictionary(data: metadataData))
        XCTAssertEqual(metadata.string("apple-id"), "owner@example.com")
        XCTAssertEqual(metadata.string("userName"), "owner@example.com")
        XCTAssertEqual(metadata.string("softwareVersionBundleId"), "com.example.test")
        XCTAssertEqual(metadata.string("itemId"), String(freeApp.id))
        // The encrypted executable is left as it was.
        XCTAssertEqual(try entryData("Payload/Test.app/Test", in: result.ipa), Data(repeating: 0xCF, count: 4096))
    }

    func testAnAnswerWithoutASinfIsRefused() async throws {
        let transport = CannedTransport { _ in plistResponse(["songList": [downloadItem(sinfs: [])]]) }
        let directory = try temporaryDirectory()
        let account = try testAccount()
        await assertThrows(.server("Apple's download answer has no sinf for this account, so the app could not run.")) {
            _ = try await AppStoreClient(transport: transport, guid: testGUID)
                .download(freeApp, version: nil, account: account, into: directory) { _, _ in }
        }
        XCTAssertTrue(transport.downloadRequests.isEmpty)
    }
}

final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(Int64, Int64)] = []

    func add(_ received: Int64, _ expected: Int64) {
        lock.lock()
        values.append((received, expected))
        lock.unlock()
    }

    var last: (Int64, Int64)? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }
}
