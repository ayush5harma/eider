import XCTest
@testable import EiderKit

/// A Telegram account that behaves as scripted.
final class FakeBridge: TelegramBridge, @unchecked Sendable {
    let signedIn = Box(false)
    /// What the chat shows on each successive read after a send; the last one repeats.
    let answers = Box<[[TelegramMessage]]>([])
    let sent = Box<[String]>([])
    let signInError = Box<TelegramError?>(nil)
    let codeAnswer = Box<Result<TelegramSignInStep, TelegramError>>(.success(.signedIn))
    let downloadError = Box<TelegramError?>(nil)
    let cancelled = Box(false)

    func isSignedIn() async throws -> Bool { signedIn.value }

    func beginSignIn(phone: String) async throws -> any TelegramSignInSession {
        if let error = signInError.value { throw error }
        return Session(bridge: self)
    }

    func signOut() async throws { signedIn.value = false }

    func send(_ text: String, to chat: String) async throws -> Int {
        sent.value.append(text)
        return 100
    }

    func messages(in chat: String, last count: Int) async throws -> [TelegramMessage] {
        let queue = answers.value
        guard let next = queue.first else { return [] }
        if queue.count > 1 { answers.value = Array(queue.dropFirst()) }
        return next
    }

    func download(_ message: TelegramMessage, from chat: String, into directory: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if let error = downloadError.value { throw error }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(message.id)_\(message.document?.name ?? "x.ipa")")
        try Data("ipa".utf8).write(to: file)
        progress(0.5)
        return file
    }

    struct Session: TelegramSignInSession {
        let bridge: FakeBridge
        func submit(code: String) async throws -> TelegramSignInStep {
            let step = try bridge.codeAnswer.value.get()
            if step == .signedIn { bridge.signedIn.value = true }
            return step
        }
        func submit(password: String) async throws -> TelegramSignInStep {
            bridge.signedIn.value = true
            return .signedIn
        }
        func cancel() async { bridge.cancelled.value = true }
    }
}

private let slack = StoreListing(id: 618_783_545, bundleID: "com.tinyspeck.chatlyio", name: "Slack", version: "26.11.30",
                                 price: 0, countryCode: "IN")
private let paid = StoreListing(id: 5, bundleID: "org.example.paid", name: "Paid", price: 4.99)

private func ipa(_ id: Int, _ name: String) -> TelegramMessage {
    TelegramMessage(id: id, document: .init(name: name, bytes: 3))
}

