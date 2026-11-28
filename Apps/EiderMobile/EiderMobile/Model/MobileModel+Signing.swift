import EiderCore
import EiderSign
import Foundation

/// Files the signing options refer to, kept in the app's own home so a
/// remembered choice still works after the original file is gone.
extension EiderPaths {
    /// .dylib files and .framework folders to inject.
    var injections: URL { home.appendingPathComponent("Injections", isDirectory: true) }
    /// Custom entitlements files.
    var signingEntitlements: URL { home.appendingPathComponent("Entitlements", isDirectory: true) }
}

extension MobileModel {
    /// The app-group redirect library built into Eider (the EiderGroups
    /// target, Shims/ipa-groups-ios.m); nil in a build without it.
    var appGroupRedirectLibrary: URL? {
        guard let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("libEiderGroups.dylib"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The options for one install, from `preferences` and this app's overrides.
    func signOptions(_ preferences: SigningPreferences, overrides: SigningPreferences.AppOverrides) -> SignOptions {
        preferences.signingOptions(
            overrides: overrides, injectionFolder: paths.injections,
            entitlementsFolder: paths.signingEntitlements, appGroupRedirectLibrary: appGroupRedirectLibrary)
    }

    /// The certificate an install starts with: the one used last while it is
    /// still here, else the default.
    func preferredCertificate(_ preferences: SigningPreferences) -> CertificateRecord? {
        certificates.first { $0.id == preferences.certificateID } ?? defaultCertificate
    }

    // MARK: Files

    /// Copies a picked .dylib or .framework into Injections; returns its name.
    func importInjection(from url: URL) -> String? {
        guard ["dylib", "framework"].contains(url.pathExtension.lowercased()) else {
            errorMessage = "Choose a .dylib file or a .framework folder to inject."
            return nil
        }
        return importFile(url, into: paths.injections)
    }

    /// Copies a picked entitlements plist into Entitlements; returns its name.
    func importEntitlements(from url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), PlistValue.dictionary(fromPlist: data) != nil else {
            errorMessage = "\(url.lastPathComponent) is not an entitlements file: it must be a property list holding a dictionary."
            return nil
        }
        return importFile(url, into: paths.signingEntitlements)
    }

    /// The keys of an imported entitlements file that `profile` does not
    /// list at all; signing drops these (and narrows values it cannot grant).
    func entitlementKeysNotGranted(file name: String, by profile: ProvisioningProfile) -> [String] {
        let url = paths.signingEntitlements.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url), let values = PlistValue.dictionary(fromPlist: data) else { return [] }
        let granted = Set(profile.entitlementKeys)
        return values.keys.filter { !granted.contains($0) }.sorted()
    }

    /// Deletes kept files no remembered choice refers to any more.
    func pruneSigningFiles() {
        let preferences = signingPreferences
        prune(paths.injections, keeping: Set(preferences.injectionFiles))
        prune(paths.signingEntitlements, keeping: Set([preferences.customEntitlementsFile].compactMap { $0 }))
    }

    func resetSigningDefaults() {
        signingPreferences = signingPreferences.resettingDefaults()
        pruneSigningFiles()
    }

    private func importFile(_ url: URL, into folder: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let destination = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            return name
        } catch {
            report(error)
            return nil
        }
    }

    private func prune(_ folder: URL, keeping names: Set<String>) {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for item in items where !names.contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
    }
}
