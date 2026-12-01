#if DEBUG
import EiderCore
import Foundation

/// Debug builds only: opens a screen from the environment so screenshots can
/// be taken in a simulator without scripting taps (the Mac app's
/// SnapshotRunner plays the same part). `simctl launch` passes these as
/// SIMCTL_CHILD_EIDER_*:
///
///   EIDER_ADD_SOURCE  an https source to add first, through the normal add path
///   EIDER_SCREEN      browse, search, detail, install, library, updates,
///                     updates-cleared, sources, certificates, add-certificate,
///                     settings
///   EIDER_SELF_SOURCE read by MobileModel, not by this driver: the address that stands in
///                     for Eider's own source (a loopback fixture listing this app's bundle
///                     id with a higher version). Launch `sources` without EIDER_ADD_SOURCE
///                     to see the "Get Eider Updates" card, `updates` with
///                     EIDER_ADD_SOURCE set to the same address to see the self row,
///                     `settings` for the About row
///   EIDER_SETTINGS_SCROLL  `about`: read by SettingsView, scrolls the open sheet to About
///   EIDER_APP         the app name for detail and install (default: the first)
///   EIDER_SEARCH      the search text for `search`
///   EIDER_SEED_INSTALLED  any value: record EIDER_APP as installed at 0.1, so
///                     Library and Updates have a row (`updates-cleared` then
///                     removes it again, to show the badge follows the list)
///
/// `install` downloads the app through DownloadManager like Get does, so pick
/// a small one.
@MainActor
enum ScreenshotDriver {
    static func run(_ model: MobileModel, environment: [String: String] = ProcessInfo.processInfo.environment) async {
        if let raw = environment["EIDER_ADD_SOURCE"], let url = URL(string: raw),
           !model.sources.contains(where: { $0.url == url }) {
            await model.addSource(url)
        }
        guard let screen = environment["EIDER_SCREEN"] else { return }
        // The index is built detached after the catalog loads.
        for _ in 0..<100 where model.browseResults.isEmpty && !model.catalog.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let entry = environment["EIDER_APP"].flatMap { name in
            model.browseResults.first { $0.app.name == name }
        } ?? model.browseResults.first

        // A simulator cannot install a signed app, so Library, Updates and the
        // installed states of an app page are drawn from a record written here.
        var seeded: InstalledApp?
        if environment["EIDER_SEED_INSTALLED"]?.isEmpty == false, let entry {
            let record = InstalledApp(
                bundleID: entry.app.bundleID, name: entry.app.name, version: "0.1", build: "1",
                sourceURL: entry.sourceURL,
                origin: InstallOrigin(sourceURL: entry.sourceURL, entryID: entry.app.bundleID, entryName: entry.app.name),
                installedAt: Date(), certificateID: nil, iconURL: entry.app.iconURL)
            try? await model.library.record(record)
            await model.reloadLibrary()
            seeded = record
        }

        switch screen {
        case "updates-cleared":
            // The owner's stale badge: an update that leaves the list must leave the tab badge too.
            model.tab = .updates
            try? await Task.sleep(for: .seconds(2))
            if let seeded { await model.forget(seeded) }
        case "browse":
            model.tab = .browse
        case "search":
            model.tab = .browse
            model.filter.text = environment["EIDER_SEARCH"] ?? ""
        case "detail":
            model.tab = .browse
            if let entry { model.browsePath = [AppRoute(id: entry.id)] }
        case "install":
            model.tab = .browse
            if let entry {
                model.browsePath = [AppRoute(id: entry.id)]
                await model.get(entry)
            }
        case "library": model.tab = .library
        case "updates": model.tab = .updates
        case "sources": model.tab = .sources
        case "certificates": model.tab = .certificates
        case "add-certificate":
            model.tab = .certificates
            model.addingCertificate = true
        case "settings":
            model.showingSettings = true
        default:
            break
        }
    }
}
#endif
