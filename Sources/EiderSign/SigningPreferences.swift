import Foundation

/// The install options a person chose last, kept so the next install starts
/// from them. Files (libraries to inject, an entitlements file) are kept by
/// the app in its own folders and named here by file name, so a preference
/// never points outside the app's container.
public struct SigningPreferences: Codable, Sendable, Equatable {
    /// Name, bundle id and version for one app, remembered under the bundle
    /// id the app shipped with.
    public struct AppOverrides: Codable, Sendable, Equatable {
        public var bundleIdentifier: String?
        public var displayName: String?
        public var version: String?

        public init(bundleIdentifier: String? = nil, displayName: String? = nil, version: String? = nil) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.version = version
        }

        /// Blank text counts as no override.
        public var normalized: AppOverrides {
            AppOverrides(
                bundleIdentifier: InfoPlistEdits.nonEmpty(bundleIdentifier),
                displayName: InfoPlistEdits.nonEmpty(displayName),
                version: InfoPlistEdits.nonEmpty(version))
        }

        public var isEmpty: Bool { normalized == AppOverrides() }
    }

    // General
    /// The certificate signed with last, as the app identifies it.
    public var certificateID: UUID?
    /// Deletes the imported IPA from the library once the install succeeded.
    public var deleteIPAAfterInstall = false

    // Appearance
    public var appearance: SigningOptions.Appearance?
    public var minimumOSVersion: String?

    // Compatibility
    public var removeSupportedDevices = false
    public var enableFileSharing = false
    public var removeURLSchemes = false
    public var enableProMotion = false
    public var enableGameMode = false
    public var requiresFullScreen = false

    // Injection
    public var injectionFiles: [String] = []
    public var injectionPath = SigningOptions.InjectionPath.executablePath
    public var injectIntoExtensions = false
    public var removeInjectedLibraries = false
    /// On by default: it changes nothing unless the app declares app groups
    /// the profile cannot grant, and without it such an app may not launch.
    public var redirectAppGroups = true

    // Advanced
    public var removeExtensions = false
    public var removeWatchApp = false
    public var removeLocalizedDisplayNames = false
    public var removeFiles: [String] = []
    public var bundleIdentifierReplacements: [String: String] = [:]
    public var displayNameReplacements: [String: String] = [:]
    public var customEntitlementsFile: String?

    /// Keyed by the bundle id the app shipped with.
    public var appOverrides: [String: AppOverrides] = [:]

    public init() {}

    /// Every choice back to its default; certificate and per-app overrides
    /// are kept, since they are not defaults but memory of particular things.
    public func resettingDefaults() -> SigningPreferences {
        var fresh = SigningPreferences()
        fresh.certificateID = certificateID
        fresh.appOverrides = appOverrides
        return fresh
    }

    /// Whether any default differs from a fresh install's.
    public var hasCustomDefaults: Bool { resettingDefaults() != self }

    /// Remembers this app's overrides, or forgets them when all are blank.
    public mutating func remember(_ overrides: AppOverrides, forApp originalBundleIdentifier: String) {
        let normalized = overrides.normalized
        appOverrides[originalBundleIdentifier] = normalized.isEmpty ? nil : normalized
    }

    /// What EiderSign needs for one install. `injectionFolder` and
    /// `entitlementsFolder` hold the files the names refer to.
    public func signingOptions(
        overrides: AppOverrides,
        injectionFolder: URL,
        entitlementsFolder: URL,
        appGroupRedirectLibrary: URL?
    ) -> SigningOptions {
        let overrides = overrides.normalized
        var options = SigningOptions(
            bundleIdentifier: overrides.bundleIdentifier, displayName: overrides.displayName, version: overrides.version,
            removeSupportedDevices: removeSupportedDevices, enableFileSharing: enableFileSharing,
            removeURLSchemes: removeURLSchemes)
        options.minimumOSVersion = InfoPlistEdits.nonEmpty(minimumOSVersion)
        options.appearance = appearance
        options.customEntitlements = customEntitlementsFile.map { entitlementsFolder.appendingPathComponent($0) }
        options.bundleIdentifierReplacements = bundleIdentifierReplacements
        options.displayNameReplacements = displayNameReplacements
        options.enableProMotion = enableProMotion
        options.enableGameMode = enableGameMode
        options.requiresFullScreen = requiresFullScreen
        options.removeExtensions = removeExtensions
        options.removeWatchApp = removeWatchApp
        options.removeLocalizedDisplayNames = removeLocalizedDisplayNames
        options.removeFiles = removeFiles
        options.injectLibraries = injectionFiles.map { injectionFolder.appendingPathComponent($0) }
        options.injectionPath = injectionPath
        options.injectIntoExtensions = injectIntoExtensions
        options.removeInjectedLibraries = removeInjectedLibraries
        options.redirectAppGroups = redirectAppGroups
        options.appGroupRedirectLibrary = redirectAppGroups ? appGroupRedirectLibrary : nil
        return options
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case certificateID, deleteIPAAfterInstall, appearance, minimumOSVersion
        case removeSupportedDevices, enableFileSharing, removeURLSchemes, enableProMotion, enableGameMode, requiresFullScreen
        case injectionFiles, injectionPath, injectIntoExtensions, removeInjectedLibraries, redirectAppGroups
        case removeExtensions, removeWatchApp, removeLocalizedDisplayNames, removeFiles
        case bundleIdentifierReplacements, displayNameReplacements, customEntitlementsFile, appOverrides
    }

    /// Every key is optional, so preferences saved by an older version, or a
    /// value this version cannot read, fall back to the default for that key
    /// rather than losing the rest.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let defaults = SigningPreferences()
        certificateID = value(.certificateID, defaults.certificateID)
        deleteIPAAfterInstall = value(.deleteIPAAfterInstall, defaults.deleteIPAAfterInstall)
        appearance = value(.appearance, defaults.appearance)
        minimumOSVersion = value(.minimumOSVersion, defaults.minimumOSVersion)
        removeSupportedDevices = value(.removeSupportedDevices, defaults.removeSupportedDevices)
        enableFileSharing = value(.enableFileSharing, defaults.enableFileSharing)
        removeURLSchemes = value(.removeURLSchemes, defaults.removeURLSchemes)
        enableProMotion = value(.enableProMotion, defaults.enableProMotion)
        enableGameMode = value(.enableGameMode, defaults.enableGameMode)
        requiresFullScreen = value(.requiresFullScreen, defaults.requiresFullScreen)
        injectionFiles = value(.injectionFiles, defaults.injectionFiles)
        injectionPath = value(.injectionPath, defaults.injectionPath)
        injectIntoExtensions = value(.injectIntoExtensions, defaults.injectIntoExtensions)
        removeInjectedLibraries = value(.removeInjectedLibraries, defaults.removeInjectedLibraries)
        redirectAppGroups = value(.redirectAppGroups, defaults.redirectAppGroups)
        removeExtensions = value(.removeExtensions, defaults.removeExtensions)
        removeWatchApp = value(.removeWatchApp, defaults.removeWatchApp)
        removeLocalizedDisplayNames = value(.removeLocalizedDisplayNames, defaults.removeLocalizedDisplayNames)
        removeFiles = value(.removeFiles, defaults.removeFiles)
        bundleIdentifierReplacements = value(.bundleIdentifierReplacements, defaults.bundleIdentifierReplacements)
        displayNameReplacements = value(.displayNameReplacements, defaults.displayNameReplacements)
        customEntitlementsFile = value(.customEntitlementsFile, defaults.customEntitlementsFile)
        appOverrides = value(.appOverrides, defaults.appOverrides)
    }
}

/// SigningPreferences as one JSON value in UserDefaults: a preference, not a
/// secret (the certificate's password stays in the Keychain).
public struct SigningPreferencesStore {
    public static let defaultKey = "signingPreferences"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = SigningPreferencesStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    /// Nothing saved, or something unreadable, is the defaults: preferences
    /// must never stop an install.
    public func load() -> SigningPreferences {
        guard let data = defaults.data(forKey: key),
              let preferences = try? JSONDecoder().decode(SigningPreferences.self, from: data)
        else { return SigningPreferences() }
        return preferences
    }

    public func save(_ preferences: SigningPreferences) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(preferences) else { return }
        defaults.set(data, forKey: key)
    }
}
