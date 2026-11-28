import XCTest
@testable import EiderSign

final class InfoPlistEditsTests: XCTestCase {
    private let original: [String: Any] = [
        "CFBundleIdentifier": "com.old.app",
        "CFBundleDisplayName": "Old",
        "CFBundleName": "Old",
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "1.0",
        "MinimumOSVersion": "16.0",
        "UISupportedDevices": ["iPhone17,1"],
        "CFBundleURLTypes": [["CFBundleURLSchemes": ["old"]]],
        "UIUserInterfaceStyle": "Light",
    ]

    func testNoOptionsChangeNothing() {
        var info = original
        InfoPlistEdits.applyToMain(&info, options: SigningOptions())
        XCTAssertEqual(NSDictionary(dictionary: info), NSDictionary(dictionary: original))
    }

    func testEveryMainOverrideAndToggle() {
        var options = SigningOptions(
            bundleIdentifier: "com.new.app", displayName: "New", version: "2.0",
            removeSupportedDevices: true, enableFileSharing: true, removeURLSchemes: true)
        options.minimumOSVersion = "15.0"
        options.appearance = .dark
        options.enableProMotion = true
        options.enableGameMode = true
        options.requiresFullScreen = true
        var info = original

        InfoPlistEdits.applyToMain(&info, options: options)

        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "com.new.app")
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "New")
        XCTAssertEqual(info["CFBundleName"] as? String, "New")
        XCTAssertEqual(info["CFBundleVersion"] as? String, "2.0")
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, "2.0")
        XCTAssertEqual(info["MinimumOSVersion"] as? String, "15.0")
        XCTAssertEqual(info["UIUserInterfaceStyle"] as? String, "Dark")
        for key in ["UIFileSharingEnabled", "UISupportsDocumentBrowser", "LSSupportsOpeningDocumentsInPlace",
                    "CADisableMinimumFrameDurationOnPhone", "GCSupportsGameMode", "UIRequiresFullScreen"] {
            XCTAssertEqual(info[key] as? Bool, true, key)
        }
        XCTAssertNil(info["UISupportedDevices"])
        XCTAssertNil(info["CFBundleURLTypes"])
    }

    func testBlankOverridesKeepTheAppsValues() {
        var options = SigningOptions(bundleIdentifier: "  ", displayName: "", version: " ")
        options.minimumOSVersion = ""
        var info = original
        InfoPlistEdits.applyToMain(&info, options: options)
        XCTAssertEqual(NSDictionary(dictionary: info), NSDictionary(dictionary: original))
    }

    func testAutomaticAppearanceOverridesAPinnedOne() {
        var options = SigningOptions()
        options.appearance = .automatic
        var info = original
        InfoPlistEdits.applyToMain(&info, options: options)
        XCTAssertEqual(info["UIUserInterfaceStyle"] as? String, "Automatic")
    }

    func testNestedIdentifiersFollowTheOldPrefixOnly() {
        let options = SigningOptions(bundleIdentifier: "com.new.app")
        XCTAssertEqual(InfoPlistEdits.renamed("com.old.app.widget", mainIdentifier: "com.old.app", options: options), "com.new.app.widget")
        XCTAssertEqual(InfoPlistEdits.renamed("com.old.app", mainIdentifier: "com.old.app", options: options), "com.new.app")
        // Shares letters but not the prefix plus a dot: kept.
        XCTAssertEqual(InfoPlistEdits.renamed("com.old.apple.widget", mainIdentifier: "com.old.app", options: options), "com.old.apple.widget")
        XCTAssertEqual(InfoPlistEdits.renamed("org.other.widget", mainIdentifier: "com.old.app", options: options), "org.other.widget")
    }

    /// zsign's replace-anywhere rule turned com.a.widget into com.a.b.b.widget
    /// when the new id contained the old one.
    func testANewIdentifierContainingTheOldOneIsAppliedOnce() {
        let options = SigningOptions(bundleIdentifier: "com.a.b")
        XCTAssertEqual(InfoPlistEdits.renamed("com.a.widget", mainIdentifier: "com.a", options: options), "com.a.b.widget")
    }

    func testExactReplacementsWinOverThePrefixRule() {
        var options = SigningOptions(bundleIdentifier: "com.new.app")
        options.bundleIdentifierReplacements = ["com.old.app.widget": "com.mine.widget", "org.other.share": "com.mine.share"]
        XCTAssertEqual(InfoPlistEdits.renamed("com.old.app.widget", mainIdentifier: "com.old.app", options: options), "com.mine.widget")
        XCTAssertEqual(InfoPlistEdits.renamed("org.other.share", mainIdentifier: "com.old.app", options: options), "com.mine.share")
    }

    func testNestedWatchKeysFollowTheRename() {
        let options = SigningOptions(bundleIdentifier: "com.new.app")
        var info: [String: Any] = [
            "CFBundleIdentifier": "com.old.app.watchkitapp",
            "WKCompanionAppBundleIdentifier": "com.old.app",
            "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "com.old.app.watchkitapp"]],
        ]
        InfoPlistEdits.applyToNested(&info, mainIdentifier: "com.old.app", options: options)
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "com.new.app.watchkitapp")
        XCTAssertEqual(info["WKCompanionAppBundleIdentifier"] as? String, "com.new.app")
        let attributes = (info["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        XCTAssertEqual(attributes?["WKAppBundleIdentifier"] as? String, "com.new.app.watchkitapp")
    }

    func testDisplayNameReplacementsApplyToEveryBundleAndTheOverrideWins() {
        var options = SigningOptions()
        options.displayNameReplacements = ["Old": "Mapped", "Widget": "My Widget"]
        var nested: [String: Any] = ["CFBundleIdentifier": "com.old.app.widget", "CFBundleDisplayName": "Widget"]
        InfoPlistEdits.applyToNested(&nested, mainIdentifier: "com.old.app", options: options)
        XCTAssertEqual(nested["CFBundleDisplayName"] as? String, "My Widget")

        var main = original
        InfoPlistEdits.applyToMain(&main, options: options)
        XCTAssertEqual(main["CFBundleDisplayName"] as? String, "Mapped")
        options.displayName = "Chosen"
        main = original
        InfoPlistEdits.applyToMain(&main, options: options)
        XCTAssertEqual(main["CFBundleDisplayName"] as? String, "Chosen")
    }

    func testRemovesOnlyTheLocalizedNames() {
        var strings: [String: Any] = ["CFBundleDisplayName": "Ancien", "CFBundleName": "Ancien", "NSCameraUsageDescription": "Photos"]
        XCTAssertTrue(InfoPlistEdits.removeLocalizedNames(from: &strings))
        XCTAssertEqual(strings.keys.sorted(), ["NSCameraUsageDescription"])
        XCTAssertFalse(InfoPlistEdits.removeLocalizedNames(from: &strings))
    }

    func testOSVersions() {
        for good in ["15", "15.0", "17.4.1"] { XCTAssertTrue(InfoPlistEdits.isValidOSVersion(good), good) }
        for bad in ["", "15.", ".1", "15.0.1.2", "fifteen", "15,0", "1 5"] { XCTAssertFalse(InfoPlistEdits.isValidOSVersion(bad), bad) }
    }

    func testPathsToRemoveStayInsideTheApp() {
        XCTAssertEqual(AppBundle.safeRelativePath("Frameworks/Ads.framework/"), "Frameworks/Ads.framework")
        XCTAssertEqual(AppBundle.safeRelativePath("./SC_Info"), "SC_Info")
        for bad in ["", "/etc/hosts", "../Other.app", "Frameworks/../../x", "a//b", "."] {
            XCTAssertNil(AppBundle.safeRelativePath(bad), bad)
        }
    }
}

