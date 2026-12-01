import EiderCore
import Foundation

/// Eider updating itself through its own source (docs/IOS.md, "Updating Eider
/// itself"). The running app is one more installed app for the update check
/// only: it is never written to the library and never listed in Library.
extension MobileModel {
    static let selfOfferDismissedKey = "selfUpdateOfferDismissed"

    /// The bundle id this copy runs under. The person may have signed Eider under
    /// an id of their own, and an update must keep it.
    var runningBundleID: String { Bundle.main.bundleIdentifier ?? SelfUpdate.entryID }

    /// Eider's source address. A debug build reads `EIDER_SELF_SOURCE` so a
    /// simulator can stand a loopback fixture in for the official URL, which does
    /// not exist before the first release; release builds cannot be redirected.
    var selfSourceURL: URL {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["EIDER_SELF_SOURCE"], let url = URL(string: raw) { return url }
        #endif
        return SelfUpdate.sourceURL
    }

    /// The running app as an installed record, built from Bundle.main each time.
    var runningApp: InstalledApp {
        let info = Bundle.main.infoDictionary
        let build = info?["CFBundleVersion"] as? String ?? ""
        return InstalledApp(
            bundleID: runningBundleID, name: SelfUpdate.entryName,
            version: info?["CFBundleShortVersionString"] as? String ?? build, build: build,
            sourceURL: nil, origin: SelfUpdate.origin(sourceURL: selfSourceURL),
            installedAt: Date(), certificateID: nil, iconURL: nil)
    }

    /// What the update check runs over: the library's records, with the running
    /// app added. A library record under the running id (an install from before
    /// this rule) gives way, so Eider is never offered twice.
    func updateCandidates() -> [InstalledApp] {
        let running = runningBundleID
        return installed.filter { $0.bundleID != running } + [runningApp]
    }

    func isOwn(_ offer: UpdateOffer<InstalledApp>) -> Bool { offer.installed.bundleID == runningBundleID }

    var selfOffer: UpdateOffer<InstalledApp>? { updates.first(where: isOwn) }

    var selfUpdateStatus: SelfUpdate.Status {
        SelfUpdate.status(sources: sources.map(\.url), availableVersion: selfOffer?.version.version, sourceURL: selfSourceURL)
    }

    /// The Sources card: Eider's source is not added and the person has not said Not Now.
    var showsSelfSourceCard: Bool {
        !selfOfferDismissed && selfUpdateStatus == .sourceNotAdded
    }

    /// Always through the person's tap: Eider ships with no sources and never adds one by itself.
    func addSelfSource() async {
        await addSource(selfSourceURL)
    }
}
