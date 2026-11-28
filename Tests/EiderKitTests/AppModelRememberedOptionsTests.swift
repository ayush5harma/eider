import XCTest
@testable import EiderKit

@MainActor
final class AppModelRememberedOptionsTests: XCTestCase {
    private let ipa = URL(fileURLWithPath: "/tmp/Thing.ipa")

    func testTheNextSheetStartsFromTheLastConfirmedChoices() async throws {
        let paths = try CatalogFixtures.temporaryHome()
        let dylib = paths.home.appendingPathComponent("tweak.dylib")
        try Data("x".utf8).write(to: dylib)
        let model = AppModel(paths: paths, backend: StubBackend { _, _, _ in nil })

        XCTAssertTrue(model.handleFiles([ipa]))
        var pending = try XCTUnwrap(model.pendingInstall)
        XCTAssertEqual(pending.draft.remembered, RememberedInstallOptions(), "the first sheet has Eider's defaults")
        pending.draft.macIdiom = true
        pending.draft.keychainShim = false
        pending.draft.removeExtensions = true
        pending.draft.resetData = true
        pending.draft.displayName = "Mine"
        pending.draft.extraDylibs = [dylib]
        pending.draft.interfaceScale = .percent85
        model.pendingInstall = pending
        model.confirmPendingInstall()
        await model.activity.waitUntilFinished(model.activity.items[0].id)

        // A new model reads the settings file, as after a relaunch.
        let relaunched = AppModel(paths: paths, backend: StubBackend { _, _, _ in nil })
        XCTAssertTrue(relaunched.handleFiles([ipa]))
        let next = try XCTUnwrap(relaunched.pendingInstall).draft
        XCTAssertTrue(next.macIdiom)
        XCTAssertFalse(next.keychainShim)
        XCTAssertTrue(next.removeExtensions)
        XCTAssertEqual(next.extraDylibs, [dylib])
        XCTAssertEqual(next.interfaceScale, .percent85)
        XCTAssertFalse(next.resetData, "a destructive one-off is never carried over")
        XCTAssertEqual(next.displayName, "", "names belong to one app")
    }

    func testDylibsThatAreGoneAreLeftOut() {
        var remembered = RememberedInstallOptions()
        remembered.extraDylibs = [URL(fileURLWithPath: "/nonexistent/eider-\(UUID().uuidString).dylib")]
        let draft = InstallOptionsDraft(destination: URL(fileURLWithPath: "/tmp/Apps"), remembered: remembered)
        XCTAssertEqual(draft.extraDylibs, [])
    }

    func testForgettingReturnsToTheDefaults() throws {
        let paths = try CatalogFixtures.temporaryHome()
        let model = AppModel(paths: paths, backend: StubBackend())
        var options = RememberedInstallOptions()
        options.macIdiom = true
        model.rememberInstallOptions(options)
        XCTAssertEqual(AppSettings.load(from: paths).lastInstallOptions, options)

        model.forgetInstallOptions()

        XCTAssertNil(AppSettings.load(from: paths).lastInstallOptions)
        XCTAssertTrue(model.handleFiles([ipa]))
        XCTAssertFalse(try XCTUnwrap(model.pendingInstall).draft.macIdiom)
    }

    /// A settings file from before this change, and one whose remembered
    /// options hold a value this version cannot read, keep the install location.
    func testOlderAndPartlyUnreadableSettingsStillLoad() throws {
        let paths = try CatalogFixtures.temporaryHome()
        try paths.ensure()
        let file = AppSettings.file(in: paths)
        try #"{"defaultInstallLocation": "file:///tmp/Mine/"}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(AppSettings.load(from: paths).lastInstallOptions)
        XCTAssertEqual(AppSettings.load(from: paths).defaultInstallLocation.path, "/tmp/Mine")

        try #"{"defaultInstallLocation": "file:///tmp/Mine/", "lastInstallOptions": {"macIdiom": true, "interfaceScale": "fromTheFuture"}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        let settings = AppSettings.load(from: paths)
        XCTAssertEqual(settings.defaultInstallLocation.path, "/tmp/Mine")
        XCTAssertEqual(settings.lastInstallOptions?.macIdiom, true)
        XCTAssertEqual(settings.lastInstallOptions?.interfaceScale, InterfaceScale.newInstallDefault)
    }
}
