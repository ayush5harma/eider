import Foundation

/// `EiderSetup.result.json`, which the Mac reads back to check the import. Holds
/// no secret: addresses, certificate names, bundle ids and fixed or signer text.
public struct SetupResult: Encodable, Equatable, Sendable {
    public struct Failure: Encodable, Equatable, Sendable {
        public let item: String
        public let reason: String
    }

    public struct Section: Encodable, Equatable, Sendable {
        public var added: [String] = []
        public var present: [String] = []
        public var failed: [Failure] = []

        mutating func fail(_ item: String, _ reason: String) {
            failed.append(Failure(item: item, reason: reason))
        }
    }

    public enum Pairing: Equatable, Sendable {
        case imported, present, absent
        case failed(String)

        var text: String {
            switch self {
            case .imported: "imported"
            case .present: "present"
            case .absent: "absent"
            case .failed(let reason): "failed: \(reason)"
            }
        }
    }

    public let importedAt: Date
    /// Set only when the whole file was refused.
    public var error: String?
    public var sources = Section()
    public var certificates = Section()
    public var pairing = Pairing.absent
    public var origins = Section()

    public init(importedAt: Date, error: String? = nil) {
        self.importedAt = importedAt
        self.error = error
    }

    public var failures: [Failure] {
        var all = certificates.failed + origins.failed + sources.failed
        if case .failed(let reason) = pairing { all.append(Failure(item: "pairingFile", reason: reason)) }
        return all
    }

    public var ok: Bool { error == nil && failures.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case format, version, importedAt, ok, error, sources, certificates, pairing, origins
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode("eider-setup-result", forKey: .format)
        try values.encode(1, forKey: .version)
        try values.encode(importedAt, forKey: .importedAt)
        try values.encode(ok, forKey: .ok)
        // `encode`, not `encodeIfPresent`: the key is there as null.
        try values.encode(error, forKey: .error)
        try values.encode(sources, forKey: .sources)
        try values.encode(certificates, forKey: .certificates)
        try values.encode(pairing.text, forKey: .pairing)
        try values.encode(origins, forKey: .origins)
    }

    // MARK: What the person is told

    public var noticeTitle: String {
        if error != nil { return "Setup Not Imported" }
        return failures.isEmpty ? "Setup Imported" : "Setup Partly Imported"
    }

    public var noticeMessage: String {
        if let error { return error }
        var lines: [String] = []
        func count(_ section: Section, _ label: String) {
            let total = section.added.count + section.present.count
            if total > 0 { lines.append("\(label): \(total)") }
        }
        count(sources, "Sources")
        count(certificates, "Certificates")
        count(origins, "Apps to follow")
        if pairing == .imported || pairing == .present { lines.append("Pairing file: imported") }
        let failures = failures
        if let first = failures.first {
            lines.append("Not imported: \(failures.count). \(first.item): \(first.reason)")
        }
        return lines.isEmpty ? "The setup file had nothing in it." : lines.joined(separator: "\n")
    }
}
