import Foundation
import XCTest
@testable import EiderCore
@testable import EiderKit

/// A tweak source lists every release as an entry of its own, with the tweak's
/// version in the name, and keeps the old ones listed. The names and versions
/// here are the shapes fastsign.dev listed on 29 December 2026.
final class UpdatesNameFamilyTests: XCTestCase {
    private let source = URL(string: "https://tweaks.example.com/repo.json")!
    private let other = URL(string: "https://other.example.com/repo.json")!
    private let id = "com.example.app"

    private func entries(
        _ listed: [(name: String, version: String)], build: String? = nil, dates: [Date?] = [], from url: URL? = nil
    ) -> [SourcedApp] {
        let url = url ?? source
        let apps = listed.enumerated().map { index, item in
            CatalogApp(bundleID: id, name: item.name, versions: [
                CatalogVersion(
                    version: item.version, build: build, date: index < dates.count ? dates[index] : nil,
                    downloadURL: URL(string: "https://cdn.example.com/\(index).ipa")!),
            ])
        }
        return SourcedApp.entries(of: CatalogSource(url: url, format: .altStore, name: "Tweaks", apps: apps))
    }

    private func installed(_ entryName: String?, _ version: String, build: String = "1", name: String = "App") -> InstalledApp {
        InstalledApp(
            bundleID: id, name: name, version: version, build: build, path: URL(fileURLWithPath: "/tmp/A.app"),
            origin: InstallOrigin(sourceURL: source, entryID: id, entryName: entryName), options: InstallOptions())
    }

    private func offer(_ app: InstalledApp, _ catalog: [SourcedApp]) -> String? {
        UpdateChecker.update(for: app, in: catalog)?.app.name
    }

    private func family(_ name: String, _ version: String? = nil) -> String {
        ReleaseName(name, appVersion: version).family
    }

    // MARK: The family key

    func testADottedVersionLeavesTheFamilyAndTheBracketsAreTidied() {
        XCTAssertEqual(family("Facebook (Plus 1.1.5)"), "facebook (plus)")
        XCTAssertEqual(family("Instagram (RyukGram 2.2.0 \u{B7} no plugins)"), "instagram (ryukgram \u{B7} no plugins)")
        XCTAssertEqual(family("BHX (v4.3)"), "bhx")
        XCTAssertEqual(family("  Husk   [3.4]  Pro "), "husk pro")
        XCTAssertEqual(family("1.2.3"), "1.2.3", "a name that is only a number keeps it")
        XCTAssertEqual(ReleaseName("WeChat (PKC 0.7.0 MiYou 3.8.2)", appVersion: nil).numbers, ["0.7.0", "3.8.2"])
    }

    func testAPrereleaseWordStaysSoABetaIsItsOwnFamily() {
        XCTAssertEqual(ReleaseName("YouMod (2.1.0-BETA)", appVersion: nil).numbers, ["2.1.0"])
        XCTAssertEqual(family("YouMod (2.1.0-BETA)"), family("YouMod (2.2.0-BETA)"))
        XCTAssertNotEqual(family("YouMod (2.1.0-BETA)"), family("YouMod (2.1.0)"))
    }

    func testNumbersThatTellBuildsApartStay() {
        XCTAssertNotEqual(family("RyukGram (iOS 15)"), family("RyukGram (iOS 16)"))
        XCTAssertNotEqual(family("Tweaks (6.0.3 - iOS SDK 16.5)"), family("Tweaks (6.0.3 - iOS SDK 14.5)"), "a platform version is not a release")
        XCTAssertNotEqual(family("App (1.3 ios16.6plus)"), family("App (1.3 ios15.0plus)"))
        XCTAssertNotEqual(family("X (NFB 7.5.0)"), family("X (NFB+TWI 7.5.0)"))
        XCTAssertNotEqual(family("YouTube (YTKACE 1.3.2)"), family("YouTube (YTKACE 1.3.2) iOS 16+"))
    }

    /// "(5.2.2) Downgraded to 20.21.6" beside "... to 21.24.3": one tweak release on
    /// several app versions, picked for what the device can run.
    func testAnAppVersionNamedBesideTheTweaksPinsTheBuild() {
        XCTAssertNotEqual(
            family("YTPlus (5.2.2) Downgraded to 20.21.6", "20.21.6"), family("YTPlus (5.2.2) Downgraded to 21.24.3", "21.24.3"))
        XCTAssertEqual(
            family("YTPlus (5.2.2) Downgraded to 20.21.6", "20.21.6"), family("YTPlus (6.0.1) Downgraded to 20.21.6", "20.21.6"))
        XCTAssertEqual(family("Player-2.0.7", "2.0.7"), family("Player-2.0.6", "2.0.6"), "alone, it is the release's own number")
    }

    // MARK: Offers

