import EiderAppStore
import Foundation
import Observation

/// What the App Store section searches with. `AppStoreClient` is the real one;
/// tests and snapshot runs use a stand-in, since a freshly built binary cannot
/// always reach Apple.
public protocol AppStoreSearching: Sendable {
    func search(_ term: String, countryCode: String, limit: Int) async throws -> [AppStoreApp]
}

extension AppStoreClient: AppStoreSearching {}

public enum AppStoreSearchState: Equatable, Sendable {
    case idle
    case searching
    case results([AppStoreApp])
    case failed(String)
}

/// Where the signed-in account stands. Search needs none of it; only Get does.
public enum AppStoreAccountState: Equatable, Sendable {
    case unknown
    /// ipatool is not installed: Eider drives it for sign-in and download and
    /// never installs it.
    case ipatoolMissing
    case signedOut
    case signedIn(IPAToolAccount)
    case failed(String)
}

public enum AppStoreDownloadState: Equatable, Sendable {
    case downloading(Double)
    case finished(AppStoreDownload)
    case failed(String)
}

/// The Sign In sheet. Non-nil while the sheet is open.
public struct AppStoreSignInState: Equatable, Sendable {
    public enum Step: Equatable, Sendable { case credentials, needsCode }
    public var step: Step = .credentials
    public var isWorking = false
    public var error: String?

    public init(step: Step = .credentials, isWorking: Bool = false, error: String? = nil) {
        self.step = step
        self.isWorking = isWorking
        self.error = error
    }
}

/// The App Store section: native search, the account state, and downloads
/// through whichever `AppStoreDownloading` is available. No SwiftUI here, as in
/// AppModel. Apple Account passwords only ever pass through `signIn` as an
/// argument: they are not stored, logged or kept on this model.
@MainActor @Observable
public final class AppStoreModel {
    public var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    public internal(set) var search = AppStoreSearchState.idle
    public var selected: AppStoreApp?
    public internal(set) var account = AppStoreAccountState.unknown
    public internal(set) var signIn: AppStoreSignInState?
    public internal(set) var downloads: [Int64: AppStoreDownloadState] = [:]
    /// A free app waiting for the person to agree that Get adds it to their purchases.
    public var pendingLicense: AppStoreApp?

    /// Set by `AppModel`: where a finished download goes next.
    @ObservationIgnored public var onDownloaded: ((AppStoreDownload) -> Void)?
    /// How long typing waits for the next key before a search runs. Tests set it to zero.
    @ObservationIgnored public var searchDebounce = Duration.milliseconds(350)
    /// Asked on every account refresh, so installing ipatool and choosing Check
    /// Again is enough. Nil when ipatool is not installed.
    @ObservationIgnored public var downloaderProvider: @Sendable () -> (any AppStoreDownloading)?

    @ObservationIgnored public let countryCode: String
    @ObservationIgnored public let downloadsDirectory: URL
    @ObservationIgnored private let searcherProvider: @Sendable () -> any AppStoreSearching
    @ObservationIgnored private var searcher: (any AppStoreSearching)?
    @ObservationIgnored private var downloader: (any AppStoreDownloading)?
    @ObservationIgnored private var session: (any IPAToolSignInSession)?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var accountGeneration = 0
    @ObservationIgnored private var downloadTasks: [Int64: Task<Void, Never>] = [:]

    static let searchLimit = 50

    /// The two-letter storefront of the person's region, "US" when the locale has none.
    public nonisolated static func defaultCountryCode(locale: Locale = .current) -> String {
        let region = locale.region?.identifier ?? ""
        return region.count == 2 && region.allSatisfy(\.isLetter) ? region.uppercased() : "US"
    }

    /// The defaults reach for Apple and ipatool lazily, so building an `AppModel`
    /// (every unit test does) touches neither.
    public init(
        downloadsDirectory: URL,
        countryCode: String = AppStoreModel.defaultCountryCode(),
        search: (@Sendable () -> any AppStoreSearching)? = nil,
        downloader: @escaping @Sendable () -> (any AppStoreDownloading)? = { IPATool.locate() }
    ) {
        self.downloadsDirectory = downloadsDirectory
        self.countryCode = countryCode
        self.searcherProvider = search ?? { AppStoreClient(guid: AppStoreDeviceGUID.stable()) }
        self.downloaderProvider = downloader
    }

    // MARK: Search

