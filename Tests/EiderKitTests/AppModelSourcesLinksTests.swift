import Foundation
import XCTest
@testable import EiderKit

@MainActor
final class AppModelSourcesLinksTests: XCTestCase {
    private typealias F = AppModelFixtures

    private func twoSources() throws -> (AppModel, FakeFetch) {
        let fake = FakeFetch()
        fake.set(F.sourceA, json: F.altStore(name: "A", apps: [("com.a", "App A", "Dev", ["1"])]))
        fake.set(F.sourceB, json: F.altStore(name: "B", apps: [("com.b", "App B", "Dev", ["1"]), ("com.c", "App C", "Dev", ["1"])]))
        return (try F.liveModel(fetch: fake).model, fake)
    }

    // MARK: Sources

    func testAddingFromTheTextFieldFetchesOnceSelectsTheSourceAndClearsTheField() async throws {
        let (model, fake) = try twoSources()
        model.newSourceText = "  \(F.sourceA.absoluteString)  "
        await model.addSourceFromText()

        XCTAssertEqual(model.sources.map(\.name), ["A"])
        XCTAssertEqual(model.sources.first?.apps.count, 1)
        XCTAssertEqual(model.selectedSource?.url, F.sourceA)
        XCTAssertEqual(model.newSourceText, "")
        XCTAssertEqual(fake.count(F.sourceA), 1)
        XCTAssertNil(model.errorMessage)
    }

    func testABadAddressOrAFailingFetchShowsAnErrorWithItsCodeAndAddsNothing() async throws {
        let (model, _) = try twoSources()
        model.newSourceText = "not a url"
        await model.addSourceFromText()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.sources.isEmpty)

