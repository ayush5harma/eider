import XCTest
@testable import EiderSign

/// The options that change files and load commands, on the probe app.
final class SigningOptionsTests: XCTestCase {
    private var material: TestMaterial!

    override func setUpWithError() throws {
        material = try TestMaterial()
    }

    override func tearDown() {
        material = nil
    }

    private func certificate(appID: String = "\(TestMaterial.team).*") throws -> SigningCertificate {
        let identity = try material.makeIdentity(appID: appID)
        return try SigningCertificate(p12: identity.p12, password: TestMaterial.password, provisioningProfile: identity.profile)
    }

    // MARK: Injection

    func testInjectsADylibAndAFrameworkIntoTheAppAndItsExtensions() async throws {
        let app = try ProbeApp.build(in: material.directory)
        var options = SigningOptions()
        options.injectLibraries = [try buildDylib("Tweak.dylib"), try buildFramework("Kit")]
        options.injectIntoExtensions = true

        let report = try await Signer.sign(appAt: app, certificate: certificate(), options: options)

        let main = try MachOFile(url: app.appendingPathComponent("Probe")).dylibs
        XCTAssertTrue(main.contains("@executable_path/Frameworks/Tweak.dylib"), "\(main)")
        XCTAssertTrue(main.contains("@executable_path/Frameworks/Kit.framework/Kit"), "\(main)")
        XCTAssertEqual(report.injectedLoadPaths, ["@executable_path/Frameworks/Tweak.dylib", "@executable_path/Frameworks/Kit.framework/Kit"])
        let widget = try MachOFile(url: app.appendingPathComponent("PlugIns/Widget.appex/Widget")).dylibs
        XCTAssertTrue(widget.contains("@executable_path/../../Frameworks/Tweak.dylib"), "\(widget)")
        // Copied in and signed with the rest: the linker's ad hoc signature is gone.
        let details = try material.run("/usr/bin/codesign", ["-dvvv", app.appendingPathComponent("Frameworks/Tweak.dylib").path])
        XCTAssertFalse(details.contains("Signature=adhoc"), details)
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Frameworks/Kit.framework/Kit").path))
        XCTAssertEqual(report.warnings, [])
    }

    func testRPathInjectionAndExtensionsLeftAlone() async throws {
        let app = try ProbeApp.build(in: material.directory)
        var options = SigningOptions()
        options.injectLibraries = [try buildDylib("Tweak.dylib")]
        options.injectionPath = .rpath

        let report = try await Signer.sign(appAt: app, certificate: certificate(), options: options)

        XCTAssertTrue(try MachOFile(url: app.appendingPathComponent("Probe")).dylibs.contains("@rpath/Tweak.dylib"))
        XCTAssertFalse(try MachOFile(url: app.appendingPathComponent("PlugIns/Widget.appex/Widget")).dylibs.contains { $0.contains("Tweak") })
        XCTAssertEqual(report.warnings, [], "the probe has @executable_path/Frameworks as a run path")
    }

    func testRemovesInjectedLibrariesButNotTheSwiftRuntime() async throws {
        let app = try ProbeApp.build(in: material.directory)
        let executable = app.appendingPathComponent("Probe")
        try Injector.addLoadCommand("@rpath/libswiftCore.dylib", to: executable)
        try Injector.addLoadCommand("@executable_path/Frameworks/Old.dylib", to: executable)
        try FileManager.default.copyItem(at: try buildDylib("Old.dylib"), to: app.appendingPathComponent("Frameworks/Old.dylib"))
        var options = SigningOptions()
        options.removeInjectedLibraries = true

        let report = try await Signer.sign(appAt: app, certificate: certificate(), options: options)

        let dylibs = try MachOFile(url: executable).dylibs
        XCTAssertFalse(dylibs.contains("@executable_path/Frameworks/Old.dylib"))
        XCTAssertTrue(dylibs.contains("@rpath/libswiftCore.dylib"))
        XCTAssertTrue(dylibs.contains("/usr/lib/libSystem.B.dylib"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent("Frameworks/Old.dylib").path))
        // The probe's own libEiderProbe.dylib looks the same as a tweak: the
        // option is a heuristic, named as such in the app.
        XCTAssertEqual(report.removedLoadPaths, ["@rpath/libEiderProbe.dylib", "@executable_path/Frameworks/Old.dylib"])
    }

    func testAMissingLibraryRefusesBeforeChangingAnything() async throws {
        let app = try ProbeApp.build(in: material.directory)
        var options = SigningOptions()
        options.removeURLSchemes = true
        options.injectLibraries = [material.url("Gone.dylib")]
        await assertThrows(try await Signer.sign(appAt: app, certificate: certificate(), options: options), .injectionNotFound("Gone.dylib"))
        options.injectLibraries = [material.url("ca.key")]
        await assertThrows(try await Signer.sign(appAt: app, certificate: certificate(), options: options), .unsupportedInjection("ca.key"))
        XCTAssertNotNil(try ProbeApp.info(app)["CFBundleURLTypes"])
    }

