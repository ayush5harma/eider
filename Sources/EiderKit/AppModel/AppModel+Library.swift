import Foundation

extension AppModel {
    // MARK: Library

    public func hasUpdate(_ app: InstalledApp) -> Bool {
        updates[app.bundleID] != nil
    }

    /// From Library the person is taken to Activity; the Updates page shows
    /// the progress in the row instead and stays where it is.
    public func update(_ app: InstalledApp, showActivity: Bool = true) {
        guard !isUpdating(app.bundleID) else { return }
        if let offer = updates[app.bundleID], StoreOrigin.isStore(offer.sourceURL) {
            Task { await updateFromStore([offer]) }
            // The wait on the bot shows in the Updates row; Activity only has the install.
            if showActivity { selection = .updates }
            return
        }
        activity.start(.update(bundleID: app.bundleID, name: app.name))
        if showActivity { selection = .activity }
    }

    /// Every update, one after another: those from sources through Activity,
    /// those from the App Store through the bot's queue.
    public func updateAll() {
        let waiting = updateList.filter { !isUpdating($0.installed.bundleID) }
        let fromStore = waiting.filter { StoreOrigin.isStore($0.sourceURL) }
        let requests = waiting.filter { !StoreOrigin.isStore($0.sourceURL) }
            .map { InstallRequest.update(bundleID: $0.installed.bundleID, name: $0.installed.name) }
        if !requests.isEmpty { activity.startInSequence(requests) }
        if !fromStore.isEmpty { Task { await updateFromStore(fromStore) } }
    }

    /// Asks the bot for each App Store update. Telegram must be signed in:
    /// if it is not, the person is taken to the section that signs it in.
    func updateFromStore(_ offers: [AvailableUpdate]) async {
        if appStore.account != .signedIn { await appStore.refreshAccount() }
        guard appStore.account == .signedIn else {
            errorMessage = "Sign in to Telegram in the App Store section to update \(offers.count == 1 ? offers[0].installed.name : "these apps")."
            selection = .appStore
            return
        }
        for offer in offers {
            guard let listing = appStore.saved.listings[offer.installed.bundleID] else { continue }
            appStore.requestUpdate(listing, replacing: offer.installed.bundleID)
        }
    }

    /// A fetched IPA: an update installs at once with the options the app was
    /// installed with (as a source update does); a new app goes to the options
    /// sheet, so nothing new installs until the person confirms there.
    func handleFetched(_ fetched: FetchedIPA, listing: StoreListing, replacing: String?) {
        if let replacing, let installed = installedByBundleID[replacing] {
            var options = installed.options
            options.resetData = false
            options.force = false
            options.replacingBundleID = installed.bundleID
            activity.start(.storeIPA(fetched.ipa, listing: listing, replacing: replacing), options: options)
        } else if pendingInstall == nil {
            requestInstall(.storeIPA(fetched.ipa, listing: listing, replacing: nil))
        }
    }

    /// The running or queued update of this app, if any.
    public func updateActivity(for bundleID: String) -> ActivityItem? {
        activity.items.first {
            guard $0.isPending else { return false }
            switch $0.request {
            case .update(let id, _): return id == bundleID
            case .storeIPA(_, _, let replacing): return replacing == bundleID
            case .catalog, .url, .localIPA: return false
            }
        }
    }

    public func isUpdating(_ bundleID: String) -> Bool {
        updateActivity(for: bundleID) != nil || appStore.updateState(replacing: bundleID) != nil
    }

    public func uninstall(_ app: InstalledApp, removeData: Bool) async {
        do {
            try await backend.uninstall(bundleID: app.bundleID, removeData: removeData)
        } catch {
            report(error)
        }
        await reload()
    }

    /// Runs `LaunchProbe`, which opens the app, so the sheet can say what happened.
    public func diagnose(_ app: InstalledApp) async {
        diagnosis = .running(appName: app.name)
        let result = await backend.diagnose(app)
        diagnosis = .finished(appName: app.name, result: result)
    }

    public func dismissDiagnosis() {
        diagnosis = .idle
    }

    // MARK: Browse

    /// The sentence under the Install button. The download module records the
    /// first SHA-256 it sees for an address and refuses a different file later.
    public func integrityNote(for version: CatalogVersion) -> String {
        version.sha256 == nil
            ? "This source does not supply a hash. The first download is recorded, and a later download that differs is refused."
            : "This source supplies a SHA-256. The download is checked against it before anything is installed."
    }
}
