import Foundation

// The download, ported from ipatool's appstore_download.go (majd/ipatool, MIT,
// 3b02b4c). ipatool downloads to <name>.tmp and copies every entry into a new
// archive with the metadata added; here the download is patched in place, so a
// multi-GB IPA is written once.

extension AppStoreClient {
    public func download(_ app: AppStoreApp, version: AppStoreVersion?, account: AppStoreAccount, into directory: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> AppStoreDownload {
        let session = try StoreSession.decode(account.session)
        let item = try await downloadItem(app, account: account, session: session, version: version?.id)
        guard !item.sinfs.isEmpty else {
            throw AppStoreError.server("Apple's download answer has no sinf for this account, so the app could not run.")
        }
        let externalID = item.externalVersionID ?? version?.id ?? "current"

        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw AppStoreError.server("Could not create \(directory.path): \(error.localizedDescription)")
        }
        // Keyed by external version id so an interrupted download of the same version resumes.
        let partial = directory.appendingPathComponent(
            "\(Self.fileSafe(item.bundleID))_\(app.id)_\(Self.fileSafe(externalID)).ipa.part")
        do {
            try await transport.download(AppStoreHTTPRequest(url: item.url, headers: ["User-Agent": Store.userAgent]),
                                         to: partial, progress: progress)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AppStoreError.server("The download stopped: \(error.localizedDescription). Try again to resume it.")
        }

        let patched: IPAPatcher.Result
        do {
            patched = try IPAPatcher.patch(partial, metadata: try Self.iTunesMetadata(item.metadata, account: account),
                                           sinfs: item.sinfs)
        } catch {
            // A package that does not open, or is not an iPhone app, is not worth resuming.
            try? files.removeItem(at: partial)
            throw error
        }
        let displayVersion = patched.displayVersion ?? item.displayVersion ?? externalID
        let destination = directory.appendingPathComponent(
            "\(Self.fileSafe(item.bundleID))_\(app.id)_\(Self.fileSafe(displayVersion)).ipa")
        do {
            if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
            try files.moveItem(at: partial, to: destination)
        } catch {
            throw AppStoreError.server("Could not move the download into place: \(error.localizedDescription)")
        }
        return AppStoreDownload(ipa: destination, bundleID: patched.bundleID ?? item.bundleID,
                                displayVersion: displayVersion, externalVersionID: externalID)
    }

    /// The answer's metadata plus the account, as the App Store writes
    /// iTunesMetadata.plist (ipatool's writeMetadata: apple-id and userName).
    static func iTunesMetadata(_ metadata: Data, account: AppStoreAccount) throws -> Data {
        var values = (try? PropertyListSerialization.propertyList(from: metadata, format: nil)) as? [String: Any] ?? [:]
        values["apple-id"] = account.email
        values["userName"] = account.email
        return try Plist.binary(values)
    }

    static func fileSafe(_ text: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_")
        let cleaned = String(text.map { allowed.contains($0) ? $0 : "-" })
        return cleaned.isEmpty || cleaned.allSatisfy({ $0 == "." }) ? "app" : cleaned
    }
}
