import EiderCore
import Foundation
import Observation

public enum StoreSearchState: Equatable, Sendable {
    case idle
    case searching
    case results([StoreListing])
    case failed(String)
}

/// Where the Telegram side stands. Search needs none of it; only Get does.
public enum TelegramAccountState: Equatable, Sendable {
    case unknown
    /// tdl is not on this Mac yet.
    case toolMissing
    case installingTool
    case signedOut
    case signedIn
    case failed(String)
}

/// The Telegram sign-in sheet. Non-nil while the sheet is open.
public struct TelegramSignInState: Equatable, Sendable {
    public enum Step: Equatable, Sendable { case phone, code, password }
    public var step: Step = .phone
    public var isWorking = false
    public var error: String?

    public init(step: Step = .phone, isWorking: Bool = false, error: String? = nil) {
        self.step = step
        self.isWorking = isWorking
        self.error = error
    }
}

public enum StoreRequestState: Equatable, Sendable {
    case sending
    /// In the bot's queue, with the newest thing it said.
    case waiting(String?)
    case downloading(Double)
    case finished(FetchedIPA)
    case failed(String)

    public var isRunning: Bool {
        switch self {
        case .sending, .waiting, .downloading: return true
        case .finished, .failed: return false
        }
    }
}

/// The App Store section: search Apple's listings, and get a free app's
/// decrypted IPA from the Telegram bot through the signed-in Telegram account.
/// No SwiftUI here, as in AppModel. The phone number, login code and password
/// only pass through as arguments: they are not stored, logged or kept here.
@MainActor @Observable
public final class AppStoreModel {
    public var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    public internal(set) var search = StoreSearchState.idle
    public var selected: StoreListing?
    public internal(set) var account = TelegramAccountState.unknown
    public internal(set) var signIn: TelegramSignInState?
    public internal(set) var requests: [Int64: StoreRequestState] = [:]

    /// Called with each fetched IPA; the app offers to install it.
    @ObservationIgnored public var onFetched: ((FetchedIPA) -> Void)?
    /// How long typing waits for the next key before a search runs. Tests set it to zero.
    @ObservationIgnored public var searchDebounce = Duration.milliseconds(350)
    /// Asked on every account refresh, so installing tdl by hand and choosing
    /// Check Again is enough. Nil when tdl is not on this Mac.
    @ObservationIgnored public var bridgeProvider: @Sendable () -> (any TelegramBridge)?
    /// Installs tdl into Eider's own folder.
    @ObservationIgnored public var toolInstaller: @Sendable () async throws -> any TelegramBridge

    @ObservationIgnored public let countryCode: String
    @ObservationIgnored public let downloadsDirectory: URL
    @ObservationIgnored private let searcher: @Sendable (String, String) async throws -> [StoreListing]
    @ObservationIgnored private var bridge: (any TelegramBridge)?
    @ObservationIgnored private var session: (any TelegramSignInSession)?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var accountGeneration = 0
    @ObservationIgnored private var requestTasks: [Int64: Task<Void, Never>] = [:]
    /// Test hooks for the bot's pace.
    @ObservationIgnored var configureBot: (inout DecryptBot) -> Void = { _ in }

    static let searchLimit = 50

    /// The defaults reach for Apple and tdl lazily, so building an `AppModel`
    /// (every unit test does) touches neither.
    public init(
        paths: EiderPaths,
        countryCode: String = StoreSearch.defaultCountryCode(),
        search: (@Sendable (String, String) async throws -> [StoreListing])? = nil,
        bridge: (@Sendable () -> (any TelegramBridge)?)? = nil,
        installer: (@Sendable () async throws -> any TelegramBridge)? = nil
    ) {
        self.downloadsDirectory = paths.telegram.appendingPathComponent("IPAs", isDirectory: true)
        self.countryCode = countryCode
        self.searcher = search ?? { try await StoreSearch().search($0, countryCode: $1, limit: AppStoreModel.searchLimit) }
        self.bridgeProvider = bridge ?? { TelegramTool.locate(paths: paths) }
        self.toolInstaller = installer ?? { try await TelegramTool.install(paths: paths) }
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
        let outcome: StoreSearchState
        do {
            outcome = .results(try await searcher(term, countryCode))
        } catch {
            // A newer query cancelled this one: its own result is on the way.
            guard let text = AppStoreText.message(for: error) else { return }
            outcome = .failed(text)
        }
        // Only the newest query publishes, so a slow answer never replaces a later one.
        guard generation == searchGeneration else { return }
        search = outcome
    }

