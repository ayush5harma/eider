import Foundation

/// Changes made to the app before it is signed. Everything is off by default,
/// so `SigningOptions()` signs the app as it is.
public struct SigningOptions: Sendable, Hashable {
    /// UIUserInterfaceStyle values. nil in `appearance` keeps the app's own.
    public enum Appearance: String, Codable, Sendable, CaseIterable {
        case automatic = "Automatic"
        case light = "Light"
        case dark = "Dark"
    }

    /// Where an injected library's load command points.
    public enum InjectionPath: String, Codable, Sendable, CaseIterable {
        /// `@executable_path/Frameworks/<name>`: found whatever the app's
        /// run-path list says, so it is the default.
        case executablePath
        /// `@rpath/<name>`: resolved through the app's LC_RPATH entries, which
        /// apps built by Xcode set to @executable_path/Frameworks.
        case rpath
    }

    // MARK: Overrides

    /// Replaces the app's bundle identifier. Nested apps and extensions whose
    /// identifier starts with the old one followed by a dot get the same
    /// prefix (com.old.app.widget -> com.new.app.widget), as do the watch
    /// keys that name the companion app.
    public var bundleIdentifier: String?
    /// Sets CFBundleDisplayName and CFBundleName.
    public var displayName: String?
    /// Sets CFBundleVersion and CFBundleShortVersionString.
    public var version: String?
    /// Sets MinimumOSVersion, e.g. "15.0".
    public var minimumOSVersion: String?
    /// Sets UIUserInterfaceStyle; nil keeps the app's own.
    public var appearance: Appearance?
    /// A plist signed over the profile's entitlements. Only what the profile
    /// grants is kept; the rest is dropped and named in the report.
    public var customEntitlements: URL?
    /// Exact bundle identifiers of nested bundles to replace (old -> new),
    /// applied before the prefix rule of `bundleIdentifier`.
    public var bundleIdentifierReplacements: [String: String]
    /// Display names to replace in any bundle (old -> new).
    public var displayNameReplacements: [String: String]

    // MARK: Toggles

    /// Removes UISupportedDevices, which limits an app to listed device models.
    public var removeSupportedDevices: Bool
    /// Sets UIFileSharingEnabled, UISupportsDocumentBrowser and
    /// LSSupportsOpeningDocumentsInPlace, so the app's Documents folder shows
    /// in the Files app.
    public var enableFileSharing: Bool
    /// Removes CFBundleURLTypes, so the app claims no URL schemes.
    public var removeURLSchemes: Bool
    /// Sets CADisableMinimumFrameDurationOnPhone, which lets an iPhone app
    /// draw above 60 Hz on ProMotion displays.
    public var enableProMotion: Bool
    /// Sets GCSupportsGameMode.
    public var enableGameMode: Bool
    /// Sets UIRequiresFullScreen, so the app takes the whole iPad screen.
    public var requiresFullScreen: Bool
    /// Removes PlugIns and Extensions (app extensions).
    public var removeExtensions: Bool
    /// Removes Watch, WatchKit and com.apple.WatchPlaceholder.
    public var removeWatchApp: Bool
    /// Removes CFBundleDisplayName and CFBundleName from every
    /// <language>.lproj/InfoPlist.strings, so the name in Info.plist (and the
    /// `displayName` override) shows in every language.
    public var removeLocalizedDisplayNames: Bool
    /// Paths inside the .app to delete, such as "Frameworks/Ads.framework".
    public var removeFiles: [String]

    // MARK: Injection

    /// .dylib files and .framework folders copied into Frameworks, each with a
    /// load command in the main executable.
    public var injectLibraries: [URL]
    public var injectionPath: InjectionPath
    /// Also adds the load commands to each app extension's executable.
    public var injectIntoExtensions: Bool
    /// Removes the main executable's load commands for libraries inside the
    /// app that end in .dylib (tweaks injected before), and their files.
    /// The Swift runtime (@rpath/libswift*) is kept.
    public var removeInjectedLibraries: Bool

    // MARK: App groups

    /// When the app's own signature declares app groups the profile cannot
    /// grant, injects `appGroupRedirectLibrary` into the app and its
    /// extensions so each group lives in the app's own container.
    public var redirectAppGroups: Bool
    /// The redirect library built for iOS (Shims/ipa-groups-ios.m).
    public var appGroupRedirectLibrary: URL?

    public init(
        bundleIdentifier: String? = nil,
        displayName: String? = nil,
        version: String? = nil,
        removeSupportedDevices: Bool = false,
        enableFileSharing: Bool = false,
        removeURLSchemes: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.removeSupportedDevices = removeSupportedDevices
        self.enableFileSharing = enableFileSharing
        self.removeURLSchemes = removeURLSchemes
        minimumOSVersion = nil
        appearance = nil
        customEntitlements = nil
        bundleIdentifierReplacements = [:]
        displayNameReplacements = [:]
        enableProMotion = false
        enableGameMode = false
        requiresFullScreen = false
        removeExtensions = false
        removeWatchApp = false
        removeLocalizedDisplayNames = false
        removeFiles = []
        injectLibraries = []
        injectionPath = .executablePath
        injectIntoExtensions = false
        removeInjectedLibraries = false
        redirectAppGroups = false
        appGroupRedirectLibrary = nil
    }
}

/// What signing did beyond the signature, for the person to read.
public struct SigningReport: Sendable, Equatable {
    /// Things that went differently from what the options asked, or that may
    /// stop the app from working, worded for the person using the app.
    public var warnings: [String] = []
    /// App groups moved into the app's own container by the redirect library.
    public var redirectedAppGroups: [String] = []
    /// Load paths added to the main executable.
    public var injectedLoadPaths: [String] = []
    /// Load paths removed from the main executable.
    public var removedLoadPaths: [String] = []

    public init() {}
}
