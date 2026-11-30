import EiderCore
import Foundation

/// An app installed from the App Store section records its listing's address
/// as where it came from (`InstalledApp.origin`), the way an app from a source
/// records the source. That address is what Updates checks later.
public enum StoreOrigin {
    public static let sourceName = "App Store"

    public static func origin(for listing: StoreListing) -> InstallOrigin {
        InstallOrigin(sourceURL: listing.requestURL, entryID: listing.bundleID, entryName: listing.name)
    }

    /// The listing id and storefront in `https://apps.apple.com/<cc>/app/id<digits>`.
    public static func parse(_ url: URL?) -> (id: Int64, countryCode: String)? {
        guard let url, url.scheme == "https", url.host() == "apps.apple.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0].count == 2, parts[1] == "app",
              let last = parts.last, last.hasPrefix("id"), let id = Int64(last.dropFirst(2)) else { return nil }
        return (id, parts[0].uppercased())
    }

    public static func isStore(_ url: URL?) -> Bool { parse(url) != nil }
}

/// The listings last read for the installed App Store apps, by installed
/// bundle id, kept on disk so the Updates page needs no network to draw.
public struct StoreListingCache: Codable, Sendable, Equatable {
    public var listings: [String: StoreListing] = [:]
    public var checkedAt: Date?

    public init(listings: [String: StoreListing] = [:], checkedAt: Date? = nil) {
        self.listings = listings
        self.checkedAt = checkedAt
    }

    public static func load(from file: URL) -> StoreListingCache {
        guard let data = try? Data(contentsOf: file),
              let cache = try? JSONDecoder().decode(StoreListingCache.self, from: data) else { return StoreListingCache() }
        return cache
    }

    public func save(to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}

public enum StoreUpdateChecker {
    public typealias Lookup = @Sendable (_ id: Int64, _ countryCode: String) async throws -> StoreListing?

    /// One offer per installed App Store app whose saved listing shows a newer
    /// version, in the order of `installed`, in the shape the Updates page
    /// already draws for sources.
    public static func offers(installed: [InstalledApp], listings: [String: StoreListing]) -> [AvailableUpdate] {
        installed.compactMap { app in
            guard StoreOrigin.isStore(app.origin?.sourceURL), let listing = listings[app.bundleID],
                  let version = listing.version,
                  AppVersion.isNewer(version: version, build: nil, than: app.version, build: nil) else { return nil }
            let offered = CatalogVersion(version: version, notes: listing.releaseNotes, downloadURL: listing.requestURL,
                                         size: listing.fileSizeBytes, minOSVersion: listing.minimumOSVersion)
            var entry = CatalogApp(bundleID: listing.bundleID, name: listing.name, versions: [offered])
            entry.developerName = listing.sellerName
            entry.iconURL = listing.artworkURL
            return AvailableUpdate(installed: app, sourceURL: listing.requestURL, sourceName: StoreOrigin.sourceName,
                                   app: entry, version: offered)
        }
    }

    /// Reads the current listing of every installed App Store app. A lookup
    /// that fails keeps the listing saved before; an app no longer installed
    /// drops out.
    public static func refresh(installed: [InstalledApp], saved: [String: StoreListing], lookup: Lookup) async -> [String: StoreListing] {
        var fresh: [String: StoreListing] = [:]
        for app in installed {
            guard let target = StoreOrigin.parse(app.origin?.sourceURL) else { continue }
            if let listing = try? await lookup(target.id, target.countryCode) {
                fresh[app.bundleID] = listing
            } else if let old = saved[app.bundleID] {
                fresh[app.bundleID] = old
            }
        }
        return fresh
    }

    /// Catalog offers and App Store offers as one list in library order. An
    /// app that came from the App Store takes the App Store's offer over a
    /// source that happens to list the same bundle id.
    public static func merge(catalog: [AvailableUpdate], store: [AvailableUpdate], installed: [InstalledApp]) -> [AvailableUpdate] {
        let fromCatalog = Dictionary(catalog.map { ($0.installed.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        let fromStore = Dictionary(store.map { ($0.installed.bundleID, $0) }, uniquingKeysWith: { first, _ in first })
        return installed.compactMap { fromStore[$0.bundleID] ?? fromCatalog[$0.bundleID] }
    }
}

/// How an App Store listing stands on this Mac, for the section's own pages.
public enum StoreListingStatus: Equatable, Sendable {
    case notInstalled
    /// The fetched IPA is being installed; progress 0...1 and what it is doing.
    case installing(fraction: Double, message: String)
    /// The last install of the fetched IPA failed, in the installer's words.
    case installFailed(String)
    case installed(version: String)
    /// Installed from the App Store section, and the listing is newer.
    case updateAvailable(from: String, to: String)
}

extension AppModel {
    /// The newest install of this listing's fetched IPA in the activity list.
    func storeInstall(of listing: StoreListing) -> ActivityItem? {
        activity.items.first {
            if case .storeIPA(_, let installing, _) = $0.request { return installing.id == listing.id }
            return false
        }
    }

    /// What the App Store page says beside the button. The install runs in
    /// Activity like any other, but the page that asked for it has to show it:
    /// in 0.1.17 it kept offering Install after the app was in place, and the
    /// owner installed the same app twice.
    public func storeStatus(of listing: StoreListing) -> StoreListingStatus {
        if let item = storeInstall(of: listing) {
            if item.isPending { return .installing(fraction: item.fraction, message: item.message) }
            if case .failed(_, let message) = item.state { return .installFailed(message) }
        }
        guard let local = installedByBundleID[listing.bundleID] else { return .notInstalled }
        if StoreOrigin.isStore(local.origin?.sourceURL), let version = listing.version,
           AppVersion.isNewer(version: version, build: nil, than: local.version, build: nil) {
            return .updateAvailable(from: local.version, to: version)
        }
        return .installed(version: local.version)
    }

    /// The installed copy of a listing's app, if any, to open it.
    public func installedApp(for listing: StoreListing) -> InstalledApp? {
        installedByBundleID[listing.bundleID]
    }

    /// Update from the App Store page: asks the bot for the listing's version
    /// and installs it over the app, as the Updates page does.
    public func updateFromStorePage(_ listing: StoreListing) {
        guard let local = installedByBundleID[listing.bundleID], !isUpdating(local.bundleID) else { return }
        appStore.requestUpdate(listing, replacing: local.bundleID)
    }
}