    /// Runs the current query again, after a failure.
    public func retrySearch() {
        queryChanged()
    }

    // MARK: Telegram account

    /// Reads where Telegram stands: tdl missing, signed out or signed in.
    /// The newest call wins, so a slow answer never overwrites a later one.
    public func refreshAccount() async {
        accountGeneration += 1
        let generation = accountGeneration
        guard let found = bridgeProvider() else {
            bridge = nil
            account = .toolMissing
            return
        }
        bridge = found
        let outcome: TelegramAccountState
        do {
            outcome = try await found.isSignedIn() ? .signedIn : .signedOut
        } catch {
            guard let text = AppStoreText.message(for: error) else { return }
            outcome = .failed(text)
        }
        guard generation == accountGeneration else { return }
        account = outcome
    }

    /// The first time the section opens; later visits keep what they know.
    public func refreshAccountIfNeeded() async {
        if account == .unknown { await refreshAccount() }
    }

    /// Downloads tdl into Eider's folder, at the person's word.
    public func installTool() async {
        guard account == .toolMissing || isFailed(account) else { return }
        account = .installingTool
        do {
            bridge = try await toolInstaller()
            await refreshAccount()
        } catch {
            account = .failed(AppStoreText.message(for: error) ?? "The download was stopped.")
        }
    }

    private func isFailed(_ state: TelegramAccountState) -> Bool {
        if case .failed = state { return true }
        return false
    }

    public func beginSignIn() {
        guard account == .signedOut else { return }
        signIn = TelegramSignInState()
    }

    public func submit(phone: String) async {
        guard let bridge, var state = signIn, state.step == .phone, !state.isWorking else { return }
        state.isWorking = true
        state.error = nil
        signIn = state
        do {
            let started = try await bridge.beginSignIn(phone: phone)
            // The sheet was closed while Telegram was sending the code.
            guard signIn != nil else {
                await started.cancel()
                return
            }
            session = started
            signIn = TelegramSignInState(step: .code)
        } catch {
            failSignIn(error, backTo: .phone)
        }
    }

    public func submit(code: String) async {
        await answer(step: .code) { try await $0.submit(code: code) }
    }

    public func submit(password: String) async {
        await answer(step: .password) { try await $0.submit(password: password) }
    }

    private func answer(step: TelegramSignInState.Step,
                        _ send: (any TelegramSignInSession) async throws -> TelegramSignInStep) async {
        guard let session, var state = signIn, state.step == step, !state.isWorking else { return }
        state.isWorking = true
        state.error = nil
        signIn = state
        do {
            switch try await send(session) {
            case .signedIn:
                self.session = nil
                signIn = nil
                account = .signedIn
            case .needsPassword:
                signIn = TelegramSignInState(step: .password)
            case .needsCode:
                signIn = TelegramSignInState(step: .code)
            }
        } catch {
            // tdl ends on a wrong code or password: the sign-in starts over.
            self.session = nil
            failSignIn(error, backTo: .phone)
        }
    }

    private func failSignIn(_ error: Error, backTo step: TelegramSignInState.Step) {
        guard signIn != nil else { return }
        signIn = TelegramSignInState(step: step, error: AppStoreText.message(for: error))
    }

    /// Closes the sheet, and stops tdl waiting for an answer.
    public func cancelSignIn() async {
        let waiting = session
        session = nil
        signIn = nil
        await waiting?.cancel()
    }

    public func signOut() async {
        guard let bridge, account == .signedIn else { return }
        for task in requestTasks.values { task.cancel() }
        do {
            try await bridge.signOut()
            account = .signedOut
        } catch {
            account = .failed(AppStoreText.message(for: error) ?? "Could not sign out.")
        }
    }

    // MARK: Get

    /// Whether Get can start for `listing`: free, Telegram signed in, and no
    /// request running. One request at a time: the bot answers in one chat,
    /// and tdl's store takes one process.
    public func canRequest(_ listing: StoreListing) -> Bool {
        listing.isFree && account == .signedIn && !requests.values.contains(where: \.isRunning)
    }

