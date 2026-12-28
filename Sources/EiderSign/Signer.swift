import CZsign
import Foundation

/// Signs unpacked apps with the user's own certificate, using zsign.
public enum Signer {
    /// Applies the options to the .app at `appURL`, then signs it in place:
    /// frameworks, dylibs, extensions and watch apps inner first, then the
    /// app, with the profile's entitlements (application-identifier set to
    /// each bundle's own id) and the profile written as
    /// embedded.mobileprovision.
    ///
    /// Refuses before touching anything when the certificate or profile has
    /// expired, when an option is malformed or names a file that is not
    /// there, or when an explicit profile does not cover the final bundle
    /// identifier of the app or of one of its extensions.
    @discardableResult
    public static func sign(
        appAt appURL: URL,
        certificate: SigningCertificate,
        options: SigningOptions = SigningOptions()
    ) async throws -> SigningReport {
        try await ZsignEngine.shared.sign(appAt: appURL, certificate: certificate, options: options, now: Date())
    }
}

/// zsign keeps process-wide state (log level, last error), so every signing
/// runs here, one at a time. The executor is a serial dispatch queue rather
/// than the cooperative pool because signing blocks on file I/O and hashing
/// for seconds at a time.
actor ZsignEngine {
    static let shared = ZsignEngine()

    private let queue = DispatchSerialQueue(label: "io.github.ayush5harma.eider.zsign", qos: .userInitiated)

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    @discardableResult
    func sign(appAt appURL: URL, certificate: SigningCertificate, options: SigningOptions, now: Date) throws -> SigningReport {
        // Everything that can refuse runs before the first change, so a
        // refusal leaves the app as it was.
        if certificate.certificateExpires <= now {
            throw SigningError.certificateExpired(certificate.certificateExpires)
        }
        if certificate.profileExpires <= now {
            throw SigningError.profileExpired(certificate.profileExpires)
        }
        try Self.validate(options)
        let removeFiles = try options.removeFiles.map { path in
            guard let relative = AppBundle.safeRelativePath(path) else { throw SigningError.invalidPath(path) }
            return relative
        }
        let app = try AppBundle(url: appURL)
        for path in removeFiles where path == "Info.plist" || path == app.executable {
            throw SigningError.cannotRemove(path)
        }
        let removed = AppBundle.removedPaths(options, files: removeFiles)
        for bundleIdentifier in app.finalBundleIdentifiers(options: options, removing: removed)
        where !certificate.allows(bundleIdentifier: bundleIdentifier) {
            throw SigningError.bundleIdentifierNotAllowed(
                bundleIdentifier: bundleIdentifier,
                profileName: certificate.profileName,
                allowed: certificate.allowedBundleIdentifiers)
        }
        var report = SigningReport()
        let entitlements = try Self.entitlements(certificate: certificate, custom: options.customEntitlements, report: &report)
        let libraries = try options.injectLibraries.map(Injector.library(at:))
        let survivors = app.surviving(removing: removed)
        let groups = Self.ungrantedAppGroups(app: app, bundles: survivors, entitlements: entitlements)
        var groupLibrary: Injector.Library?
        if !groups.isEmpty {
            if options.redirectAppGroups, let url = options.appGroupRedirectLibrary {
                groupLibrary = try Injector.library(at: url)
            } else {
                report.warnings.append(Self.appGroupsWarning(groups, redirectAsked: options.redirectAppGroups))
            }
        }

        // zsign reads the p12 and profile from files. They go to a private
        // folder (0700) and are removed whatever happens.
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("eider-sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workspace) }
        let p12URL = workspace.appendingPathComponent("identity.p12")
        let profileURL = workspace.appendingPathComponent("embedded.mobileprovision")
        try certificate.p12Data.write(to: p12URL, options: .atomic)
        try certificate.profileData.write(to: profileURL, options: .atomic)
        var entitlementsURL: URL?
        if options.customEntitlements != nil {
            let url = workspace.appendingPathComponent("entitlements.plist")
            let plist = PlistValue.dictionary(entitlements).propertyList
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url, options: .atomic)
            entitlementsURL = url
        }

        // zsign and the injector rewrite files in place.
        try AppBundle.makeWritable(app.url)
        try app.applyEdits(options, removing: removed, report: &report)
        // zsign with one identity replaces only the main app's profile, so
        // an extension kept the one it shipped with and iOS refused the
        // install: iSH 1.3.3's file provider carried its TestFlight profile,
        // "Failed to install embedded profile for app.ish.iSH.FileProvider:
        // 0xe800801f (Attempted to install a Beta profile without the proper
        // entitlement.)" (measured 2026-11-28). Xcode embeds the profile in
        // every app and extension, so this does the same.
        for bundle in survivors {
            try certificate.profileData.write(
                to: app.url.appendingPathComponent(bundle.relativePath).appendingPathComponent("embedded.mobileprovision"),
                options: .atomic)
        }
        let injector = Injector(app: app, path: options.injectionPath)
        if options.removeInjectedLibraries {
            report.removedLoadPaths = try injector.removeInjected()
        }
        let extensions = survivors.filter(\.isExtension)
        for library in libraries {
            report.injectedLoadPaths.append(
                try injector.inject(library, intoExtensions: options.injectIntoExtensions ? extensions : []))
        }
        if let groupLibrary {
            // Extensions use the groups too (a file provider, a widget), and
            // each process loads its own copy of the redirect.
            report.injectedLoadPaths.append(try injector.inject(groupLibrary, intoExtensions: extensions))
            // Apps read their group ids from their own signature, which no
            // longer lists them: iSH 1.3.3 asked SecTask for
            // com.apple.security.application-groups, got nothing, and threw
            // "createDirectoryAtURL: URL is nil" (measured 2026-11-28). The
            // redirect answers that question from this key.
            try app.setInfoValue(groups, forKey: Self.appGroupsInfoKey)
            for bundle in extensions {
                try app.setInfoValue(groups, forKey: Self.appGroupsInfoKey, inBundle: bundle.relativePath)
            }
            report.redirectedAppGroups = groups
        }
        if options.injectionPath == .rpath, !libraries.isEmpty,
           let runPaths = try? MachOFile(url: app.executableURL).runPaths,
           !runPaths.contains(where: { $0.hasPrefix("@executable_path/Frameworks") }) {
            report.warnings.append(
                "The app has no @executable_path/Frameworks run path, so @rpath libraries may not load. Choose @executable_path instead.")
        }

        var errorPointer: UnsafeMutablePointer<CChar>?
        defer { eider_string_free(errorPointer) }
        // EiderSign has made every Info.plist change itself (InfoPlistEdits),
        // so zsign gets no bundle id, name, version or plist flags.
        let result = app.url.path.withCString { appPath in
            p12URL.path.withCString { p12Path in
                profileURL.path.withCString { profilePath in
                    certificate.password.withCString { password in
                        withOptionalCString(entitlementsURL?.path) { entitlementsPath in
                            var request = eider_sign_request(
                                app_path: appPath,
                                p12_path: p12Path,
                                password: password,
                                profile_path: profilePath,
                                bundle_id: nil,
                                display_name: nil,
                                version: nil,
                                enable_documents: 0,
                                remove_supported_devices: 0,
                                entitlements_path: entitlementsPath)
                            return eider_sign_app(&request, &errorPointer)
                        }
                    }
                }
            }
        }
        guard result == 0 else {
            throw SigningError.signingFailed(errorPointer.map { String(cString: $0) } ?? "zsign could not sign the app.")
        }
        return report
    }

    /// Read by Shims/ipa-groups-ios.m; the two must agree.
    static let appGroupsInfoKey = "EiderAppGroups"

    private static func validate(_ options: SigningOptions) throws {
        let identifiers = [options.bundleIdentifier] + options.bundleIdentifierReplacements.values.map { Optional($0) }
        for case let identifier? in identifiers.map(InfoPlistEdits.nonEmpty)
        where !AppBundle.isValidBundleIdentifier(identifier) {
            throw SigningError.invalidBundleIdentifier(identifier)
        }
        if let minimum = InfoPlistEdits.nonEmpty(options.minimumOSVersion), !InfoPlistEdits.isValidOSVersion(minimum) {
            throw SigningError.invalidMinimumOSVersion(minimum)
        }
    }

    /// The profile's entitlements, or the custom file merged over them.
    private static func entitlements(
        certificate: SigningCertificate, custom: URL?, report: inout SigningReport
    ) throws -> [String: PlistValue] {
        guard let custom else { return certificate.entitlements }
        guard let data = try? Data(contentsOf: custom), let values = PlistValue.dictionary(fromPlist: data) else {
            throw SigningError.unreadableEntitlements(custom.lastPathComponent)
        }
        let merge = Entitlements.merge(custom: values, over: certificate.entitlements)
        if !merge.refusedKeys.isEmpty {
            let keys = merge.refusedKeys.joined(separator: ", ")
            report.warnings.append(
                "The profile \"\(certificate.profileName)\" cannot grant \(keys), so the app was signed without them.")
        }
        return merge.entitlements
    }

    /// The groups the app's and its extensions' own signatures declare that
    /// the entitlements being signed do not grant.
    private static func ungrantedAppGroups(
        app: AppBundle, bundles: [AppBundle.Nested], entitlements: [String: PlistValue]
    ) -> [String] {
        var executables = [app.executableURL]
        for bundle in bundles {
            guard let executable = bundle.executable else { continue }
            executables.append(app.url.appendingPathComponent(bundle.relativePath).appendingPathComponent(executable))
        }
        var declared: [String] = []
        for executable in executables {
            guard let macho = try? MachOFile(url: executable) else { continue }
            for group in Entitlements.appGroups(macho.entitlements) where !declared.contains(group) {
                declared.append(group)
            }
        }
        return Entitlements.ungrantedAppGroups(declared, profile: entitlements)
    }

    private static func appGroupsWarning(_ groups: [String], redirectAsked: Bool) -> String {
        let list = groups.joined(separator: ", ")
        if redirectAsked {
            return "The app uses app groups the profile cannot grant (\(list)), and the redirect library is missing, so it may crash at launch."
        }
        return "The app uses app groups the profile cannot grant (\(list)), so it may crash at launch. Turn on Redirect App Groups."
    }
}

private func withOptionalCString<T>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
    guard let value, !value.isEmpty else { return body(nil) }
    return value.withCString { body($0) }
}