final class DecryptBotTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("eider-bot-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func bot(_ bridge: FakeBridge, patience: Duration = .seconds(5)) -> DecryptBot {
        var bot = DecryptBot(bridge: bridge)
        bot.pollEvery = .milliseconds(5)
        bot.patience = patience
        return bot
    }

    func testTheListingsAddressIsSentAndTheIPAComesBackUnderTheBotsName() async throws {
        let bridge = FakeBridge()
        bridge.answers.value = [
            [TelegramMessage(id: 99, text: "older, before the request")],
            [TelegramMessage(id: 101, text: "Queued\nPosition 3"), TelegramMessage(id: 100, text: "mine", isOutgoing: true)],
            [ipa(102, "com.tinyspeck.chatlyio-26.11.30-eeveedecrypter.ipa"), TelegramMessage(id: 101, text: "Queued")],
        ]
        let seen = Box<[DecryptProgress]>([])
        let fetched = try await bot(bridge).fetch(slack, into: directory) { seen.value.append($0) }
        XCTAssertEqual(bridge.sent.value, ["https://apps.apple.com/in/app/id618783545"])
        XCTAssertEqual(fetched.fileName, "com.tinyspeck.chatlyio-26.11.30-eeveedecrypter.ipa")
        XCTAssertEqual(try String(contentsOf: fetched.ipa, encoding: .utf8), "ipa")
        XCTAssertEqual(seen.value, [.sending, .waiting(nil), .waiting("Queued"), .downloading(0), .downloading(0.5)])
    }

    /// The bot's own words for an app it cannot get, as it sent them on 20 Nov 2026.
    func testTheBotsRefusalEndsTheRequestAtOnce() async {
        let words = "The application for this identifier is unavailable in the supported regions or does not exist."
        let bridge = FakeBridge()
        bridge.answers.value = [[TelegramMessage(id: 101, text: words), TelegramMessage(id: 100, text: "mine", isOutgoing: true)]]
        do {
            _ = try await bot(bridge, patience: .seconds(60)).fetch(slack, into: directory) { _ in }
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? DecryptRequestError, .refused(words))
        }
    }

    func testAPaidListingIsNeverSent() async {
        let bridge = FakeBridge()
        do {
            _ = try await bot(bridge).fetch(paid, into: directory) { _ in }
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? DecryptRequestError, .notFree)
        }
        XCTAssertTrue(bridge.sent.value.isEmpty)
    }

    func testWhenNothingComesTheBotsLastWordsAreKept() async {
        let bridge = FakeBridge()
        bridge.answers.value = [[TelegramMessage(id: 101, text: "Still working on it")]]
        do {
            _ = try await bot(bridge, patience: .milliseconds(40)).fetch(slack, into: directory) { _ in }
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? DecryptRequestError, .noAnswer("Still working on it"))
        }
    }

    func testAmongSeveralPackagesTheOneNamedAfterTheAppWins() {
        let answers = [ipa(12, "org.other-1.0.ipa"), ipa(11, "com.tinyspeck.chatlyio-1.ipa"), TelegramMessage(id: 10, text: "hi")]
        XCTAssertEqual(DecryptBot.delivery(in: answers, for: slack)?.id, 11)
        XCTAssertEqual(DecryptBot.delivery(in: [answers[0]], for: slack)?.id, 12)
        XCTAssertNil(DecryptBot.delivery(in: [answers[2]], for: slack))
    }
}

@MainActor
final class AppStoreModelTests: XCTestCase {
    private var home: URL!

