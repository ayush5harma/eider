import Foundation

/// The Info.plist changes `SigningOptions` asks for, as pure functions over
/// a decoded plist so they can be tested without an app on disk. EiderSign
/// makes every Info.plist change itself and hands zsign none: zsign's own
/// rename replaces the old identifier anywhere inside a nested one, so a new
/// identifier that contains the old (com.a -> com.a.b) was applied twice
/// (com.a.widget -> com.a.b.b.widget).
enum InfoPlistEdits {
    /// The main app's changes.
    static func applyToMain(_ info: inout [String: Any], options: SigningOptions) {
        replaceDisplayName(in: &info, using: options.displayNameReplacements)
        if let identifier = nonEmpty(options.bundleIdentifier) {
            info["CFBundleIdentifier"] = identifier
        }
        if let name = nonEmpty(options.displayName) {
            info["CFBundleDisplayName"] = name
            info["CFBundleName"] = name
        }
        if let version = nonEmpty(options.version) {
            info["CFBundleVersion"] = version
            info["CFBundleShortVersionString"] = version
        }
        if let minimum = nonEmpty(options.minimumOSVersion) {
            info["MinimumOSVersion"] = minimum
        }
        if let appearance = options.appearance {
            info["UIUserInterfaceStyle"] = appearance.rawValue
        }
        if options.enableFileSharing {
            info["UIFileSharingEnabled"] = true
            info["UISupportsDocumentBrowser"] = true
            info["LSSupportsOpeningDocumentsInPlace"] = true
        }
        if options.enableProMotion { info["CADisableMinimumFrameDurationOnPhone"] = true }
        if options.enableGameMode { info["GCSupportsGameMode"] = true }
        if options.requiresFullScreen { info["UIRequiresFullScreen"] = true }
        if options.removeSupportedDevices { info.removeValue(forKey: "UISupportedDevices") }
        if options.removeURLSchemes { info.removeValue(forKey: "CFBundleURLTypes") }
    }

    /// A nested app's or extension's changes: its identifier and the watch
    /// keys that name another bundle follow the main app's rename.
    static func applyToNested(_ info: inout [String: Any], mainIdentifier: String, options: SigningOptions) {
        replaceDisplayName(in: &info, using: options.displayNameReplacements)
        let rename = { (identifier: String) in
            renamed(identifier, mainIdentifier: mainIdentifier, options: options)
        }
        if let identifier = info["CFBundleIdentifier"] as? String {
            info["CFBundleIdentifier"] = rename(identifier)
        }
        if let companion = info["WKCompanionAppBundleIdentifier"] as? String {
            info["WKCompanionAppBundleIdentifier"] = rename(companion)
        }
        if var ext = info["NSExtension"] as? [String: Any],
           var attributes = ext["NSExtensionAttributes"] as? [String: Any],
           let watchApp = attributes["WKAppBundleIdentifier"] as? String {
            attributes["WKAppBundleIdentifier"] = rename(watchApp)
            ext["NSExtensionAttributes"] = attributes
            info["NSExtension"] = ext
        }
    }

    /// A nested identifier after the rename: an exact replacement wins; else
    /// the main app's identifier, alone or followed by a dot, becomes the new
    /// one; anything else is kept.
    static func renamed(_ identifier: String, mainIdentifier: String, options: SigningOptions) -> String {
        if let replacement = nonEmpty(options.bundleIdentifierReplacements[identifier]) {
            return replacement
        }
        guard let newMain = nonEmpty(options.bundleIdentifier) else { return identifier }
        if identifier == mainIdentifier { return newMain }
        if identifier.hasPrefix(mainIdentifier + ".") {
            return newMain + identifier.dropFirst(mainIdentifier.count)
        }
        return identifier
    }

    /// Removes the localized names from one InfoPlist.strings dictionary.
    /// Returns false when there was nothing to remove.
    static func removeLocalizedNames(from strings: inout [String: Any]) -> Bool {
        let before = strings.count
        strings.removeValue(forKey: "CFBundleDisplayName")
        strings.removeValue(forKey: "CFBundleName")
        return strings.count != before
    }

    /// "15", "15.0" or "15.0.1".
    static func isValidOSVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (1...3).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }
    }

    private static func replaceDisplayName(in info: inout [String: Any], using replacements: [String: String]) {
        guard !replacements.isEmpty else { return }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = info[key] as? String, let replacement = nonEmpty(replacements[name]) {
                info[key] = replacement
            }
        }
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
