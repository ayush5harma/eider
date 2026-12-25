import EiderCore
import Foundation

/// The setup file a Mac copies into Documents (docs/IOS.md, "Setup file").
/// EiderCore reads, deletes and imports it; this hands it the app's stores.
extension MobileModel {
    /// At launch and at every return to the front.
    func importSetupFile() async {
        // Two iPad windows become active together.
        guard !isImportingSetup else { return }
        isImportingSetup = true
        defer { isImportingSetup = false }
        do {
            try paths.ensureMobile()
        } catch {
            report(error)
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let result = await SetupInbox.run(
            in: documents, ownBundleID: runningBundleID, target: MobileSetupTarget(model: self))
        else { return }
        await reloadCatalog()
        await reloadLibrary()
        await reloadCertificates()
        setupResult = result
        if result.pairing != .absent { await checkInstallSetup() }
    }
}

@MainActor
private struct MobileSetupTarget: SetupTarget {
    let model: MobileModel

    func sourceURLs() async throws -> [URL] {
        try await model.sourceStore.sources.map(\.url)
    }

    /// The store's own add, as the Sources tab's, without its alert: the
    /// reason goes into the result.
    func addSource(_ url: URL) async throws {
        try await model.sourceStore.add(url: url)
    }

    func certificates() async throws -> [SetupStoredCertificate] {
        var found: [SetupStoredCertificate] = []
        for record in try await model.certificateStore.index().certificates {
            // One whose files or Keychain password are gone cannot sign, so it does not count as present.
            guard (try? await model.certificateStore.material(for: record.id)) != nil else { continue }
            found.append(Self.stored(record))
        }
        return found
    }

    func identity(of certificate: SetupFile.Certificate) async throws -> SetupCertificateIdentity {
        let profile = try ProvisioningProfile.parse(certificate.provision)
        let summary = try await model.signer.inspect(CertificateMaterial(
            p12: certificate.p12, password: certificate.password, provision: certificate.provision))
        return SetupCertificateIdentity(
            commonName: summary.commonName, expires: summary.certificateExpires, profileUUID: profile.uuid)
    }

    func addCertificate(_ certificate: SetupFile.Certificate) async throws -> SetupStoredCertificate {
        Self.stored(try await model.certificateStore.add(
            p12: certificate.p12, provision: certificate.provision, password: certificate.password, nickname: nil))
    }

    func makeDefaultCertificate(_ id: UUID) async throws {
        try await model.certificateStore.setDefault(id)
    }

    func pairingFile() async -> Data? {
        PairingKeychain.load()
    }

    func storePairingFile(_ data: Data) async throws {
        if let refusal = model.storePairingFile(data) { throw SetupRefusal(errorDescription: refusal) }
    }

    func appRecord(bundleID: String) async throws -> SetupAppRecord? {
        try await installed(bundleID).map {
            SetupAppRecord(
                bundleID: $0.bundleID, name: $0.name, version: $0.version, build: $0.build,
                origin: $0.origin, installedAt: $0.installedAt)
        }
    }

    func saveAppRecord(_ record: SetupAppRecord) async throws {
        let existing = try await installed(record.bundleID)
        try await model.library.record(InstalledApp(
            bundleID: record.bundleID, name: record.name, version: record.version, build: record.build,
            sourceURL: record.sourceURL, origin: record.origin, installedAt: record.installedAt,
            certificateID: existing?.certificateID, iconURL: existing?.iconURL))
    }

    private func installed(_ bundleID: String) async throws -> InstalledApp? {
        try await model.library.installed().first { $0.bundleID == bundleID }
    }

    private static func stored(_ record: CertificateRecord) -> SetupStoredCertificate {
        SetupStoredCertificate(
            id: record.id, name: record.title,
            identity: SetupCertificateIdentity(
                commonName: record.commonName, expires: record.certificateExpires, profileUUID: record.profile.uuid))
    }
}

private struct SetupRefusal: LocalizedError {
    let errorDescription: String?
}
