import EiderCore
import Foundation
import XCTest

final class SelfUpdateTests: XCTestCase {
    private struct Record: InstalledRecord {
        var bundleID: String
        var name = "Eider"
        var version: String
        var build = "1"
        var sourceURL: URL?
        var origin: InstallOrigin?
    }

    private let other = URL(string: "https://other.example.com/apps.json")!

    /// The running copy as MobileModel builds it.
    private func running(_ version: String, bundleID: String = SelfUpdate.entryID) -> Record {
        Record(bundleID: bundleID, version: version, origin: SelfUpdate.origin())
    }

    private func listing(_ url: URL, id: String, name: String = "Eider", versions: [String]) -> SourcedApp {
        SourcedApp(
            source: CatalogSource(url: url, format: .altStore, name: "Source"),
            app: CatalogApp(
                bundleID: id, name: name,
                versions: versions.map {
                    CatalogVersion(version: $0, downloadURL: URL(string: "https://github.com/ayush5harma/eider/releases/download/v\($0)/\(id)-\($0).ipa")!)
                }))
    }

    private func eiderSource(versions: [String]) -> SourcedApp {
        listing(SelfUpdate.sourceURL, id: SelfUpdate.entryID, versions: versions)
    }

    func testTheConstants() {
        XCTAssertEqual(SelfUpdate.sourceURL.absoluteString, "https://ayush5harma.github.io/eider/apps.json")
        XCTAssertEqual(SelfUpdate.origin().entryID, "io.github.ayush5harma.EideriOS")
        XCTAssertEqual(SelfUpdate.origin().entryName, "Eider")
        XCTAssertEqual(SelfUpdate.origin().sourceURL, SelfUpdate.sourceURL)
    }

    func testANewerVersionInEidersSourceIsOffered() {
        let offers = UpdateChecker.updates(installed: [running("0.2.0")], catalog: [eiderSource(versions: ["0.2.0", "0.3.0"])])
        XCTAssertEqual(offers.map(\.version.version), ["0.3.0"])
        XCTAssertEqual(offers.first?.sourceURL, SelfUpdate.sourceURL)
    }

    /// The person signed Eider under their own id: the origin still finds the entry,
    /// and the offer keeps the running id for the signing step.
    func testARunningBundleIDThatDiffersFromTheEntryIDStillMatches() {
        let own = running("0.2.0", bundleID: "com.example.MyEider")
        let offers = UpdateChecker.updates(installed: [own], catalog: [eiderSource(versions: ["0.3.0"])])
        XCTAssertEqual(offers.count, 1)
        XCTAssertEqual(offers.first?.installed.bundleID, "com.example.MyEider")
        XCTAssertEqual(offers.first?.app.bundleID, SelfUpdate.entryID)
    }

    func testNothingWhenTheVersionsAreEqual() {
        XCTAssertTrue(UpdateChecker.updates(installed: [running("0.3.0")], catalog: [eiderSource(versions: ["0.3.0"])]).isEmpty)
        XCTAssertTrue(UpdateChecker.updates(installed: [running("0.4.0")], catalog: [eiderSource(versions: ["0.3.0"])]).isEmpty)
    }

    func testNothingWhenEidersSourceIsAbsent() {
        let own = running("0.2.0", bundleID: "com.example.MyEider")
        XCTAssertTrue(UpdateChecker.updates(installed: [own], catalog: []).isEmpty)
        let elsewhere = listing(other, id: SelfUpdate.entryID, versions: ["0.3.0"])
        XCTAssertTrue(UpdateChecker.updates(installed: [own], catalog: [elsewhere]).isEmpty,
                      "a source listing the entry id does not match a copy running under another id")
    }

    /// With the running id equal to the entry id, UpdateChecker's bundle-id fallback offers
    /// another source's listing; the restriction drops it for Eider itself only.
    func testAnotherSourceListingTheSameIDIsNotOfferedForEiderItself() {
        let catalog = [listing(other, id: SelfUpdate.entryID, versions: ["9.0.0"])]
        let offers = UpdateChecker.updates(installed: [running("0.2.0")], catalog: catalog)
        XCTAssertEqual(offers.count, 1, "the shared rule alone would offer it")
        XCTAssertTrue(SelfUpdate.restrictingOwnOffer(offers, ownBundleID: SelfUpdate.entryID).isEmpty)

        let overridden = SelfUpdate.restrictingOwnOffer(offers, ownBundleID: SelfUpdate.entryID, sourceURL: other)
        XCTAssertEqual(overridden.count, 1, "a debug build's fixture stands in for the official URL")
    }

    func testTheRestrictionLeavesOtherAppsAlone() {
        let app = Record(bundleID: "com.x", name: "X", version: "1.0")
        let offers = UpdateChecker.updates(installed: [app], catalog: [listing(other, id: "com.x", name: "X", versions: ["2.0"])])
        XCTAssertEqual(SelfUpdate.restrictingOwnOffer(offers, ownBundleID: SelfUpdate.entryID).count, 1)
    }

    func testOwnOfferGoesLast() {
        let installed = [
            Record(bundleID: "com.a", name: "A", version: "1.0"),
            Record(bundleID: SelfUpdate.entryID, name: "Eider", version: "1.0", sourceURL: other),
            Record(bundleID: "com.b", name: "B", version: "1.0"),
        ]
        let catalog = [
            listing(other, id: "com.a", name: "A", versions: ["2.0"]),
            listing(other, id: SelfUpdate.entryID, versions: ["2.0"]),
            listing(other, id: "com.b", name: "B", versions: ["2.0"]),
        ]
        let offers = UpdateChecker.updates(installed: installed, catalog: catalog)
        XCTAssertEqual(offers.map(\.installed.bundleID), ["com.a", SelfUpdate.entryID, "com.b"])
        XCTAssertEqual(SelfUpdate.ownOfferLast(offers, ownBundleID: SelfUpdate.entryID).map(\.installed.bundleID),
                       ["com.a", "com.b", SelfUpdate.entryID])
    }

    func testStatus() {
        XCTAssertEqual(SelfUpdate.status(sources: [other], availableVersion: nil), .sourceNotAdded)
        XCTAssertEqual(SelfUpdate.status(sources: [other], availableVersion: "9.9.9"), .sourceNotAdded)
        XCTAssertEqual(SelfUpdate.status(sources: [other, SelfUpdate.sourceURL], availableVersion: nil), .upToDate)
        XCTAssertEqual(SelfUpdate.status(sources: [SelfUpdate.sourceURL], availableVersion: "0.3.0"), .available(version: "0.3.0"))
    }
}