    override func setUp() {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("eider-appstore-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: home)
    }

    private func model(_ bridge: FakeBridge?, search: @escaping @Sendable (String, String) async throws -> [StoreListing] = { _, _ in [slack] },
                       lookup: @escaping StoreUpdateChecker.Lookup = { _, _ in nil }) -> AppStoreModel {
        let model = AppStoreModel(paths: EiderPaths(home: home), countryCode: "IN", search: search, lookup: lookup,
                                  bridge: { bridge }, installer: { FakeBridge() })
        model.searchDebounce = .zero
        model.configureBot = { $0.pollEvery = .milliseconds(5); $0.patience = .seconds(5) }
        return model
    }

    private func wait(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), what)
    }

    func testTypingSearchesAndAnEmptyQueryClears() async {
        let store = model(nil)
        store.query = "slack"
        XCTAssertEqual(store.search, .searching)
        await wait("results") { store.search == .results([slack]) }
        store.query = "  "
        XCTAssertEqual(store.search, .idle)
    }

    func testASearchFailureIsShownInWords() async {
        let store = model(nil, search: { _, _ in throw StoreSearchError.unreachable("Could not reach Apple: offline") })
        store.query = "x"
        await wait("failure") { store.search == .failed("Could not reach Apple: offline") }
    }

    func testTheAccountGoesFromMissingToolToSignedOutToSignedIn() async {
        let store = model(nil)
        await store.refreshAccount()
        XCTAssertEqual(store.account, .toolMissing)
        let bridge = FakeBridge()
        store.bridgeProvider = { bridge }
        await store.refreshAccount()
        XCTAssertEqual(store.account, .signedOut)
        XCTAssertFalse(store.canRequest(slack))

        store.beginSignIn()
        XCTAssertEqual(store.signIn, TelegramSignInState(step: .phone))
        await store.submit(phone: "+15550100100")
        XCTAssertEqual(store.signIn, TelegramSignInState(step: .code))
        bridge.codeAnswer.value = .success(.needsPassword)
        await store.submit(code: "12345")
        XCTAssertEqual(store.signIn, TelegramSignInState(step: .password))
        await store.submit(password: "pw")
        XCTAssertNil(store.signIn)
        XCTAssertEqual(store.account, .signedIn)
        XCTAssertTrue(store.canRequest(slack))
        XCTAssertFalse(store.canRequest(paid))
    }

    func testAWrongCodeSendsTheSheetBackToThePhoneStepWithTheReason() async {
        let bridge = FakeBridge()
        let store = model(bridge)
        await store.refreshAccount()
        store.beginSignIn()
        await store.submit(phone: "+15550100100")
        bridge.codeAnswer.value = .failure(.badCode)
        await store.submit(code: "00000")
        XCTAssertEqual(store.signIn, TelegramSignInState(step: .phone, error: "That login code was not right. Start again to get a new one."))
        XCTAssertEqual(store.account, .signedOut)
    }

    func testClosingTheSheetStopsTheWaitingSignIn() async {
        let bridge = FakeBridge()
        let store = model(bridge)
        await store.refreshAccount()
        store.beginSignIn()
        await store.submit(phone: "+15550100100")
        await store.cancelSignIn()
        XCTAssertNil(store.signIn)
        XCTAssertTrue(bridge.cancelled.value)
    }

    func testGetFetchesTheIPAAndHandsItOnOnce() async {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[], [TelegramMessage(id: 101, text: "Queued")], [ipa(102, "com.tinyspeck.chatlyio-1.ipa")]]
        let store = model(bridge)
        await store.refreshAccount()
        let handed = Box<[FetchedIPA]>([])
        store.onFetched = { fetched, listing, replacing in
            XCTAssertEqual(listing, slack)
            XCTAssertNil(replacing)
            handed.value.append(fetched)
        }
        store.request(slack)
        XCTAssertEqual(store.requests[slack.id], .sending)
        XCTAssertFalse(store.canRequest(slack), "already asked for")
        await wait("finished") { if case .finished = store.requests[slack.id] { return true } else { return false } }
        XCTAssertEqual(handed.value.map(\.fileName), ["com.tinyspeck.chatlyio-1.ipa"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: handed.value[0].ipa.path))
        store.dismissRequest(slack)
        XCTAssertNil(store.requests[slack.id])
        XCTAssertTrue(store.canRequest(slack))
    }

    func testAFailedDownloadIsShownAndASignedOutAccountIsNoticed() async {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[ipa(102, "com.tinyspeck.chatlyio-1.ipa")]]
        bridge.downloadError.value = .signedOut
        let store = model(bridge)
        await store.refreshAccount()
        bridge.signedIn.value = false
        store.request(slack)
        await wait("failed") { store.requests[slack.id] == .failed("Telegram is signed out. Sign in again.") }
        await wait("account re-read") { store.account == .signedOut }
    }

    func testCancelClearsTheRow() async {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[TelegramMessage(id: 101, text: "Queued")]]
        let store = model(bridge)
        await store.refreshAccount()
        store.request(slack)
        await wait("waiting") { store.requests[slack.id] == .waiting("Queued") }
        store.cancelRequest(slack)
        await wait("cleared") { store.requests[slack.id] == nil }
    }

    func testAFetchedIPAOpensTheInstallOptionsSheet() async throws {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[ipa(102, "com.tinyspeck.chatlyio-1.ipa")]]
        let store = model(bridge)
        let app = AppModel(paths: EiderPaths(home: home), appStore: store)
        await store.refreshAccount()
        store.request(slack)
        await wait("install offered") { app.pendingInstall != nil }
        guard case .storeIPA(let url, let listing, let replacing) = app.pendingInstall?.request else {
            return XCTFail("expected a store IPA")
        }
        XCTAssertEqual(url.lastPathComponent, "com.tinyspeck.chatlyio-1.ipa")
        XCTAssertEqual(listing, slack)
        XCTAssertNil(replacing)
    }

    /// Reported from 0.1.17: after Install the page kept offering Install, so
    /// the app was installed a second time a minute later.
    func testThePageFollowsAnAppFromFetchedThroughInstallingToInstalled() async throws {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[ipa(102, "com.tinyspeck.chatlyio-26.11.30.ipa")]]
        let store = model(bridge)
        let mayFinish = Box(false)
        let done = installedSlack("26.11.30")
        let holder = Box<StubBackend?>(nil)
        let backend = StubBackend { _, _, _ in
            while !mayFinish.value { try await Task.sleep(for: .milliseconds(5)) }
            holder.value?.setInstalled([done])
            return done
        }
        holder.value = backend
        let app = AppModel(paths: EiderPaths(home: home), backend: backend, appStore: store)
        await store.refreshAccount()
        app.selection = .appStore
        XCTAssertEqual(app.storeStatus(of: slack), .notInstalled)

        store.request(slack)
        await wait("install offered") { app.pendingInstall != nil }
        app.confirmPendingInstall()
        XCTAssertEqual(app.selection, .appStore, "the page shows the install itself; no jump to Activity")
        await wait("installing is shown") { if case .installing = app.storeStatus(of: slack) { return true } else { return false } }

        mayFinish.value = true
        await wait("installed is shown") { app.storeStatus(of: slack) == .installed(version: "26.11.30") }
    }

    func testAnInstallThatFailedIsSaidOnThePage() async throws {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[ipa(102, "com.tinyspeck.chatlyio-26.11.30.ipa")]]
        let store = model(bridge)
        let backend = StubBackend { _, _, _ in throw OperationFailure(code: "install.encrypted", message: "The app is still encrypted.") }
        let app = AppModel(paths: EiderPaths(home: home), backend: backend, appStore: store)
        await store.refreshAccount()
        store.request(slack)
        await wait("install offered") { app.pendingInstall != nil }
        app.confirmPendingInstall()
        await wait("the failure is shown") { app.storeStatus(of: slack) == .installFailed("The app is still encrypted.") }
    }

    func testASecondAppWaitsItsTurnAndCanBeTakenOutOfTheQueue() async {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[TelegramMessage(id: 101, text: "Queued")]]
        let store = model(bridge)
        await store.refreshAccount()
        let other = StoreListing(id: 7, bundleID: "org.example.other", name: "Other", price: 0)
        let third = StoreListing(id: 8, bundleID: "org.example.third", name: "Third", price: 0)
        store.request(slack)
        store.request(other)
        store.request(third)
        XCTAssertEqual(store.requests[other.id], .queued)
        store.cancelRequest(other)
        XCTAssertNil(store.requests[other.id])
        await wait("first is waiting on the bot") { store.requests[slack.id] == .waiting("Queued") }
        bridge.answers.value = [[ipa(102, "org.example.third-1.ipa")]]
        store.cancelRequest(slack)
        await wait("the next in line ran") { if case .finished = store.requests[third.id] { return true } else { return false } }
        XCTAssertNil(store.requests[slack.id])
    }

    // MARK: Updates

    private func installedSlack(_ version: String) -> InstalledApp {
        InstalledApp(bundleID: "com.tinyspeck.chatlyio", name: "Slack", version: version, build: "1",
                     path: URL(fileURLWithPath: "/tmp/Slack.app"), sourceURL: slack.requestURL,
                     origin: StoreOrigin.origin(for: slack), options: InstallOptions())
    }

    func testTheListingsAddressIsReadBackAsAnAppStoreOrigin() {
        let parsed = StoreOrigin.parse(slack.requestURL)
        XCTAssertEqual(parsed?.id, 618_783_545)
        XCTAssertEqual(parsed?.countryCode, "IN")
        XCTAssertNil(StoreOrigin.parse(URL(string: "https://a.example.com/source.json")))
        XCTAssertNil(StoreOrigin.parse(URL(string: "http://apps.apple.com/in/app/id1")))
        XCTAssertNil(StoreOrigin.parse(nil))
    }

    func testAnInstalledAppStoreAppIsOfferedTheNewerListingAndOnlyThat() async {
        let asked = Box<[String]>([])
        let store = model(nil, lookup: { id, country in
            asked.value.append("\(id)/\(country)")
            return slack
        })
        let old = installedSlack("26.10.1")
        let fromSource = AppModelFixtures.installedApp("org.example.notes", name: "Notes", version: "1.0")
        XCTAssertTrue(store.listingsAreStale(for: [old, fromSource]))
        XCTAssertFalse(store.listingsAreStale(for: [fromSource]), "nothing from the App Store, nothing to read")
        await store.refreshListings(for: [old, fromSource])
        XCTAssertEqual(asked.value, ["618783545/IN"])
        XCTAssertFalse(store.listingsAreStale(for: [old, fromSource]))

        let offers = store.offers(installed: [old, fromSource])
        XCTAssertEqual(offers.map(\.installed.bundleID), ["com.tinyspeck.chatlyio"])
        XCTAssertEqual(offers.first?.version.version, "26.11.30")
        XCTAssertEqual(offers.first?.sourceName, "App Store")
        XCTAssertTrue(store.offers(installed: [installedSlack("26.11.30")]).isEmpty, "the same version is no update")

        // The saved listings survive a relaunch.
        let again = model(nil)
        XCTAssertEqual(again.saved.listings["com.tinyspeck.chatlyio"], slack)
    }

    func testAFailedLookupKeepsTheListingSavedBefore() async {
        let fails = Box(false)
        let store = model(nil, lookup: { _, _ in
            if fails.value { throw StoreSearchError.unreachable("offline") }
            return slack
        })
        await store.refreshListings(for: [installedSlack("1.0")])
        fails.value = true
        await store.refreshListings(for: [installedSlack("1.0")])
        XCTAssertEqual(store.saved.listings["com.tinyspeck.chatlyio"], slack)
    }

    func testUpdateFetchesThroughTheBotAndInstallsOverTheAppWithItsOwnOptions() async throws {
        let bridge = FakeBridge()
        bridge.signedIn.value = true
        bridge.answers.value = [[ipa(102, "com.tinyspeck.chatlyio-26.11.30.ipa")]]
        let store = model(bridge, lookup: { _, _ in slack })
        let performed = Box<[InstallRequest]>([])
        let backend = StubBackend { request, _, _ in
            performed.value.append(request)
            return nil
        }
        let old = installedSlack("26.10.1")
        backend.setInstalled([old])
        let app = AppModel(paths: EiderPaths(home: home), backend: backend, appStore: store)
        await app.refreshAllSources()
        XCTAssertEqual(app.updateList.map(\.installed.bundleID), ["com.tinyspeck.chatlyio"])
        XCTAssertNotNil(app.lastUpdateCheck)

        app.update(old, showActivity: false)
        await wait("the bot was asked") { !bridge.sent.value.isEmpty }
        await wait("the install ran") { !performed.value.isEmpty }
        guard case .storeIPA(let file, let listing, let replacing) = performed.value[0] else { return XCTFail("expected a store IPA") }
        XCTAssertEqual(file.lastPathComponent, "com.tinyspeck.chatlyio-26.11.30.ipa")
        XCTAssertEqual(listing, slack)
        XCTAssertEqual(replacing, "com.tinyspeck.chatlyio")
        XCTAssertNil(app.pendingInstall, "an update asks nothing")
        XCTAssertNil(store.requests[slack.id], "the Updates row, not the App Store page, shows an update")
    }

    func testUpdateWithTelegramSignedOutSendsThePersonToSignIn() async {
        let bridge = FakeBridge()
        let store = model(bridge, lookup: { _, _ in slack })
        let backend = StubBackend()
        let old = installedSlack("26.10.1")
        backend.setInstalled([old])
        let app = AppModel(paths: EiderPaths(home: home), backend: backend, appStore: store)
        await app.refreshAllSources()
        app.update(old, showActivity: false)
        await wait("sent to the App Store section") { app.selection == .appStore }
        XCTAssertEqual(app.errorMessage, "Sign in to Telegram in the App Store section to update Slack.")
        XCTAssertTrue(bridge.sent.value.isEmpty)
    }

    func testErrorsReadAsSentences() {
        XCTAssertNil(AppStoreText.message(for: CancellationError()))
        XCTAssertEqual(AppStoreText.message(for: TelegramError.tooManyTries(seconds: 3600)), "Telegram asked to wait 60 minutes before trying again.")
        XCTAssertEqual(AppStoreText.message(for: DecryptRequestError.refused("No such app")), "The bot answered: No such app")
        XCTAssertEqual(AppStoreText.message(for: DecryptRequestError.notFree), "Eider only asks for free apps.")
    }
}
