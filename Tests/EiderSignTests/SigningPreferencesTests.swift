import XCTest
@testable import EiderSign

final class SigningPreferencesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "eider-sign-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
    }

    func testAFreshStoreIsTheDefaults() {
        let preferences = SigningPreferencesStore(defaults: defaults).load()
        XCTAssertEqual(preferences, SigningPreferences())
        XCTAssertTrue(preferences.redirectAppGroups, "on by default: it only acts when the profile cannot grant the groups")
        XCTAssertFalse(preferences.hasCustomDefaults)
    }

    func testTheLastChoicesComeBack() {
        let store = SigningPreferencesStore(defaults: defaults)
        var chosen = SigningPreferences()
        chosen.certificateID = UUID()
        chosen.deleteIPAAfterInstall = true
        chosen.appearance = .dark
        chosen.minimumOSVersion = "15.0"
        chosen.enableFileSharing = true
        chosen.enableProMotion = true
        chosen.injectionFiles = ["Tweak.dylib"]
        chosen.injectionPath = .rpath
        chosen.redirectAppGroups = false
        chosen.removeFiles = ["SC_Info"]
        chosen.displayNameReplacements = ["Old": "New"]
        chosen.remember(.init(bundleIdentifier: "com.mine.app", displayName: "Mine"), forApp: "com.vendor.app")

        store.save(chosen)

        XCTAssertEqual(SigningPreferencesStore(defaults: defaults).load(), chosen)
        XCTAssertTrue(chosen.hasCustomDefaults)
    }

    func testPerAppOverridesAreKeptByTheOriginalIdAndBlankOnesForgotten() {
        var preferences = SigningPreferences()
        preferences.remember(.init(bundleIdentifier: " com.mine.app ", displayName: "", version: "2"), forApp: "com.vendor.app")
        XCTAssertEqual(preferences.appOverrides["com.vendor.app"], .init(bundleIdentifier: "com.mine.app", version: "2"))
        preferences.remember(.init(bundleIdentifier: " ", displayName: ""), forApp: "com.vendor.app")
        XCTAssertNil(preferences.appOverrides["com.vendor.app"])
    }

    func testResetKeepsTheCertificateAndPerAppOverrides() {
        var preferences = SigningPreferences()
        let certificate = UUID()
        preferences.certificateID = certificate
        preferences.enableGameMode = true
        preferences.remember(.init(displayName: "Mine"), forApp: "com.vendor.app")

        let reset = preferences.resettingDefaults()

        XCTAssertFalse(reset.enableGameMode)
        XCTAssertEqual(reset.certificateID, certificate)
        XCTAssertEqual(reset.appOverrides["com.vendor.app"]?.displayName, "Mine")
        XCTAssertFalse(reset.hasCustomDefaults)
    }

    /// A version that adds a key must still read what an older one saved,
    /// and one unreadable value must not cost the rest.
    func testOlderOrDamagedPreferencesKeepWhatTheyCan() throws {
        let json = #"{"enableFileSharing": true, "injectionPath": "somethingNew", "appearance": "Dark"}"#
        let preferences = try JSONDecoder().decode(SigningPreferences.self, from: Data(json.utf8))
        XCTAssertTrue(preferences.enableFileSharing)
        XCTAssertEqual(preferences.appearance, .dark)
        XCTAssertEqual(preferences.injectionPath, .executablePath)
        XCTAssertTrue(preferences.redirectAppGroups)

        defaults.set(Data("not json".utf8), forKey: SigningPreferencesStore.defaultKey)
        XCTAssertEqual(SigningPreferencesStore(defaults: defaults).load(), SigningPreferences())
    }

    func testBecomesTheSigningOptions() {
        var preferences = SigningPreferences()
        preferences.appearance = .light
        preferences.minimumOSVersion = " "
        preferences.injectionFiles = ["Tweak.dylib", "Kit.framework"]
        preferences.customEntitlementsFile = "app.entitlements"
        preferences.removeExtensions = true
        let injections = URL(fileURLWithPath: "/tmp/injections")
        let entitlements = URL(fileURLWithPath: "/tmp/entitlements")
        let library = URL(fileURLWithPath: "/tmp/libEiderGroups.dylib")

        let options = preferences.signingOptions(
            overrides: .init(bundleIdentifier: "com.mine.app", displayName: " "),
            injectionFolder: injections, entitlementsFolder: entitlements, appGroupRedirectLibrary: library)

        XCTAssertEqual(options.bundleIdentifier, "com.mine.app")
        XCTAssertNil(options.displayName)
        XCTAssertNil(options.minimumOSVersion)
        XCTAssertEqual(options.appearance, .light)
        XCTAssertEqual(options.injectLibraries, [injections.appendingPathComponent("Tweak.dylib"), injections.appendingPathComponent("Kit.framework")])
        XCTAssertEqual(options.customEntitlements, entitlements.appendingPathComponent("app.entitlements"))
        XCTAssertTrue(options.removeExtensions)
        XCTAssertTrue(options.redirectAppGroups)
        XCTAssertEqual(options.appGroupRedirectLibrary, library)

        preferences.redirectAppGroups = false
        let without = preferences.signingOptions(
            overrides: .init(), injectionFolder: injections, entitlementsFolder: entitlements, appGroupRedirectLibrary: library)
        XCTAssertNil(without.appGroupRedirectLibrary)
    }
}