    /// The app another request is running for, if any.
    public var busyWith: Int64? {
        requests.first { $0.value.isRunning }?.key
    }

    public func request(_ listing: StoreListing) {
        guard canRequest(listing), let bridge else { return }
        requests[listing.id] = .sending
        var bot = DecryptBot(bridge: bridge)
        configureBot(&bot)
        let directory = downloadsDirectory
        requestTasks[listing.id] = Task { [weak self, bot] in
            let outcome: StoreRequestState?
            do {
                let fetched = try await bot.fetch(listing, into: directory) { progress in
                    Task { @MainActor in self?.apply(progress, to: listing.id) }
                }
                outcome = .finished(fetched)
            } catch {
                // Cancel is the person's own: the row just clears.
                outcome = Task.isCancelled ? nil : AppStoreText.message(for: error).map(StoreRequestState.failed)
                if let self, case TelegramError.signedOut = error { await self.refreshAccount() }
            }
            self?.finish(listing.id, outcome)
        }
    }

    private func apply(_ progress: DecryptProgress, to id: Int64) {
        // A late tick after the finish must not turn a finished app back into a request.
        guard requests[id]?.isRunning == true else { return }
        switch progress {
        case .sending: requests[id] = .sending
        case .waiting(let words): requests[id] = .waiting(words)
        case .downloading(let fraction): requests[id] = .downloading(min(max(fraction, 0), 1))
        }
    }

    private func finish(_ id: Int64, _ outcome: StoreRequestState?) {
        requestTasks[id] = nil
        requests[id] = outcome
        if case .finished(let fetched) = outcome { onFetched?(fetched) }
    }

    public func cancelRequest(_ listing: StoreListing) {
        requestTasks[listing.id]?.cancel()
    }

    /// Clears a failed or finished row so Get is offered again.
    public func dismissRequest(_ listing: StoreListing) {
        if requests[listing.id]?.isRunning == true { return }
        requests[listing.id] = nil
    }
}

/// Errors of the App Store section in words for the person. Nil for a cancel.
public enum AppStoreText {
    public static func message(for error: Error) -> String? {
        switch error {
        case is CancellationError:
            return nil
        case let error as URLError where error.code == .cancelled:
            return nil
        case let error as StoreSearchError:
            switch error {
            case .badCountry(let text), .unreachable(let text), .badAnswer(let text): return text
            }
        case let error as TelegramError:
            return telegram(error)
        case let error as DecryptRequestError:
            switch error {
            case .notFree:
                return "Eider only asks for free apps."
            case .refused(let words):
                return "The bot answered: \(words)"
            case .noAnswer(let words?):
                return "The bot did not send the app in time. It last said: \(words)"
            case .noAnswer(nil):
                return "The bot did not answer. Open Telegram, start a chat with @\(DecryptBot.username), then try again."
            }
        default:
            return error.localizedDescription
        }
    }

    /// Named apart from `message(for:)`: as an overload, the call above
    /// resolved to `message(for: Error)` itself and never returned.
    static func telegram(_ error: TelegramError) -> String {
        switch error {
        case .signedOut: return "Telegram is signed out. Sign in again."
        case .badPhoneNumber: return "Telegram did not accept that phone number. Use the international form, such as +91 98765 43210."
        case .badCode: return "That login code was not right. Start again to get a new one."
        case .codeExpired: return "That login code expired. Start again to get a new one."
        case .badPassword: return "That two-step verification password was not right. Start again."
        case .tooManyTries(let seconds?): return "Telegram asked to wait \(Self.wait(seconds)) before trying again."
        case .tooManyTries(nil): return "Telegram asked to wait before trying again."
        case .noAccount: return "That phone number has no Telegram account. Eider does not create one."
        case .busy: return "Another copy of tdl is using Eider's Telegram sign-in. Try again in a moment."
        case .failed(let text): return text
        }
    }

    static func wait(_ seconds: Int) -> String {
        if seconds < 90 { return "\(seconds) seconds" }
        if seconds < 5400 { return "\(Int((Double(seconds) / 60).rounded())) minutes" }
        return "\(Int((Double(seconds) / 3600).rounded())) hours"
    }
}
