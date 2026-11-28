import Foundation
import XCTest
import EiderSign

/// Signs a real unpacked app with a real certificate, for proving an option
/// on a device (docs/IOS.md, "Signing options"). Skipped unless
/// EIDER_SIGN_REAL_APP is set; nothing here runs in CI.
///
///   EIDER_SIGN_REAL_APP            the unpacked .app, signed in place
///   EIDER_SIGN_REAL_P12            the .p12
///   EIDER_SIGN_REAL_PASSWORD_FILE  a file holding its password (never an argument)
///   EIDER_SIGN_REAL_PROFILE        the .mobileprovision
///   EIDER_SIGN_REAL_GROUPS_LIBRARY optional: libEiderGroups.dylib, turns on Redirect App Groups
final class RealAppSigningTests: XCTestCase {
    func testSignsTheAppNamedInTheEnvironment() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let app = environment["EIDER_SIGN_REAL_APP"],
              let p12 = environment["EIDER_SIGN_REAL_P12"],
              let passwordFile = environment["EIDER_SIGN_REAL_PASSWORD_FILE"],
              let profile = environment["EIDER_SIGN_REAL_PROFILE"]
        else {
            throw XCTSkip("Set EIDER_SIGN_REAL_APP, _P12, _PASSWORD_FILE and _PROFILE to sign a real app.")
        }
        let password = try String(contentsOfFile: passwordFile, encoding: .utf8)
            .trimmingCharacters(in: .newlines)
        let certificate = try SigningCertificate(
            p12: Data(contentsOf: URL(fileURLWithPath: p12)), password: password,
            provisioningProfile: Data(contentsOf: URL(fileURLWithPath: profile)))
        var options = SigningOptions()
        if let library = environment["EIDER_SIGN_REAL_GROUPS_LIBRARY"] {
            options.redirectAppGroups = true
            options.appGroupRedirectLibrary = URL(fileURLWithPath: library)
        }

        let report = try await Signer.sign(appAt: URL(fileURLWithPath: app), certificate: certificate, options: options)

        print("redirected app groups: \(report.redirectedAppGroups)")
        print("injected: \(report.injectedLoadPaths)")
        print("warnings: \(report.warnings)")
    }
}
