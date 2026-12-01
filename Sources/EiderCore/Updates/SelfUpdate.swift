import Foundation

/// Eider for iOS updating itself, the way Feather offers its own repository:
/// the project publishes a one-app AltStore source, and the running app is
/// treated as one more installed app whose origin is that source's entry.
///
/// The origin matters because the person may have signed Eider under a bundle
/// id of their own: matching by origin finds the entry whatever id the app runs
/// under, and the update then keeps the running id (`UpdateOffer.installed`).
public enum SelfUpdate {
    /// The project's source. It lists only Eider for iOS, each version as an
    /// unsigned IPA on the project's GitHub releases.
    public static let sourceURL = URL(string: "https://ayush5harma.github.io/eider/apps.json")!
    /// The id and name the source lists the entry under (not necessarily the
    /// id this copy runs under).
    public static let entryID = "io.github.ayush5harma.EideriOS"
    public static let entryName = "Eider"

    /// Where the running Eider came from, as an `InstalledRecord` origin.
    /// `sourceURL` is a parameter so a debug build can point it at a fixture.
    public static func origin(sourceURL: URL = SelfUpdate.sourceURL) -> InstallOrigin {
        InstallOrigin(sourceURL: sourceURL, entryID: entryID, entryName: entryName)
    }

    /// Eider's own update comes only from its own source. `UpdateChecker` falls
    /// back to any source listing the same bundle id when the origin's source is
    /// absent, which is right for other apps but would let an unrelated source
    /// replace Eider itself with a different binary, so the offer for `ownBundleID`
    /// is dropped unless it comes from `sourceURL`. Other apps' offers pass through.
    public static func restrictingOwnOffer<Installed: InstalledRecord>(
        _ offers: [UpdateOffer<Installed>], ownBundleID: String, sourceURL: URL = SelfUpdate.sourceURL
    ) -> [UpdateOffer<Installed>] {
        offers.filter { $0.installed.bundleID != ownBundleID || $0.sourceURL == sourceURL }
    }

    /// Orders offers so the one for `ownBundleID` is last: installing Eider ends
    /// the app, so everything else must already be done. Stable otherwise.
    public static func ownOfferLast<Installed: InstalledRecord>(
        _ offers: [UpdateOffer<Installed>], ownBundleID: String
    ) -> [UpdateOffer<Installed>] {
        offers.filter { $0.installed.bundleID != ownBundleID } + offers.filter { $0.installed.bundleID == ownBundleID }
    }

    /// What Settings > About and the Sources card say about Eider's updates.
    public enum Status: Equatable, Sendable {
        /// Eider's source is not in the list: offer to add it.
        case sourceNotAdded
        /// The source is added and lists nothing newer.
        case upToDate
        case available(version: String)
    }

    public static func status(
        sources: [URL], availableVersion: String?, sourceURL: URL = SelfUpdate.sourceURL
    ) -> Status {
        guard sources.contains(sourceURL) else { return .sourceNotAdded }
        return availableVersion.map { .available(version: $0) } ?? .upToDate
    }
}
