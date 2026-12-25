import Foundation

/// `EiderSetup.json`, which a Mac copies into Documents after installing apps on
/// a freshly erased iPhone (docs/IOS.md, "Setup file").
///
/// Read entry by entry rather than through `Codable`: one bad entry is reported
/// by name and the rest still import. Reasons are fixed text, never taken from
/// the file, because it holds a certificate password and private keys.
public struct SetupFile: Sendable {
    public static let format = "eider-setup"
    public static let version = 1

    public struct Certificate: Sendable {
        public let p12: Data
        public let password: String
        public let provision: Data
        public let makeDefault: Bool
    }

    /// Where an app the Mac installed came from.
    public struct Origin: Sendable, Equatable {
        public let bundleIdentifier: String
        public let name: String
        public let sourceURL: URL
        public let version: String
    }

    /// One entry of a section: what it holds, or why it cannot be used.
    public enum Entry<Value: Sendable>: Sendable {
        case value(Value)
        case invalid(item: String, reason: String)
    }

    public let sources: [Entry<URL>]
    public let certificates: [Entry<Certificate>]
    /// nil when the file has none.
    public let pairingFile: Entry<Data>?
    public let origins: [Entry<Origin>]

    public init(data: Data) throws {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw SetupFailure.notJSON
        }
        guard root["format"] as? String == Self.format else { throw SetupFailure.wrongFormat }
        guard root["version"] as? Int == Self.version else { throw SetupFailure.unsupportedVersion }

        sources = Self.list(root, "sources", Self.source)
        certificates = Self.list(root, "certificates", Self.certificate)
        origins = Self.list(root, "origins", Self.origin)
        switch root["pairingFile"] {
        case nil, is NSNull:
            pairingFile = nil
        case let raw?:
            pairingFile = Self.base64(raw).map(Entry.value) ?? .invalid(item: "pairingFile", reason: "pairingFile is not base64.")
        }
    }

    private static func list<Value>(_ root: [String: Any], _ key: String, _ entry: (Any, String) -> Entry<Value>) -> [Entry<Value>] {
        guard let raw = root[key], !(raw is NSNull) else { return [] }
        guard let array = raw as? [Any] else { return [.invalid(item: key, reason: "\(key) is not a list.")] }
        return array.enumerated().map { entry($0.element, "index \($0.offset)") }
    }

    /// The Sources tab's rule: https only (`URLPolicy.isAllowed`).
    private static func source(_ raw: Any, at position: String) -> Entry<URL> {
        guard let text = raw as? String else { return .invalid(item: position, reason: "The entry is not an address.") }
        guard let url = address(text) else {
            return .invalid(item: DisplayText.sanitized(text), reason: "That is not an address Eider can use. Enter an https address.")
        }
        return .value(url)
    }

    private static func certificate(_ raw: Any, at position: String) -> Entry<Certificate> {
        let object = raw as? [String: Any] ?? [:]
        guard let p12 = object["p12"].flatMap(base64) else { return .invalid(item: position, reason: "p12 is missing or not base64.") }
        guard let provision = object["provision"].flatMap(base64) else {
            return .invalid(item: position, reason: "provision is missing or not base64.")
        }
        guard let password = object["password"] as? String else { return .invalid(item: position, reason: "password is missing.") }
        return .value(Certificate(p12: p12, password: password, provision: provision, makeDefault: object["default"] as? Bool ?? false))
    }

    private static func origin(_ raw: Any, at position: String) -> Entry<Origin> {
        let object = raw as? [String: Any] ?? [:]
        guard let bundleIdentifier = object["bundleIdentifier"] as? String else {
            return .invalid(item: position, reason: "bundleIdentifier is missing.")
        }
        let item = DisplayText.sanitized(bundleIdentifier)
        guard BundleIdentifier.isValid(bundleIdentifier) else { return .invalid(item: item, reason: "That is not a bundle identifier.") }
        let name = DisplayText.sanitized(object["name"] as? String ?? "")
        guard !name.isEmpty else { return .invalid(item: item, reason: "name is missing.") }
        guard let sourceURL = (object["sourceURL"] as? String).flatMap(address) else {
            return .invalid(item: item, reason: "sourceURL is missing or not an https address.")
        }
        let version = DisplayText.sanitized(object["version"] as? String ?? "")
        guard !version.isEmpty else { return .invalid(item: item, reason: "version is missing.") }
        return .value(Origin(bundleIdentifier: bundleIdentifier, name: name, sourceURL: sourceURL, version: version))
    }

    private static func address(_ text: String) -> URL? {
        URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { URLPolicy.isAllowed($0) ? $0 : nil }
    }

    /// Line breaks are allowed: `base64` on a Mac wraps its output.
    private static func base64(_ raw: Any) -> Data? {
        (raw as? String).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Why nothing at all was imported.
public enum SetupFailure: Error, Equatable, LocalizedError, Sendable {
    case notAFile
    case tooLarge
    case unreadableFile
    case undeletable
    case notJSON
    case wrongFormat
    case unsupportedVersion

    public var errorDescription: String? {
        switch self {
        case .notAFile: "EiderSetup.json is a link, not a file."
        case .tooLarge: "EiderSetup.json is larger than \(SetupInbox.maxBytes / 1_048_576) MB."
        case .unreadableFile: "EiderSetup.json could not be read."
        case .undeletable: "EiderSetup.json could not be deleted, so it was not imported."
        case .notJSON: "EiderSetup.json is not a JSON object."
        case .wrongFormat: "The file's format is not \"\(SetupFile.format)\"."
        case .unsupportedVersion: "This Eider reads version \(SetupFile.version) of the setup file only. Update Eider."
        }
    }
}