        model.errorMessage = nil
        model.newSourceText = "https://nowhere.example.com/source.json"
        await model.addSourceFromText()
        XCTAssertTrue(try XCTUnwrap(model.errorMessage).contains("catalog."), "the stable code is shown")
        XCTAssertEqual(model.newSourceText, "https://nowhere.example.com/source.json", "the text stays for a correction")
        XCTAssertTrue(model.sources.isEmpty)
    }

    func testRemovingASourceDropsItsAppsAndAnyFilterOnIt() async throws {
        let (model, _) = try twoSources()
        await model.addSource(F.sourceA)
        await model.addSource(F.sourceB)
        XCTAssertEqual(model.catalog.count, 3)
        model.filter.source = F.sourceB

        await model.removeSource(try XCTUnwrap(model.sources.first { $0.url == F.sourceB }))
        XCTAssertEqual(model.sources.map(\.url), [F.sourceA])
        XCTAssertEqual(model.catalog.map(\.app.bundleID), ["com.a"])
        XCTAssertNil(model.filter.source)
    }

    func testRefreshAllFetchesEverySourceOnItsOwnAndRecordsWhichOneFailed() async throws {
        let (model, fake) = try twoSources()
        await model.addSource(F.sourceA)
        await model.addSource(F.sourceB)
        fake.set(F.sourceA, json: F.altStore(name: "A", apps: [("com.a", "App A", "Dev", ["2", "1"]), ("com.a2", "More", "Dev", ["1"])]))
        fake.set(F.sourceB, error: CatalogFailure.fetchFailed("the server is down"))

        await model.refreshAllSources()
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.sources.first { $0.url == F.sourceA }?.apps.count, 2, "the good source refreshed")
        XCTAssertEqual(model.sources.first { $0.url == F.sourceB }?.apps.count, 2, "the failed one kept its saved copy")
        XCTAssertEqual(Set(model.refreshFailures.keys), [F.sourceB])
        XCTAssertTrue(try XCTUnwrap(model.refreshFailures[F.sourceB]).contains("the server is down"))
    }

    func testReloadingNeverTouchesTheNetwork() async throws {
        let (model, fake) = try twoSources()
        await model.addSource(F.sourceA)
        let before = fake.count(F.sourceA)
        await model.reload()
        await model.reload()
        XCTAssertEqual(fake.count(F.sourceA), before)
    }

    // MARK: Deep links

    func testASourceLinkOnlyAsksAndShowsTheFullAddressNothingIsAddedUntilConfirmed() async throws {
        let (model, fake) = try twoSources()
        let link = URL(string: "eider://source/\(F.sourceA.absoluteString)")!
        model.handleOpened([link])

        XCTAssertEqual(model.pendingLink, .addSource(F.sourceA))
        XCTAssertEqual(model.pendingLink?.url.absoluteString, F.sourceA.absoluteString, "the whole address is what the sheet shows")
        XCTAssertEqual(fake.count(F.sourceA), 0, "no request before the person agrees")
        XCTAssertTrue(model.sources.isEmpty)

        model.dismissPendingLink()
        XCTAssertNil(model.pendingLink)
        XCTAssertEqual(fake.count(F.sourceA), 0)
        XCTAssertTrue(model.sources.isEmpty)

        model.handleOpened([link])
        await model.confirmPendingLink()
        XCTAssertEqual(model.sources.map(\.url), [F.sourceA])
        XCTAssertEqual(model.selection, .sources)
    }

    func testAnInstallLinkStillNeedsTheOptionsSheetAfterConfirmation() async throws {
        let (model, _) = try twoSources()
        let target = "https://cdn.example.com/get/app.ipa?token=abc#frag"
        model.handleDeepLink(URL(string: "eider://install/\(target)")!)
        XCTAssertEqual(model.pendingLink, .install(URL(string: target)!))
        XCTAssertNil(model.pendingInstall)
        XCTAssertTrue(model.activity.items.isEmpty)

        await model.confirmPendingLink()
        XCTAssertNil(model.pendingLink)
        XCTAssertEqual(model.pendingInstall?.request, .url(URL(string: target)!))
        XCTAssertTrue(model.activity.items.isEmpty, "nothing runs until the options sheet is confirmed")
    }

    func testUnusableLinksAreRefusedWithTheAddressShown() async throws {
        let (model, _) = try twoSources()
        for bad in ["eider://source/file:///etc/passwd", "eider://install/ftp://example.com/a.ipa", "eider://other/https://x.example.com/", "eider://source/http://evil.example.com/s.json"] {
            model.errorMessage = nil
            model.handleDeepLink(URL(string: bad)!)
            XCTAssertNil(model.pendingLink, bad)
            XCTAssertTrue(try XCTUnwrap(model.errorMessage, bad).contains(bad), bad)
        }
    }

    // MARK: Settings and the update check

    func testTheDefaultInstallLocationIsApplicationsAndPersistsInSettingsJSONUnderTheHome() async throws {
        let paths = try CatalogFixtures.temporaryHome()
        let first = AppModel(paths: paths, backend: StubBackend())
        XCTAssertEqual(first.settings.defaultInstallLocation.path, "/Applications")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AppSettings.file(in: paths).path), "defaults are not written until changed")

        first.setDefaultInstallLocation(URL(fileURLWithPath: "/tmp/My Apps", isDirectory: true))
        XCTAssertEqual(AppSettings.file(in: paths).deletingLastPathComponent().path, paths.home.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.home.appendingPathComponent("settings.json").path))

        let second = AppModel(paths: paths, backend: StubBackend())
        XCTAssertEqual(second.settings.defaultInstallLocation.path, "/tmp/My Apps")
    }

    func testACorruptSettingsFileFallsBackToTheDefaults() throws {
        let paths = try CatalogFixtures.temporaryHome()
        try Data("{ not json".utf8).write(to: AppSettings.file(in: paths))
        XCTAssertEqual(AppSettings.load(from: paths), AppSettings())
    }

    /// One release as GitHub's release list gives it.
    private func release(_ tag: String, prerelease: Bool = true, draft: Bool = false,
                         url: String? = nil, assets: String = "[]") -> String {
        let link = url ?? "https://github.com/ayush5harma/eider/releases/tag/\(tag)"
        return #"{"tag_name":"\#(tag)","html_url":"\#(link)","prerelease":\#(prerelease),"draft":\#(draft),"assets":\#(assets)}"#
    }

    /// One uploaded file as GitHub's release list gives it.
    private func asset(_ name: String, digest: String? = "sha256:" + String(repeating: "ab", count: 32),
                       url: String? = nil) -> String {
        let link = url ?? "https://github.com/ayush5harma/eider/releases/download/v0.2.0/\(name)"
        let digestJSON = digest.map { #""\#($0)""# } ?? "null"
        return #"{"name":"\#(name)","size":6685165,"digest":\#(digestJSON),"browser_download_url":"\#(link)"}"#
    }

    /// The updater only gets an archive it can check: the app zip by its exact
    /// name, on github.com, with the SHA-256 GitHub recorded.
    func testTheUpdateCheckCarriesTheAppArchiveOnlyWhenItCanBeChecked() async throws {
        let calls = FakeFetch()
        func download(_ assets: [String]) async -> AppUpdateAsset? {
            calls.set(ReleaseCheck.releasesURL, json: "[" + release("v0.2.0", assets: "[" + assets.joined(separator: ",") + "]") + "]")
            guard case .newer(_, _, let download) = await ReleaseCheck(fetch: calls.fetch, current: "0.1.0").run() else {
                XCTFail("expected a newer release")
                return nil
            }
            return download
        }
        let hex = String(repeating: "ab", count: 32)
        let found = await download([asset("eider-0.2.0-macos-arm64.tar.gz"), asset("Eider-iOS-0.2.0.ipa"), asset("Eider-0.2.0.zip")])
        XCTAssertEqual(found, AppUpdateAsset(
            url: URL(string: "https://github.com/ayush5harma/eider/releases/download/v0.2.0/Eider-0.2.0.zip")!, sha256: hex, size: 6685165))
        let noDigest = await download([asset("Eider-0.2.0.zip", digest: nil)])
        XCTAssertNil(noDigest, "no checksum, nothing to check the download against")
        let shortDigest = await download([asset("Eider-0.2.0.zip", digest: "sha256:abcd")])
        XCTAssertNil(shortDigest)
        let otherAlgorithm = await download([asset("Eider-0.2.0.zip", digest: "md5:" + hex)])
        XCTAssertNil(otherAlgorithm)
        let elsewhere = await download([asset("Eider-0.2.0.zip", url: "https://evil.example.com/Eider-0.2.0.zip")])
        XCTAssertNil(elsewhere, "an archive off GitHub is not offered")
        let otherVersion = await download([asset("Eider-0.1.9.zip")])
        XCTAssertNil(otherVersion, "only the archive named for the release's own version")
        let none = await download([])
        XCTAssertNil(none)
    }

    func testTheUpdateCheckAsksOnceAndReportsNewerOrCurrent() async throws {
        let calls = FakeFetch()
        func check(_ releases: [String], current: String = "0.1.0") async -> ReleaseCheckState {
            calls.set(ReleaseCheck.releasesURL, json: "[" + releases.joined(separator: ",") + "]")
            return await ReleaseCheck(fetch: calls.fetch, current: current).run()
        }
        let newer = await check([release("v0.2.0")])
        XCTAssertEqual(newer, .newer(version: "0.2.0", url: URL(string: "https://github.com/ayush5harma/eider/releases/tag/v0.2.0")!, download: nil))
        let same = await check([release("v0.1.0")])
        XCTAssertEqual(same, .upToDate(current: "0.1.0"))
        let elsewhere = await check([release("v9.0.0", url: "https://evil.example.com/x")])
        guard case .failed = elsewhere else { return XCTFail("a link off GitHub must be refused, got \(elsewhere)") }
        let garbage = await check(["<html>"])
        guard case .failed = garbage else { return XCTFail("expected a failure, got \(garbage)") }
        XCTAssertEqual(calls.count(ReleaseCheck.releasesURL), 4, "one request per check")
    }

    /// Every Eider release so far is a GitHub pre-release, which `releases/latest`
    /// never returns: 0.1.13 was told it was up to date with 0.1.14 out.
    func testTheUpdateCheckOffersPreReleasesAndTheHighestVersion() async throws {
        let calls = FakeFetch()
        func check(_ releases: [String], current: String) async -> ReleaseCheckState {
            calls.set(ReleaseCheck.releasesURL, json: "[" + releases.joined(separator: ",") + "]")
            return await ReleaseCheck(fetch: calls.fetch, current: current).run()
        }
        let preRelease = await check([release("v0.1.14"), release("v0.1.13")], current: "0.1.13")
        XCTAssertEqual(preRelease, .newer(version: "0.1.14", url: URL(string: "https://github.com/ayush5harma/eider/releases/tag/v0.1.14")!, download: nil))

        // The list is ordered by creation date, not version, and holds other tags
        // (the idevice library's) that are not app versions.
        let mixed = await check([release("idevice-c8fff6d-2"), release("v0.1.9"), release("v0.1.14", prerelease: false),
                                 release("v0.1.10")], current: "0.1.13")
        XCTAssertEqual(mixed, .newer(version: "0.1.14", url: URL(string: "https://github.com/ayush5harma/eider/releases/tag/v0.1.14")!, download: nil))

        let draftOnly = await check([release("v0.2.0", draft: true), release("v0.1.13")], current: "0.1.13")
        XCTAssertEqual(draftOnly, .upToDate(current: "0.1.13"), "a draft is not published")

        let none = await check([], current: "0.1.13")
        XCTAssertEqual(none, .upToDate(current: "0.1.13"))

        let ahead = await check([release("v0.1.13")], current: "0.1.14")
        XCTAssertEqual(ahead, .upToDate(current: "0.1.14"), "a build newer than every release is current")
    }

    func testChooseCheckForUpdatesSetsTheStateAndNoCheckHappensAtStartup() async throws {
        let calls = FakeFetch()
        calls.set(ReleaseCheck.releasesURL, json: "[" + release("v0.1.0") + "]")
        let (model, _) = try F.liveModel(fetch: FakeFetch(), release: ReleaseCheck(fetch: calls.fetch))
        await model.reload()
        XCTAssertEqual(calls.count(ReleaseCheck.releasesURL), 0)
        XCTAssertEqual(model.releaseCheck, .idle)

        await model.checkForUpdates()
        XCTAssertEqual(model.releaseCheck, .upToDate(current: EiderVersion.current))
        XCTAssertEqual(calls.count(ReleaseCheck.releasesURL), 1)
    }
}