final class EntitlementsMergeTests: XCTestCase {
    private let profile: [String: PlistValue] = [
        "application-identifier": .string("TEAM.*"),
        "com.apple.developer.team-identifier": .string("TEAM"),
        "get-task-allow": .bool(true),
        "keychain-access-groups": .array([.string("TEAM.*")]),
        "com.apple.developer.kernel.increased-memory-limit": .bool(false),
        "aps-environment": .string("development"),
    ]

    func testKeepsWhatTheProfileGrantsAndNamesTheRest() {
        let custom: [String: PlistValue] = [
            "get-task-allow": .bool(false),
            "keychain-access-groups": .array([.string("TEAM.com.example.shared"), .string("OTHER.com.example")]),
            "com.apple.developer.kernel.increased-memory-limit": .bool(true),
            "com.apple.security.application-groups": .array([.string("group.com.example")]),
            "aps-environment": .string("production"),
            "application-identifier": .string("TEAM.com.forged"),
        ]
        let merge = Entitlements.merge(custom: custom, over: profile)

        XCTAssertEqual(merge.entitlements["get-task-allow"], .bool(false), "asking for less is allowed")
        XCTAssertEqual(merge.entitlements["keychain-access-groups"], .array([.string("TEAM.com.example.shared")]))
        XCTAssertEqual(merge.entitlements["com.apple.developer.kernel.increased-memory-limit"], .bool(false))
        XCTAssertNil(merge.entitlements["com.apple.security.application-groups"])
        XCTAssertEqual(merge.entitlements["aps-environment"], .string("development"))
        XCTAssertEqual(merge.entitlements["application-identifier"], .string("TEAM.*"))
        XCTAssertEqual(merge.refusedKeys, [
            "application-identifier", "aps-environment", "com.apple.developer.kernel.increased-memory-limit",
            "com.apple.security.application-groups", "keychain-access-groups",
        ])
    }

    func testAnEmptyFileSignsTheProfilesOwn() {
        let merge = Entitlements.merge(custom: [:], over: profile)
        XCTAssertEqual(merge.entitlements, profile)
        XCTAssertEqual(merge.refusedKeys, [])
    }

    func testAppGroupsAWildcardProfileCannotGrant() {
        let declared = ["group.app.ish.iSH", "group.com.example.shared"]
        XCTAssertEqual(Entitlements.ungrantedAppGroups(declared, profile: profile), declared)
        var explicit = profile
        explicit["com.apple.security.application-groups"] = .array([.string("group.com.example.shared")])
        XCTAssertEqual(Entitlements.ungrantedAppGroups(declared, profile: explicit), ["group.app.ish.iSH"])
    }
}
