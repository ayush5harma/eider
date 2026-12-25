import Foundation

/// What tells one certificate entry from another. Not the .p12's bytes: every
/// export of the same identity is encrypted with a fresh salt.
public struct SetupCertificateIdentity: Equatable, Sendable {
    public let commonName: String
    public let expires: Date
    public let profileUUID: String

    public init(commonName: String, expires: Date, profileUUID: String) {
        self.commonName = commonName
        self.expires = expires
        self.profileUUID = profileUUID
    }
}

public struct SetupStoredCertificate: Sendable {
    public let id: UUID
    public let name: String
    public let identity: SetupCertificateIdentity

    public init(id: UUID, name: String, identity: SetupCertificateIdentity) {
        self.id = id
        self.name = name
        self.identity = identity
    }
}

/// The parts of an installed-app record the import reads and writes. The app's
/// own record keeps what else it knows (certificate, icon).
public struct SetupAppRecord: InstalledRecord, Equatable {
    public var bundleID: String
    public var name: String
    public var version: String
    public var build: String
    public var origin: InstallOrigin?
    public var installedAt: Date
    public var sourceURL: URL? { origin?.sourceURL }

    public init(bundleID: String, name: String, version: String, build: String, origin: InstallOrigin?, installedAt: Date) {
        self.bundleID = bundleID
        self.name = name
        self.version = version
        self.build = build
        self.origin = origin
        self.installedAt = installedAt
    }
}

/// The app's stores, as far as the import needs them: the same ones the
/// Sources, Certificates, pairing and Library screens use. The Keychain and the
/// signer live in the app, so what decides "added" or "present" is here, where
/// it is tested on the Mac.
public protocol SetupTarget: Sendable {
    func sourceURLs() async throws -> [URL]
    func addSource(_ url: URL) async throws

    /// Only certificates whose files and password can still be read.
    func certificates() async throws -> [SetupStoredCertificate]
    /// Opens the .p12 and checks it against the profile; throws what the signer refuses.
    func identity(of certificate: SetupFile.Certificate) async throws -> SetupCertificateIdentity
    func addCertificate(_ certificate: SetupFile.Certificate) async throws -> SetupStoredCertificate
    func makeDefaultCertificate(_ id: UUID) async throws

    func pairingFile() async -> Data?
    /// Validates and stores, as the pairing setup screen does.
    func storePairingFile(_ data: Data) async throws

    func appRecord(bundleID: String) async throws -> SetupAppRecord?
    /// Replaces the record with the same bundle id.
    func saveAppRecord(_ record: SetupAppRecord) async throws
}

public enum SetupImporter {
    /// Sources go last: they are the only step that waits on the network, so an
    /// app closed midway has already stored everything local.
    public static func importing(
        _ file: SetupFile, ownBundleID: String, into target: some SetupTarget, now: Date = Date()
    ) async -> SetupResult {
        var result = SetupResult(importedAt: now)
        await certificates(file.certificates, into: target, &result.certificates)
        result.pairing = await pairing(file.pairingFile, into: target)
        await origins(file.origins, ownBundleID: ownBundleID, into: target, now: now, &result.origins)
        await sources(file.sources, into: target, &result.sources)
        return result
    }

    private static func sources(_ entries: [SetupFile.Entry<URL>], into target: some SetupTarget, _ section: inout SetupResult.Section) async {
        for entry in entries {
            switch entry {
            case .invalid(let item, let reason):
                section.fail(item, reason)
            case .value(let url):
                do {
                    if try await target.sourceURLs().contains(url) {
                        section.present.append(url.absoluteString)
                    } else {
                        try await target.addSource(url)
                        section.added.append(url.absoluteString)
                    }
                } catch {
                    section.fail(url.absoluteString, error.localizedDescription)
                }
            }
        }
    }

    private static func certificates(
        _ entries: [SetupFile.Entry<SetupFile.Certificate>], into target: some SetupTarget, _ section: inout SetupResult.Section
    ) async {
        for (index, entry) in entries.enumerated() {
            switch entry {
            case .invalid(let item, let reason):
                section.fail(item, reason)
            case .value(let certificate):
                do {
                    let identity = try await target.identity(of: certificate)
                    let stored: SetupStoredCertificate
                    if let existing = try await target.certificates().first(where: { $0.identity == identity }) {
                        stored = existing
                        section.present.append(stored.name)
                    } else {
                        stored = try await target.addCertificate(certificate)
                        section.added.append(stored.name)
                    }
                    if certificate.makeDefault { try await target.makeDefaultCertificate(stored.id) }
                } catch {
                    // No signer message holds the password today; this keeps it so.
                    var reason = error.localizedDescription
                    if !certificate.password.isEmpty {
                        reason = reason.replacingOccurrences(of: certificate.password, with: "[password]")
                    }
                    section.fail("index \(index)", reason)
                }
            }
        }
    }

    private static func pairing(_ entry: SetupFile.Entry<Data>?, into target: some SetupTarget) async -> SetupResult.Pairing {
        switch entry {
        case nil:
            return .absent
        case .invalid(_, let reason):
            return .failed(reason)
        case .value(let data):
            if await target.pairingFile() == data { return .present }
            do {
                try await target.storePairingFile(data)
                return .imported
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    private static func origins(
        _ entries: [SetupFile.Entry<SetupFile.Origin>], ownBundleID: String, into target: some SetupTarget, now: Date,
        _ section: inout SetupResult.Section
    ) async {
        for entry in entries {
            switch entry {
            case .invalid(let item, let reason):
                section.fail(item, reason)
            case .value(let origin):
                // Eider follows itself (SelfUpdate); a record under its own id would list it in Library.
                if origin.bundleIdentifier == ownBundleID {
                    section.present.append(origin.bundleIdentifier)
                    continue
                }
                do {
                    let existing = try await target.appRecord(bundleID: origin.bundleIdentifier)
                    let record = merged(origin, into: existing, now: now)
                    if record != existing { try await target.saveAppRecord(record) }
                    if existing == nil {
                        section.added.append(origin.bundleIdentifier)
                    } else {
                        section.present.append(origin.bundleIdentifier)
                    }
                } catch {
                    section.fail(origin.bundleIdentifier, error.localizedDescription)
                }
            }
        }
    }

    /// The record after the file has had its say. Applying the same entry to the
    /// result changes nothing.
    static func merged(_ origin: SetupFile.Origin, into existing: SetupAppRecord?, now: Date) -> SetupAppRecord {
        var listed = InstallOrigin(sourceURL: origin.sourceURL, entryID: origin.bundleIdentifier, entryName: origin.name)
        // An entry Eider installed from may be listed under another id than the app
        // runs under (InstallOrigin); the file cannot say which, so keep what is known.
        if let known = existing?.origin, known.sourceURL == origin.sourceURL,
           known.entryName.map(CatalogApp.nameKey) == CatalogApp.nameKey(origin.name) {
            listed = known
        }
        // The file has no build number; an old one would be compared against a new version.
        let sameVersion = existing?.version == origin.version
        return SetupAppRecord(
            bundleID: origin.bundleIdentifier, name: origin.name, version: origin.version,
            build: sameVersion ? existing?.build ?? "" : "", origin: listed,
            installedAt: sameVersion ? existing?.installedAt ?? now : now)
    }
}