    func testAddsALoadCommandToEverySliceOfAFatBinary() throws {
        let thin = try buildDylib("Fat.dylib")
        let arm64e = material.url("Fat-arm64e.dylib")
        try material.run("/usr/bin/xcrun", ["--sdk", "iphoneos", "clang", "-target", "arm64e-apple-ios17.0", "-dynamiclib",
                                            "-o", arm64e.path, material.url("tweak.c").path])
        let fat = material.url("Universal.dylib")
        try material.run("/usr/bin/xcrun", ["lipo", "-create", thin.path, arm64e.path, "-output", fat.path])

        try Injector.addLoadCommand("@executable_path/Frameworks/Extra.dylib", to: fat)

        XCTAssertTrue(try MachOFile(url: fat).dylibs.contains("@executable_path/Frameworks/Extra.dylib"))
        let output = try material.run("/usr/bin/xcrun", ["otool", "-arch", "arm64e", "-L", fat.path])
        XCTAssertTrue(output.contains("@executable_path/Frameworks/Extra.dylib"), output)
    }

    // MARK: Removal

    func testRemovesExtensionsWatchAppFilesAndLocalizedNames() async throws {
        let app = try ProbeApp.build(in: material.directory)
        for folder in ["Watch/Probe Watch.app", "Junk", "fr.lproj"] {
            try FileManager.default.createDirectory(at: app.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try "x".write(to: app.appendingPathComponent("Junk/file.txt"), atomically: true, encoding: .utf8)
        try "\"CFBundleDisplayName\" = \"Sonde\";\n\"NSCameraUsageDescription\" = \"Photos\";\n"
            .write(to: app.appendingPathComponent("fr.lproj/InfoPlist.strings"), atomically: true, encoding: .utf8)
        // An explicit profile cannot sign the widget; with extensions removed it signs the app.
        let explicit = try certificate(appID: "\(TestMaterial.team).\(ProbeApp.bundleIdentifier)")
        var options = SigningOptions()
        options.removeExtensions = true
        options.removeWatchApp = true
        options.removeFiles = ["Junk/", "NotThere"]
        options.removeLocalizedDisplayNames = true

        let report = try await Signer.sign(appAt: app, certificate: explicit, options: options)

        for gone in ["PlugIns", "Watch", "Junk"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent(gone).path), gone)
        }
        let strings = try ProbeApp.plist(app.appendingPathComponent("fr.lproj/InfoPlist.strings"))
        XCTAssertNil(strings["CFBundleDisplayName"])
        XCTAssertEqual(strings["NSCameraUsageDescription"] as? String, "Photos")
        XCTAssertEqual(report.warnings, ["NotThere is not in the app, so there was nothing to remove."])
        let details = try material.run("/usr/bin/codesign", ["-dvvv", app.path])
        XCTAssertTrue(details.contains("Identifier=\(ProbeApp.bundleIdentifier)\n"), details)
    }

