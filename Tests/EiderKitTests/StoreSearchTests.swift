import XCTest
@testable import EiderKit

final class StoreSearchTests: XCTestCase {
    private static let slack = """
    {"resultCount":2,"results":[
     {"kind":"software","trackId":618783545,"bundleId":"com.tinyspeck.chatlyio","trackName":"Slack",
      "sellerName":"Slack Technologies, Inc.","version":"26.11.30","price":0.00,"formattedPrice":"Free",
      "artworkUrl512":"https://example.com/slack.png","fileSizeBytes":"308366400","minimumOsVersion":"17.0",
      "trackViewUrl":"https://apps.apple.com/in/app/slack/id618783545?uo=4","description":"Chat."},
     {"kind":"mac-software","trackId":803453959,"bundleId":"com.tinyspeck.slackmacgap","trackName":"Slack for Desktop"}
    ]}
    """

    func testSearchKeepsOnlyPhoneAndPadAppsAndBuildsAPlainRequestAddress() async throws {
        let asked = Box<URL?>(nil)
        let search = StoreSearch { url in
            asked.value = url
            return (Data(Self.slack.utf8), 200)
        }
        let found = try await search.search("  slack ", countryCode: "in")
        XCTAssertEqual(found.map(\.bundleID), ["com.tinyspeck.chatlyio"])
        let listing = try XCTUnwrap(found.first)
        XCTAssertTrue(listing.isFree)
        XCTAssertEqual(listing.fileSizeBytes, 308_366_400)
        XCTAssertEqual(listing.requestURL.absoluteString, "https://apps.apple.com/in/app/id618783545")
        let query = URLComponents(url: try XCTUnwrap(asked.value), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "term" }?.value, "slack")
        XCTAssertEqual(query.first { $0.name == "country" }?.value, "IN")
    }

    func testAListingWithNoPriceIsNotTreatedAsFree() {
        XCTAssertFalse(StoreListing(id: 1, bundleID: "a.b", name: "A").isFree)
        XCTAssertFalse(StoreListing(id: 1, bundleID: "a.b", name: "A", price: 4.99).isFree)
    }

    func testAnEmptyTermAsksNothing() async throws {
        let search = StoreSearch { _ in XCTFail("no request expected"); return (Data(), 200) }
        let found = try await search.search("   ", countryCode: "US")
        XCTAssertTrue(found.isEmpty)
    }

    func testBadCountryAndBadAnswersAreNamed() async {
        let search = StoreSearch { _ in (Data("nope".utf8), 503) }
        do { _ = try await search.search("x", countryCode: "USA"); XCTFail("expected a throw") } catch {
            XCTAssertEqual(error as? StoreSearchError, .badCountry("\"USA\" is not a two-letter country code."))
        }
        do { _ = try await search.search("x", countryCode: "US"); XCTFail("expected a throw") } catch {
            XCTAssertEqual(error as? StoreSearchError, .badAnswer("The App Store search answered HTTP 503."))
        }
    }
}

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}