    private func queryChanged() {
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            search = .idle
            return
        }
        search = .searching
        searchTask = Task { [weak self] in
            if let delay = self?.searchDebounce, delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.runSearch(term, generation: generation)
        }
    }

    private func runSearch(_ term: String, generation: Int) async {
        let searcher = self.searcher ?? searcherProvider()
        self.searcher = searcher
        let outcome: AppStoreSearchState
        do {
            outcome = .results(try await searcher.search(term, countryCode: countryCode, limit: Self.searchLimit))
        } catch {
            // A newer query cancelled this one: its own result is on the way.
            guard let text = AppStoreErrorText.message(for: error) else { return }
            outcome = .failed(text)
        }
        // Only the newest query publishes, so a slow answer never replaces a later one.
        guard generation == searchGeneration else { return }
        search = outcome
    }

    // MARK: Account

    /// Reads where the account stands: ipatool missing, signed out or signed in.
    /// The newest call wins, so a slow answer never overwrites a later one.
    public func refreshAccount() async {
        accountGeneration += 1
        let generation = accountGeneration
        let provider = downloaderProvider
        guard let found = provider() else {
            downloader = nil
            account = .ipatoolMissing
            return
        }
        downloader = found
        let outcome: AppStoreAccountState
        do {
            outcome = try await found.account().map(AppStoreAccountState.signedIn) ?? .signedOut
        } catch {
            guard let text = AppStoreErrorText.message(for: error) else { return }
            outcome = .failed(text)
        }
        guard generation == accountGeneration else { return }
        account = outcome
    }

    /// The first time the section opens; later visits keep what they know.
    public func refreshAccountIfNeeded() async {
        if account == .unknown { await refreshAccount() }
    }

    public func beginSignIn() {
        guard case .signedOut = account else { return }
        signIn = AppStoreSignInState()
    }

    public func signIn(email: String, password: String) async {
        guard let downloader, var state = signIn, !state.isWorking else { return }
        state.isWorking = true
        state.error = nil
        signIn = state
        do {
            let (step, newSession) = try await downloader.beginSignIn(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
            apply(step, session: newSession)
        } catch {
            failSignIn(error)
        }
    }

    public func submit(code: String) async {
        guard let session, var state = signIn, !state.isWorking else { return }
        state.isWorking = true
        state.error = nil
        signIn = state
        do {
            apply(try await session.submit(code: code.trimmingCharacters(in: .whitespacesAndNewlines)), session: session)
        } catch {
            failSignIn(error)
        }
    }

    private func apply(_ step: IPAToolSignInStep, session newSession: (any IPAToolSignInSession)?) {
        switch step {
        case .signedIn(let found):
            session = nil
            account = .signedIn(found)
            signIn = nil
        case .needsCode:
            session = newSession
            signIn = AppStoreSignInState(step: .needsCode)
        }
    }

    private func failSignIn(_ error: Error) {
        guard var state = signIn else { return }
        state.isWorking = false
        state.error = AppStoreErrorText.message(for: error)
        signIn = state
    }

    /// Closes the sheet, and stops ipatool waiting for a code.
    public func cancelSignIn() async {
        let waiting = session
        session = nil
        signIn = nil
        await waiting?.cancel()
    }

    public func signOut() async {
        guard let downloader else { return }
        do {
            try await downloader.signOut()
            account = .signedOut
        } catch {
            account = .failed(AppStoreErrorText.message(for: error) ?? "Could not sign out.")
        }
    }

    // MARK: Get

    /// Whether Get can start for `app`: a free app, a signed-in account, and no
    /// download already running. A paid app is never bought here.
    public func canGet(_ app: AppStoreApp) -> Bool {
        guard app.isFree, case .signedIn = account else { return false }
        if case .downloading = downloads[app.id] { return false }
        return true
    }

    /// Asks for the person's agreement first: Get adds a free app to the
    /// Apple Account's purchases.
    public func requestGet(_ app: AppStoreApp) {
        guard canGet(app) else { return }
        pendingLicense = app
    }

    public func confirmGet() {
        guard let app = pendingLicense else { return }
        pendingLicense = nil
        startDownload(app)
    }

    private func startDownload(_ app: AppStoreApp) {
        guard canGet(app), let downloader else { return }
        downloads[app.id] = .downloading(0)
        downloadTasks[app.id] = Task { [weak self] in
            await self?.download(app, with: downloader)
        }
    }

    private func download(_ app: AppStoreApp, with downloader: any AppStoreDownloading) async {
        defer { downloadTasks[app.id] = nil }
        do {
            try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
            let finished = try await downloader.download(
                app, externalVersionID: nil, acquireLicense: true, into: downloadsDirectory,
                progress: { [weak self] fraction in
                    Task { @MainActor in self?.setProgress(fraction, for: app.id) }
                })
            downloads[app.id] = .finished(finished)
            onDownloaded?(finished)
        } catch {
            // Cancel is the person's own; a transport may report it as its own error type.
            guard !Task.isCancelled, let text = AppStoreErrorText.message(for: error) else {
                downloads[app.id] = nil
                return
            }
            downloads[app.id] = .failed(text)
            if case AppStoreError.signInExpired = error { await refreshAccount() }
        }
    }

    private func setProgress(_ fraction: Double, for id: Int64) {
        // A late tick after the finish must not turn a finished app back into a download.
        guard case .downloading = downloads[id] else { return }
        downloads[id] = .downloading(min(max(fraction, 0), 1))
    }

    public func cancelDownload(_ app: AppStoreApp) {
        downloadTasks[app.id]?.cancel()
    }

    /// Hands a finished download on again: the "Install on This Mac" button, for
    /// when Apple's installer was closed or the first hand-off failed.
    public func install(_ download: AppStoreDownload) {
        onDownloaded?(download)
    }

    /// Clears a failed or finished row so Get is offered again.
    public func dismissDownload(_ app: AppStoreApp) {
        if case .downloading = downloads[app.id] { return }
        downloads[app.id] = nil
    }
}