    func testAHigherTweakVersionOnTheSameAppVersionIsAnUpdate() throws {
        let catalog = entries([("Facebook (Plus 1.1.6)", "591.0.0"), ("Facebook (Plus 1.1.5)", "591.0.0"), ("Facebook (Plus 1.1.4)", "591.0.0")])
        let update = try XCTUnwrap(UpdateChecker.update(for: installed("Facebook (Plus 1.1.5)", "591.0.0"), in: catalog))
        XCTAssertEqual(update.app.name, "Facebook (Plus 1.1.6)")
        XCTAssertEqual(update.origin.entryName, "Facebook (Plus 1.1.6)", "what the install records next")
        XCTAssertNil(offer(installed("Facebook (Plus 1.1.6)", "591.0.0"), catalog), "the same offer does not return")
        let numeric = entries([("Facebook (Plus 1.1.9)", "591.0.0"), ("Facebook (Plus 1.1.10)", "591.0.0")])
        XCTAssertEqual(offer(installed("Facebook (Plus 1.1.9)", "591.0.0"), numeric), "Facebook (Plus 1.1.10)")
    }

    func testAHigherAppVersionUnderANewNameIsAnUpdateAndTheNewestTweakOfItWins() {
        // Dates the wrong way round on purpose: the name's version comes before them.
        let catalog = entries(
            [("Facebook (Plus 1.1.3)", "591.0.0"), ("Facebook (Plus 1.1.6)", "591.0.0"), ("Facebook (Plus 1.1.2)", "590.1.0")],
            dates: [Date(timeIntervalSince1970: 200), Date(timeIntervalSince1970: 100), nil])
        XCTAssertEqual(offer(installed("Facebook (Plus 1.1.2)", "590.1.0"), catalog), "Facebook (Plus 1.1.6)")
    }

    func testAnUpdateIsFoundWhenTheOldEntryIsNoLongerListed() {
        let catalog = entries([("Facebook (Plus 1.1.6)", "591.0.0"), ("Facebook (iQFace 1.2)", "592.0.0")])
        XCTAssertEqual(offer(installed("Facebook (Plus 1.1.2)", "590.1.0"), catalog), "Facebook (Plus 1.1.6)")
    }

    func testVariantsAreNeverMixed() {
        let x = entries([("X (NFB+TWI 7.5.0)", "12.55"), ("X (NFB 7.4.2)", "12.52"), ("X (NFB+TWI 7.4.2)", "12.52")])
        XCTAssertNil(offer(installed("X (NFB 7.4.2)", "12.52"), x))
        XCTAssertEqual(offer(installed("X (NFB+TWI 7.4.2)", "12.52"), x), "X (NFB+TWI 7.5.0)")

        let instagram = entries([
            ("Instagram (RyukGram 2.2.0)", "460.0.0"), ("Instagram (RyukGram 2.2.0 \u{B7} no plugins)", "460.0.0"),
            ("Instagram (RyukGram 2.1.0)", "460.0.0"), ("Instagram (RyukGram 2.1.0 \u{B7} no plugins)", "460.0.0"),
        ])
        XCTAssertEqual(offer(installed("Instagram (RyukGram 2.1.0)", "460.0.0"), instagram), "Instagram (RyukGram 2.2.0)")
        XCTAssertEqual(
            offer(installed("Instagram (RyukGram 2.1.0 \u{B7} no plugins)", "460.0.0"), instagram),
            "Instagram (RyukGram 2.2.0 \u{B7} no plugins)")

        let systems = entries([("RyukGram (iOS 15)", "460.0.0"), ("RyukGram (iOS 16)", "461.0.0")])
        XCTAssertNil(offer(installed("RyukGram (iOS 15)", "460.0.0"), systems))

        let youtube = entries([("YouTube (YTKACE 1.3.2)", "21.51.1"), ("YouTube (YTKACE 1.3.1) iOS 16+", "21.33.6")])
        XCTAssertNil(offer(installed("YouTube (YTKACE 1.3.1) iOS 16+", "21.33.6"), youtube))

        let pinned = entries([("YTPlus (6.0.1) - v19.20.2", "19.20.2"), ("YTPlus (6.0.1) - v21.47.6", "21.47.6")])
        XCTAssertNil(offer(installed("YTPlus (6.0.1) - v19.20.2", "19.20.2"), pinned))
    }

    func testALowerAppVersionIsNeverOfferedForAHigherNumberInItsName() {
        let catalog = entries([("Facebook (Plus 1.1.5)", "591.0.0"), ("Facebook (Plus 1.2.0)", "590.0.0")])
        XCTAssertNil(offer(installed("Facebook (Plus 1.1.5)", "591.0.0"), catalog))
        let lowerBuild = entries([("Facebook (Plus 1.2.0)", "591.0.0")], build: "4")
        XCTAssertNil(offer(installed("Facebook (Plus 1.1.5)", "591.0.0", build: "5"), lowerBuild))
        let hashes = entries([("Facebook (Plus 1.2.0)", "nightly")])
        XCTAssertNil(offer(installed("Facebook (Plus 1.1.5)", "beta"), hashes), "two labels are not one version")
    }

