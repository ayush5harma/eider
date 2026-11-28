import Foundation
import XCTest
@testable import EiderCore
@testable import EiderKit

/// Entries a source lists with an empty name, and the lines written about them.
/// Measured 2026-11-28 on https://repository.apptesters.org: 179 of 10,492 entries
/// have `"name": ""` and are otherwise complete (all com.madarsoft.fitness, one per release).
final class CatalogNamelessTests: XCTestCase {
    private let sourceURL = URL(string: "https://example.com/repo.json")!

    private func parse(_ entries: [String]) throws -> CatalogSource {
        let json = #"{"name":"S","apps":[\#(entries.joined(separator: ","))]}"#
        return try SourceParser.parse(data: Data(json.utf8), from: sourceURL)
    }

    private func entry(_ id: String, name: String = "", version: String = "1", file: String? = nil) -> String {
        let link = file ?? "https://cdn.example.com/\(id)-\(version).ipa"
        return #"{"name":"\#(name)","bundleIdentifier":"\#(id)","version":"\#(version)","downloadURL":"\#(link)"}"#
    }

    // MARK: Naming

    func testNamelessEntriesAreNamedAndMarkedAndTheRestAreSkipped() throws {
        let source = try CatalogFixtures.parse("altstore-nameless.json")
        let byID = Dictionary(uniqueKeysWithValues: source.apps.map { ($0.bundleID, $0) })

        // The file name is a release tag (a handle and a host), so the bundle id names it.
        XCTAssertEqual(byID["com.madarsoft.fitness"]?.name, "Fitness")
        // A readable file name wins over the bundle id: version removed, separators spaced.
        XCTAssertEqual(byID["com.intsig.CamScannerLite"]?.name, "Cam Scanner")
        // Nothing readable in "42.ipa": camel case split of the last bundle id part.
        XCTAssertEqual(byID["tech.miidii.MDBlank"]?.name, "MD Blank")
        for id in ["com.madarsoft.fitness", "com.intsig.CamScannerLite", "tech.miidii.MDBlank"] {
            XCTAssertEqual(byID[id]?.nameIsGenerated, true, id)
        }
        XCTAssertEqual(byID["com.example.proper"]?.name, "Proper App")
        XCTAssertEqual(byID["com.example.proper"]?.nameIsGenerated, false)

        XCTAssertEqual(Set(byID.keys), [
            "com.madarsoft.fitness", "com.intsig.CamScannerLite", "tech.miidii.MDBlank", "com.example.proper",
        ], "no bundle id, or no download, stays skipped")
        XCTAssertEqual(source.warnings.count, 2, "\(source.warnings)")
        XCTAssertTrue(source.warnings.contains { $0.contains("no bundle identifier, skipped") })
        XCTAssertTrue(source.warnings.contains { $0.contains("com.example.nodownload") && $0.contains("no downloadable version") })
    }

    func testNamingIsANoteNotAWarning() throws {
        let source = try CatalogFixtures.parse("altstore-nameless.json")
        XCTAssertEqual(source.notes.count, 3, "\(source.notes)")
        XCTAssertFalse(source.warnings.joined().contains("no name"), "\(source.warnings)")
        XCTAssertTrue(source.notes.contains { $0.contains("com.madarsoft.fitness") && $0.contains("\"Fitness\"") })
    }

    func testEntriesNamedFromOneBundleIDMergeIntoOneAppWithEveryVersion() throws {
        let source = try parse((1...5).map {
            entry("com.madarsoft.fitness", version: "\($0).0", file: "https://cdn.example.com/_\($0).0_Pro_%40someone_example.org.ipa")
        })
        XCTAssertEqual(source.apps.count, 1)
        XCTAssertEqual(source.apps[0].name, "Fitness")
        XCTAssertEqual(source.apps[0].versions.count, 5)
        XCTAssertTrue(source.apps[0].nameIsGenerated)
    }

    func testPlayCoverEntryWithNoNameIsNamedToo() throws {
        let json = #"[{"bundleID":"com.intsig.CamScannerLite","name":"","version":"1.0","link":"https://cdn.example.com/x/1.ipa"}]"#
        let source = try SourceParser.parse(data: Data(json.utf8), from: sourceURL)
        XCTAssertEqual(source.apps.first?.name, "Cam Scanner Lite")
        XCTAssertEqual(source.apps.first?.nameIsGenerated, true)
        XCTAssertEqual(source.warnings, [])
        XCTAssertEqual(source.notes.count, 1)
    }

