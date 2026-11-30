import EiderKit
import Foundation

/// The App Store side of `eider list`, `eider update` and `eider appstore get`.
/// An app installed from the App Store section is checked against Apple's
/// current listing: the saved copies of the sources know nothing about it.
enum StoreCLI {
    /// The same file the Mac app keeps, so both draw the same offers offline.
    static var listingsFile: URL { EiderPaths().telegram.appendingPathComponent("listings.json") }

    /// The current listing of every installed App Store app, by installed
    /// bundle id. No request is made when none is installed; a lookup that
    /// fails keeps the listing saved before.
    static func listings(installed: [InstalledApp]) async -> [String: StoreListing] {
        guard installed.contains(where: { StoreOrigin.isStore($0.origin?.sourceURL) }) else { return [:] }
        let saved = StoreListingCache.load(from: listingsFile)
        let search = StoreSearch()
        let fresh = await StoreUpdateChecker.refresh(installed: installed, saved: saved.listings) { id, countryCode in
            try await search.lookup(id: id, countryCode: countryCode)
        }
        StoreListingCache(listings: fresh, checkedAt: Date()).save(to: listingsFile)
        return fresh
    }

    static func requireTool() throws -> TelegramTool {
        guard let tool = TelegramTool.locate() else {
            throw OperationFailure(code: "appstore.tdl_missing",
                                   message: "tdl is not installed. Run `eider appstore telegram setup` to download it into Eider's folder.")
        }
        return tool
    }

    /// Asks the bot for `listing` and saves its answer, saying on stderr where it is.
    static func fetch(_ listing: StoreListing, into directory: URL? = nil, quiet: Bool) async throws -> FetchedIPA {
        let tool = try requireTool()
        let directory = directory ?? EiderPaths().telegram.appendingPathComponent("IPAs", isDirectory: true)
        return try await DecryptBot(bridge: tool).fetch(listing, into: directory) { progress in
            guard !quiet else { return }
            switch progress {
            case .sending: writeError("Asking @\(DecryptBot.username) for \(listing.name) ...")
            case .waiting(let words?): writeError("Bot: \(words)")
            case .waiting(nil): writeError("Sent. Waiting for the bot ...")
            case .downloading(let fraction) where fraction == 0: writeError("Downloading ...")
            case .downloading: break
            }
        }
    }

    /// Installs a fetched IPA and records the listing's address as where the
    /// app came from, as the Mac app does. `replacing` is the installed app it
    /// updates: its options and data are kept.
    static func install(_ fetched: FetchedIPA, listing: StoreListing, replacing: InstalledApp? = nil,
                        output: Output) async throws -> InstalledApp {
        var options = replacing?.options ?? InstallOptions()
        if let replacing {
            options.resetData = false
            options.force = false
            options.replacingBundleID = replacing.bundleID
        }
        options.sourceURL = listing.requestURL
        options.origin = StoreOrigin.origin(for: listing)
        return try await AppOperations().install(localIPA: fetched.ipa, options: options, onEvent: output.progressHandler())
    }
}