    func testNamesDecideNothingWhenTheyCarryDifferentCountsOfNumbers() {
        let catalog = entries([("RyukGram", "460.0.0"), ("RyukGram (2.2.0)", "460.0.0")], dates: [.now, nil])
        XCTAssertNil(offer(installed("RyukGram", "460.0.0"), catalog))
        XCTAssertEqual(offer(installed("RyukGram (2.1.0)", "460.0.0"), catalog), "RyukGram (2.2.0)", "a numberless entry does not hide it")
    }

    func testNumbersInANameCompareInOrder() {
        let catalog = entries([("WeChat (PKC 0.7.0 MiYou 3.8.3)", "8.0.57"), ("WeChat (PKC 0.6.9 MiYou 3.9.0)", "8.0.57")])
        XCTAssertEqual(offer(installed("WeChat (PKC 0.7.0 MiYou 3.8.2)", "8.0.57"), catalog), "WeChat (PKC 0.7.0 MiYou 3.8.3)")
    }

    func testEqualCandidatesGoToTheFirstListed() throws {
        let catalog = entries([("Husk (3.5)", "2.0"), ("Husk (v3.5)", "2.0")])
        XCTAssertEqual(offer(installed("Husk (3.4)", "2.0"), catalog), "Husk (3.5)")
        XCTAssertEqual(offer(installed("Husk (3.4)", "1.0"), catalog.reversed()), "Husk (v3.5)")
    }

    // MARK: What stays exact

    func testAKnownOriginIsNotOfferedAnotherSourcesName() {
        let elsewhere = entries([("Facebook (Plus 1.1.9)", "591.0.0")], from: other)
        XCTAssertNil(offer(installed("Facebook (Plus 1.1.5)", "591.0.0"), entries([("Facebook (Plus 1.1.5)", "591.0.0")]) + elsewhere))
        XCTAssertNil(offer(installed("Facebook (Plus 1.1.5)", "591.0.0"), elsewhere), "nor when its own source is gone")
    }

    func testTheFallbackStillNeedsOneExactName() {
        let unknown = InstalledApp(
            bundleID: id, name: "Facebook", version: "1.0", build: "1", path: URL(fileURLWithPath: "/tmp/A.app"), options: InstallOptions())
        XCTAssertNil(offer(unknown, entries([("Facebook (Plus 1.1.6)", "591.0.0"), ("Facebook (Plus 1.1.5)", "591.0.0")])))
    }

    func testReleasesStaySeparateEntriesInBrowse() throws {
        let apps = ["1.1.5", "1.1.6"].map {
            #"{"name":"Facebook (Plus \#($0))","bundleIdentifier":"com.example.app","versions":[{"version":"591.0.0","downloadURL":"https://cdn.example.com/\#($0).ipa"}]}"#
        }
        let json = #"{"name":"S","apps":[\#(apps.joined(separator: ","))]}"#
        XCTAssertEqual(try SourceParser.parse(data: Data(json.utf8), from: source).apps.count, 2)
    }

    // MARK: What the offer says

    func testANameOnlyOfferShowsTheNamesVersions() throws {
        let facebook = try XCTUnwrap(UpdateChecker.update(
            for: installed("Facebook (Plus 1.1.5)", "591.0.0"), in: entries([("Facebook (Plus 1.1.6)", "591.0.0")])))
        XCTAssertTrue(facebook.isSameAppVersion)
        XCTAssertEqual([facebook.fromText, facebook.toText], ["1.1.5", "1.1.6"])

        let wechat = try XCTUnwrap(UpdateChecker.update(
            for: installed("WeChat (PKC 0.7.0 MiYou 3.8.2)", "8.0.57"), in: entries([("WeChat (PKC 0.7.0 MiYou 3.8.3)", "8.0.57")])))
        XCTAssertEqual([wechat.fromText, wechat.toText], ["3.8.2", "3.8.3"], "only the numbers that changed")

        let rebuilt = try XCTUnwrap(UpdateChecker.update(
            for: installed("Facebook (Plus 1.1.5)", "591.0.0", build: "4"), in: entries([("Facebook (Plus 1.1.6)", "591.0.0")], build: "5")))
        XCTAssertEqual([rebuilt.fromText, rebuilt.toText], ["1.1.5", "1.1.6"], "a newer build of the same version too")

        let newer = try XCTUnwrap(UpdateChecker.update(
            for: installed("Facebook (Plus 1.1.2)", "590.1.0"), in: entries([("Facebook (Plus 1.1.6)", "591.0.0")])))
        XCTAssertFalse(newer.isSameAppVersion)
        XCTAssertEqual([newer.fromText, newer.toText], ["590.1.0", "591.0.0"])
    }
}