    func testFallbackNameRules() {
        func file(_ name: String, version: String? = nil, build: String? = nil) -> String? {
            FallbackName.fromFileName(URL(string: "https://x.example/\(name)")!, version: version, build: build)
        }
        XCTAssertEqual(file("Instagram_v300.0.1_(12345).ipa"), "Instagram")
        XCTAssertEqual(file("Spotify-8.9.0-build77.ipa"), "Spotify")
        XCTAssertEqual(file("Fallout%204.ipa"), "Fallout 4", "a bare integer can be part of a name")
        XCTAssertEqual(file("Cam%20Scanner_5.2.1.ipa", version: "5.2.1"), "Cam Scanner")
        XCTAssertNil(file("app.ipa"), "says what it is, not which app")
        XCTAssertNil(file("1.2.3.ipa"))
        XCTAssertNil(file("0123456789abcdef0123456789abcdef.ipa"), "a hash")
        XCTAssertNil(file("_23.0_Pro_%40someone_example.org.ipa"), "a handle and a host")

        XCTAssertEqual(FallbackName.fromBundleID("com.intsig.CamScannerLite"), "Cam Scanner Lite")
        XCTAssertEqual(FallbackName.fromBundleID("tech.miidii.MDBlank"), "MD Blank")
        XCTAssertEqual(FallbackName.fromBundleID("com.madarsoft.fitness"), "Fitness")
        XCTAssertEqual(FallbackName.fromBundleID("com.foo.my_cool-app2"), "My Cool App2")
        XCTAssertEqual(FallbackName.fromBundleID("com.foo.bar.app"), "Bar App", "a generic last part brings the one before it")
        XCTAssertNil(FallbackName.fromBundleID("com.123."), "digits only: nothing to read")
        XCTAssertEqual(
            FallbackName.make(bundleID: "com.123.", downloadURL: nil, version: nil, build: nil), "com.123.",
            "never nil: the id as it stands")
    }

    // MARK: Labels

    func testEachWarningNamesItsOwnBundleID() throws {
        let source = try parse([
            #"{"name":"A","bundleIdentifier":"com.first","version":"1"}"#,
            #"{"name":"B","bundleIdentifier":"com.second","version":"1"}"#,
            #"{"name":"C","bundleIdentifier":"com.third","version":"1"}"#,
            entry("com.ok", name: "Fine"),
        ])
        XCTAssertEqual(source.warnings, [
            "app #1 (com.first): no downloadable version, skipped",
            "app #2 (com.second): no downloadable version, skipped",
            "app #3 (com.third): no downloadable version, skipped",
        ])
    }

    // MARK: Collapsing

    func testRepeatedLinesOfOneKindBecomeOneLineWithACountAndExamples() throws {
        var entries = (1...10).map { entry("com.skipped.\($0)").replacingOccurrences(of: #","downloadURL""#, with: #","x""#) }
        entries += (1...6).map { entry($0.isMultiple(of: 2) ? "com.namea" : "com.nameb", version: "\($0)") }
        entries.append(entry("com.ok", name: "Fine"))
        let source = try parse(entries)

        XCTAssertEqual(source.warnings, [
            "10 entries had no downloadable version and were skipped, e.g. com.skipped.1, com.skipped.2, com.skipped.3",
        ])
        XCTAssertEqual(source.notes, [
            "6 entries had no name; Eider named them from their file or bundle id, e.g. com.nameb, com.namea",
        ])
    }

    func testFewLinesAreListedOneByOne() throws {
        let source = try parse([entry("com.a"), entry("com.b"), entry("com.c")])
        XCTAssertEqual(source.notes.count, 3, "at most \(ParseContext.maxListed) of a kind are listed: \(source.notes)")
        XCTAssertTrue(source.notes[1].hasPrefix("app #2 (com.b)"), "\(source.notes)")
    }

    // MARK: Saved copies

    func testCopyWithoutTheNewFieldsDecodesAndIsRefetchedOnce() throws {
        let old = #"{"sources":[{"url":"https://example.com/repo.json","format":"altStore","name":"S","apps":[{"bundleID":"com.a","name":"A","screenshots":[],"versions":[]}],"news":[],"warnings":["w"],"fetchedAt":0,"mergeRule":2}]}"#
        struct Wrapper: Decodable { let sources: [CatalogSource] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let source = try XCTUnwrap(decoder.decode(Wrapper.self, from: Data(old.utf8)).sources.first)
        XCTAssertEqual(source.notes, [])
        XCTAssertFalse(source.apps[0].nameIsGenerated)
        XCTAssertTrue(source.isOverMerged, "rule 2 is older than the current one, so the launch check refetches it")
        XCTAssertFalse(try parse([entry("com.a", name: "A")]).isOverMerged, "a fresh parse carries the current rule")
    }

    func testNotesAndTheFlagSurviveASaveAndReload() throws {
        let source = try CatalogFixtures.parse("altstore-nameless.json")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let copy = try decoder.decode(CatalogSource.self, from: encoder.encode(source))
        XCTAssertEqual(copy, source)
        XCTAssertEqual(copy.notes, source.notes)
        XCTAssertTrue(copy.apps.contains { $0.nameIsGenerated })
    }
}
