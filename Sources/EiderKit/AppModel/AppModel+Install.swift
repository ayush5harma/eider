import Foundation

extension DeepLink {
    /// The full address the link carries, shown whole before anything happens.
    public var url: URL {
        switch self {
        case .addSource(let url), .install(let url): return url
        }
    }

    public var verb: String {
        switch self {
        case .addSource: return "add this source"
        case .install: return "download and install this app"
        }
    }
}

extension AppModel {
    // MARK: Install options

    /// Every install, from any entry point, goes through the options sheet
    /// first, which starts from the choices confirmed last.
    public func requestInstall(_ request: InstallRequest) {
        pendingInstall = PendingInstall(
            request: request,
            draft: InstallOptionsDraft(destination: settings.defaultInstallLocation, remembered: settings.lastInstallOptions))
    }

    public func confirmPendingInstall() {
        guard let pending = pendingInstall else { return }
        pendingInstall = nil
        rememberInstallOptions(pending.draft.remembered)
        activity.start(pending.request, options: pending.draft.options())
        // An app from the App Store section installs under the eyes of the
        // page that fetched it, which shows the progress and then Open.
        if case .storeIPA = pending.request, selection == .appStore { return }
        selection = .activity
    }

    public func cancelPendingInstall() {
        pendingInstall = nil
    }

    // MARK: Files and links from outside

    /// Local `.ipa` files from a drop, File > Install IPA or opening a document.
    /// Returns whether anything was taken.
    @discardableResult
    public func handleFiles(_ urls: [URL]) -> Bool {
        guard let ipa = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "ipa" }) else { return false }
        requestInstall(.localIPA(ipa))
        return true
    }

    /// Opened URLs: `eider://` links wait for confirmation, `.ipa` files go to
    /// the options sheet. Links are untrusted input (any web page can send one).
    public func handleOpened(_ urls: [URL]) {
        for url in urls {
            if url.isFileURL { handleFiles([url]) } else { handleDeepLink(url) }
        }
    }

    public func handleDeepLink(_ url: URL) {
        guard let link = DeepLink.parse(url) else {
            errorMessage = "Eider could not use that link: \(url.absoluteString)"
            return
        }
        pendingLink = link
    }

    /// The person saw the full address and agreed. An install link still goes
    /// through the options sheet, so nothing installs from one click.
    public func confirmPendingLink() async {
        guard let link = pendingLink else { return }
        pendingLink = nil
        switch link {
        case .addSource(let url):
            selection = .sources
            await addSource(url)
        case .install(let url):
            requestInstall(.url(url))
        }
    }

    public func dismissPendingLink() {
        pendingLink = nil
    }

    // MARK: Settings

    /// A settings file that cannot be written must not stop the install, so
    /// this only reports.
    func rememberInstallOptions(_ options: RememberedInstallOptions) {
        guard settings.lastInstallOptions != options else { return }
        var updated = settings
        updated.lastInstallOptions = options
        do {
            try updated.save(to: paths)
            settings = updated
        } catch {
            errorMessage = "Could not remember the install options: \(error.localizedDescription)"
        }
    }

    /// Settings > Reset Install Options: the next sheet starts from Eider's own defaults.
    public func forgetInstallOptions() {
        var updated = settings
        updated.lastInstallOptions = nil
        do {
            try updated.save(to: paths)
            settings = updated
        } catch {
            errorMessage = "Could not save the setting: \(error.localizedDescription)"
        }
    }

    public func setDefaultInstallLocation(_ url: URL) {
        var updated = settings
        updated.defaultInstallLocation = url
        do {
            try updated.save(to: paths)
            settings = updated
        } catch {
            errorMessage = "Could not save the setting: \(error.localizedDescription)"
        }
    }

    // MARK: Help

    public func checkForUpdates() async {
        releaseCheck = .checking
        releaseCheck = await releaseChecker.run()
    }

    public func dismissReleaseCheck() {
        // A running update keeps its sheet: closing it would hide a replace in progress.
        guard !appUpdate.isWorking else { return }
        releaseCheck = .idle
        appUpdate = .idle
    }

    /// Replaces `bundle` (the running app) with the version the last check found.
    /// True when the new version is in place and the app should relaunch.
    @discardableResult
    public func installAppUpdate(replacing bundle: URL = Bundle.main.bundleURL) async -> Bool {
        guard case .newer(let version, _, let download?) = releaseCheck, !appUpdate.isWorking else { return false }
        // The update moves the running app to the Trash; an install in flight is
        // using the helper libraries inside it.
        guard activity.pendingCount == 0 else {
            appUpdate = .failed("Wait for the installs in Activity to finish, then update.")
            return false
        }
        appUpdate = .downloading(fraction: nil)
        do {
            try await appUpdater.install(version: version, asset: download, replacing: bundle) { [weak self] state in
                Task { @MainActor in
                    // Progress arrives on its own tasks; never let a late one undo the end state.
                    guard let self, self.appUpdate.isWorking else { return }
                    self.appUpdate = state
                }
            }
            appUpdate = .installed(version: version, bundle: bundle)
            return true
        } catch is CancellationError {
            appUpdate = .idle
            return false
        } catch let failure as AppUpdateFailure {
            appUpdate = .failed(failure.description)
            return false
        } catch {
            appUpdate = .failed("Could not update: \(OperationFailure.wrap(error).message)")
            return false
        }
    }
}
