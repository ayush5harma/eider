import Foundation

/// The install options sheet's fields as a form holds them (text boxes, not
/// optionals), turned into `InstallOptions` when the person confirms.
public struct InstallOptionsDraft: Equatable, Sendable {
    public var macIdiom = false
    public var keychainShim = true
    public var displayName = ""
    public var bundleID = ""
    public var removeExtensions = false
    public var resetData = false
    public var extraDylibs: [URL] = []
    public var destination: URL
    public var interfaceScale = InterfaceScale.newInstallDefault

    public init(destination: URL) {
        self.destination = destination
    }

    public func options() -> InstallOptions {
        InstallOptions(
            destination: destination, macIdiom: macIdiom, keychainShim: keychainShim,
            extraDylibs: extraDylibs, displayName: Self.trimmed(displayName),
            bundleID: Self.trimmed(bundleID), removeExtensions: removeExtensions, resetData: resetData,
            interfaceScale: interfaceScale)
    }

    private static func trimmed(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

/// An install waiting for the person to confirm its options.
public struct PendingInstall: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let request: InstallRequest
    public var draft: InstallOptionsDraft
}

/// The options sheet's choices that carry over to the next install, kept in
/// AppSettings. Not the display name or bundle id (they belong to one app)
/// and not Reset Data, a destructive one-off asked for each time.
public struct RememberedInstallOptions: Codable, Equatable, Sendable {
    public var macIdiom = false
    public var keychainShim = true
    public var removeExtensions = false
    public var extraDylibs: [URL] = []
    public var interfaceScale = InterfaceScale.newInstallDefault

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case macIdiom, keychainShim, removeExtensions, extraDylibs, interfaceScale
    }

    /// Key by key, so a value this version cannot read (an interface size a
    /// later version added, say) falls back alone instead of failing the
    /// whole settings file, which would also lose the install location.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = RememberedInstallOptions()
        macIdiom = (try? container.decodeIfPresent(Bool.self, forKey: .macIdiom)) ?? defaults.macIdiom
        keychainShim = (try? container.decodeIfPresent(Bool.self, forKey: .keychainShim)) ?? defaults.keychainShim
        removeExtensions = (try? container.decodeIfPresent(Bool.self, forKey: .removeExtensions)) ?? defaults.removeExtensions
        extraDylibs = (try? container.decodeIfPresent([URL].self, forKey: .extraDylibs)) ?? defaults.extraDylibs
        interfaceScale = (try? container.decodeIfPresent(InterfaceScale.self, forKey: .interfaceScale)) ?? defaults.interfaceScale
    }
}

extension InstallOptionsDraft {
    /// A draft seeded with the choices made last; dylibs that are no longer
    /// on disk are left out rather than failing the install.
    public init(destination: URL, remembered: RememberedInstallOptions?) {
        self.init(destination: destination)
        guard let remembered else { return }
        macIdiom = remembered.macIdiom
        keychainShim = remembered.keychainShim
        removeExtensions = remembered.removeExtensions
        extraDylibs = remembered.extraDylibs.filter { FileManager.default.fileExists(atPath: $0.path) }
        interfaceScale = remembered.interfaceScale
    }

    public var remembered: RememberedInstallOptions {
        var options = RememberedInstallOptions()
        options.macIdiom = macIdiom
        options.keychainShim = keychainShim
        options.removeExtensions = removeExtensions
        options.extraDylibs = extraDylibs
        options.interfaceScale = interfaceScale
        return options
    }
}