    func testRefusesRemovalsThatLeaveTheAppOrBreakIt() async throws {
        let app = try ProbeApp.build(in: material.directory)
        var options = SigningOptions()
        options.removeFiles = ["../Other"]
        await assertThrows(try await Signer.sign(appAt: app, certificate: certificate(), options: options), .invalidPath("../Other"))
        options.removeFiles = ["Probe"]
        await assertThrows(try await Signer.sign(appAt: app, certificate: certificate(), options: options), .cannotRemove("Probe"))
        options.removeFiles = []
        options.minimumOSVersion = "fifteen"
        await assertThrows(try await Signer.sign(appAt: app, certificate: certificate(), options: options), .invalidMinimumOSVersion("fifteen"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Probe").path))
    }

    // MARK: Entitlements and app groups

    func testCustomEntitlementsAreLimitedToTheProfile() async throws {
        let app = try ProbeApp.build(in: material.directory)
        let file = material.url("custom.entitlements")
        try PropertyListSerialization.data(fromPropertyList: [
            "get-task-allow": false,
            "com.apple.security.application-groups": ["group.com.example"],
        ], format: .xml, options: 0).write(to: file)
        var options = SigningOptions()
        options.customEntitlements = file

        let report = try await Signer.sign(appAt: app, certificate: certificate(), options: options)

        let signed = try MachOFile(url: app.appendingPathComponent("Probe")).entitlements
        XCTAssertEqual(signed["get-task-allow"], .bool(false))
        XCTAssertNil(signed["com.apple.security.application-groups"])
        XCTAssertEqual(signed["application-identifier"], .string("\(TestMaterial.team).\(ProbeApp.bundleIdentifier)"))
        XCTAssertEqual(report.warnings, [
            "The profile \"Eider Test Wildcard\" cannot grant com.apple.security.application-groups, so the app was signed without them.",
        ])

        try "not a plist".write(to: file, atomically: true, encoding: .utf8)
        await assertThrows(
            try await Signer.sign(appAt: app, certificate: certificate(), options: options), .unreadableEntitlements("custom.entitlements"))
    }

    func testRedirectsAppGroupsTheProfileCannotGrant() async throws {
        let app = try ProbeApp.build(in: material.directory)
        try declareAppGroups(["group.io.github.ayush5harma.probe"], in: app.appendingPathComponent("Probe"))
        XCTAssertEqual(
            Entitlements.appGroups(try MachOFile(url: app.appendingPathComponent("Probe")).entitlements),
            ["group.io.github.ayush5harma.probe"], "read from the app's own signature")
        var options = SigningOptions()
        options.redirectAppGroups = true
        options.appGroupRedirectLibrary = try buildDylib("libEiderGroups.dylib")

        let report = try await Signer.sign(appAt: app, certificate: certificate(), options: options)

        XCTAssertEqual(report.redirectedAppGroups, ["group.io.github.ayush5harma.probe"])
        XCTAssertTrue(try MachOFile(url: app.appendingPathComponent("Probe")).dylibs.contains("@executable_path/Frameworks/libEiderGroups.dylib"))
        XCTAssertTrue(
            try MachOFile(url: app.appendingPathComponent("PlugIns/Widget.appex/Widget")).dylibs
                .contains("@executable_path/../../Frameworks/libEiderGroups.dylib"),
            "extensions use the groups too")
        XCTAssertEqual(try ProbeApp.info(app)["EiderAppGroups"] as? [String], ["group.io.github.ayush5harma.probe"])
        XCTAssertEqual(try ProbeApp.info(app, "PlugIns/Widget.appex")["EiderAppGroups"] as? [String], ["group.io.github.ayush5harma.probe"])
        XCTAssertEqual(report.warnings, [])
    }

    func testWithoutTheRedirectAppGroupsAreAWarning() async throws {
        let app = try ProbeApp.build(in: material.directory)
        try declareAppGroups(["group.example"], in: app.appendingPathComponent("Probe"))

        let report = try await Signer.sign(appAt: app, certificate: certificate())

        XCTAssertEqual(report.redirectedAppGroups, [])
        XCTAssertEqual(report.warnings, [
            "The app uses app groups the profile cannot grant (group.example), so it may crash at launch. Turn on Redirect App Groups.",
        ])
    }

    func testAnAppWithoutGroupsGetsNoRedirect() async throws {
        let app = try ProbeApp.build(in: material.directory)
        var options = SigningOptions()
        options.redirectAppGroups = true
        options.appGroupRedirectLibrary = material.url("not-needed.dylib")

        let report = try await Signer.sign(appAt: app, certificate: certificate(), options: options)

        XCTAssertEqual(report.injectedLoadPaths, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent("Frameworks/not-needed.dylib").path))
    }

    // MARK: Helpers

    private func buildDylib(_ name: String) throws -> URL {
        let source = material.url("tweak.c")
        if !FileManager.default.fileExists(atPath: source.path) {
            try "int eider_tweak(void) { return 7; }\n".write(to: source, atomically: true, encoding: .utf8)
        }
        let output = material.url(name)
        try material.run("/usr/bin/xcrun", ["--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios17.0", "-dynamiclib",
                                            "-install_name", "@rpath/\(name)", "-o", output.path, source.path])
        return output
    }

    private func buildFramework(_ name: String) throws -> URL {
        let framework = material.url("\(name).framework")
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        let binary = try buildDylib("\(name)-binary")
        try FileManager.default.moveItem(at: binary, to: framework.appendingPathComponent(name))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "com.example.\(name.lowercased())",
            "CFBundleExecutable": name,
            "CFBundlePackageType": "FMWK",
        ], format: .binary, options: 0).write(to: framework.appendingPathComponent("Info.plist"))
        return framework
    }

    /// An ad hoc signature carrying the groups, as an App Store app's has.
    private func declareAppGroups(_ groups: [String], in executable: URL) throws {
        let file = material.url("groups-\(UUID().uuidString).entitlements")
        try PropertyListSerialization.data(
            fromPropertyList: ["com.apple.security.application-groups": groups], format: .xml, options: 0
        ).write(to: file)
        try material.run("/usr/bin/codesign", ["-f", "-s", "-", "--entitlements", file.path, executable.path])
    }

    private func assertThrows<Result>(
        _ body: @autoclosure () async throws -> Result,
        _ expected: SigningError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await body()
            XCTFail("did not throw \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? SigningError, expected, file: file, line: line)
        }
    }
}
