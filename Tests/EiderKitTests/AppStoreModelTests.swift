import EiderAppStore
import Foundation
import XCTest
@testable import EiderKit

private final class FakeSearch: AppStoreSearching, @unchecked Sendable {
    private let lock = NSLock()
    private var terms: [String] = []
    var apps: [AppStoreApp] = []
    var failure: Error?
    var searchedTerms: [String] { lock.withLock { terms } }

    func search(_ term: String, countryCode: String, limit: Int) async throws -> [AppStoreApp] {
        lock.withLock { terms.append("\(term)|\(countryCode)") }
        if let failure { throw failure }
        return apps
    }
}

private final class FakeSession: IPAToolSignInSession, @unchecked Sendable {
    var codes: [String] = []
    var cancelled = false
    let result: Result<IPAToolSignInStep, Error>
    init(result: Result<IPAToolSignInStep, Error>) { self.result = result }
    func submit(code: String) async throws -> IPAToolSignInStep {
        codes.append(code)
        return try result.get()
    }
    func cancel() async { cancelled = true }
}

private final class FakeDownloader: AppStoreDownloading, @unchecked Sendable {
    struct Call: Equatable {
        let id: Int64
        let acquireLicense: Bool
        let version: String?
    }

    let lock = NSLock()
    var current: IPAToolAccount?
    var signInResult: Result<(IPAToolSignInStep, FakeSession?), Error> = .success((.needsCode, nil))
    var downloadError: Error?
    var progressSteps: [Double] = [0.25, 1]
    private(set) var calls: [Call] = []
    private(set) var signInEmails: [String] = []
    private(set) var signedOut = false

    func account() async throws -> IPAToolAccount? { current }

    func beginSignIn(email: String, password: String) async throws -> (IPAToolSignInStep, IPAToolSignInSession?) {
        lock.withLock { signInEmails.append(email) }
        let (step, session) = try signInResult.get()
        return (step, session)
    }

    func signOut() async throws {
        signedOut = true
        current = nil
    }

    func download(
        _ app: AppStoreApp, externalVersionID: String?, acquireLicense: Bool, into directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AppStoreDownload {
        lock.withLock { calls.append(Call(id: app.id, acquireLicense: acquireLicense, version: externalVersionID)) }
        for step in progressSteps { progress(step) }
        if let downloadError { throw downloadError }
        return AppStoreDownload(
            ipa: directory.appendingPathComponent("\(app.bundleID).ipa"), bundleID: app.bundleID,
            displayVersion: app.version ?? "1", externalVersionID: "1")
    }
}

@MainActor
final class AppStoreModelTests: XCTestCase {
    private let free = AppStoreApp(id: 1, bundleID: "com.example.free", name: "Free", price: 0, formattedPrice: "Free")
    private let paid = AppStoreApp(id: 2, bundleID: "com.example.paid", name: "Paid", price: 4.99, formattedPrice: "$4.99")
    private let account = IPAToolAccount(email: "a@example.com", name: "A Person")

    private func model(
        search: FakeSearch = FakeSearch(), downloader: FakeDownloader? = FakeDownloader(), country: String = "IN"
    ) -> AppStoreModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("eider-appstore-\(UUID().uuidString)", isDirectory: true)
        let model = AppStoreModel(
            downloadsDirectory: directory, countryCode: country, search: { search }, downloader: { downloader })
        model.searchDebounce = .zero
        return model
    }

    private func wait(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    // MARK: Search

    func testTypingSearchesTheLocaleStorefrontAndShowsResults() async {
        let search = FakeSearch()
        search.apps = [free]
        let model = model(search: search, country: "IN")
        model.query = "free"
        XCTAssertEqual(model.search, .searching)
        await wait { model.search == .results([self.free]) }
        XCTAssertEqual(search.searchedTerms, ["free|IN"])
    }

    func testOnlyTheNewestQueryPublishesAndAClearedQueryGoesIdle() async {
        let search = FakeSearch()
        search.apps = [free]
        let model = model(search: search)
        model.searchDebounce = .milliseconds(80)
        model.query = "f"
        model.query = "fr"
        model.query = "fre"
        await wait { model.search == .results([self.free]) }
        XCTAssertEqual(search.searchedTerms, ["fre|IN"], "the keys typed inside the debounce never searched")
        model.query = "  "
        XCTAssertEqual(model.search, .idle)
    }

    func testASearchFailureIsPlainLanguage() async {
        let search = FakeSearch()
        search.failure = URLError(.notConnectedToInternet)
        let model = model(search: search)
        model.query = "x"
        await wait { if case .failed = model.search { return true } else { return false } }
        guard case .failed(let text) = model.search else { return XCTFail() }
        XCTAssertTrue(text.contains("Could not reach the App Store"))
    }

    func testStorefrontFollowsTheLocaleRegionAndDefaultsToUS() {
        XCTAssertEqual(AppStoreModel.defaultCountryCode(locale: Locale(identifier: "en_IN")), "IN")
        XCTAssertEqual(AppStoreModel.defaultCountryCode(locale: Locale(identifier: "en")), "US")
    }

    // MARK: Account

    func testWithoutIPAToolTheStateSaysSoAndNothingElseIsAsked() async {
        let model = model(downloader: nil)
        await model.refreshAccount()
        XCTAssertEqual(model.account, .ipatoolMissing)
        model.beginSignIn()
        XCTAssertNil(model.signIn, "there is nothing to sign in with")
        XCTAssertFalse(model.canGet(free))
    }

    func testSignedOutAndSignedInStatesComeFromTheDownloader() async {
        let downloader = FakeDownloader()
        let model = model(downloader: downloader)
        await model.refreshAccount()
        XCTAssertEqual(model.account, .signedOut)
        downloader.current = account
        await model.refreshAccount()
        XCTAssertEqual(model.account, .signedIn(account))
    }

    func testSignInWithTwoFactorSubmitsTheCodeOnTheSameSession() async {
        let downloader = FakeDownloader()
        let session = FakeSession(result: .success(.signedIn(account)))
        downloader.signInResult = .success((.needsCode, session))
        let model = model(downloader: downloader)
        await model.refreshAccount()
        model.beginSignIn()
        XCTAssertEqual(model.signIn?.step, .credentials)

        await model.signIn(email: " a@example.com ", password: "secret")
        XCTAssertEqual(downloader.signInEmails, ["a@example.com"])
        XCTAssertEqual(model.signIn?.step, .needsCode)

        await model.submit(code: "123456")
        XCTAssertEqual(session.codes, ["123456"])
        XCTAssertEqual(model.account, .signedIn(account))
        XCTAssertNil(model.signIn, "the sheet closes once signed in")
    }

    func testAWrongPasswordKeepsTheSheetOpenWithAMessage() async {
        let downloader = FakeDownloader()
        downloader.signInResult = .failure(AppStoreError.invalidCredentials("bad"))
        let model = model(downloader: downloader)
        await model.refreshAccount()
        model.beginSignIn()
        await model.signIn(email: "a@example.com", password: "nope")
        XCTAssertEqual(model.signIn?.error, "Apple did not accept that email and password. Check them and try again.")
        XCTAssertEqual(model.signIn?.isWorking, false)
        XCTAssertEqual(model.account, .signedOut)
    }

    func testCancellingTheSheetCancelsTheWaitingSession() async {
        let downloader = FakeDownloader()
        let session = FakeSession(result: .success(.needsCode))
        downloader.signInResult = .success((.needsCode, session))
        let model = model(downloader: downloader)
        await model.refreshAccount()
        model.beginSignIn()
        await model.signIn(email: "a@example.com", password: "x")
        await model.cancelSignIn()
        XCTAssertTrue(session.cancelled)
        XCTAssertNil(model.signIn)
    }

    func testSignOutReturnsToSignedOut() async {
        let downloader = FakeDownloader()
        downloader.current = account
        let model = model(downloader: downloader)
        await model.refreshAccount()
        await model.signOut()
        XCTAssertTrue(downloader.signedOut)
        XCTAssertEqual(model.account, .signedOut)
    }

    // MARK: Get

    func testAFreeAppNeedsConfirmationAndThenDownloadsWithTheLicence() async {
        let downloader = FakeDownloader()
        downloader.current = account
        let model = model(downloader: downloader)
        var handed: [AppStoreDownload] = []
        model.onDownloaded = { handed.append($0) }
        await model.refreshAccount()

        model.requestGet(free)
        XCTAssertEqual(model.pendingLicense, free)
        XCTAssertTrue(downloader.calls.isEmpty, "nothing is asked of Apple before the person agrees")

        model.confirmGet()
        await wait { if case .finished = model.downloads[self.free.id] { return true } else { return false } }
        XCTAssertEqual(downloader.calls, [.init(id: 1, acquireLicense: true, version: nil)])
        XCTAssertEqual(handed.map(\.bundleID), ["com.example.free"])
        XCTAssertNil(model.pendingLicense)
    }

    func testDecliningTheConfirmationDownloadsNothing() async {
        let downloader = FakeDownloader()
        downloader.current = account
        let model = model(downloader: downloader)
        await model.refreshAccount()
        model.requestGet(free)
        model.pendingLicense = nil
        model.confirmGet()
        XCTAssertTrue(downloader.calls.isEmpty)
        XCTAssertNil(model.downloads[free.id])
    }

    func testAPaidAppIsNeverBought() async {
        let downloader = FakeDownloader()
        downloader.current = account
        let model = model(downloader: downloader)
        await model.refreshAccount()
        XCTAssertFalse(model.canGet(paid))
        model.requestGet(paid)
        XCTAssertNil(model.pendingLicense)
        model.pendingLicense = paid
        model.confirmGet()
        XCTAssertTrue(downloader.calls.isEmpty, "even a forced confirmation reaches no purchase path")
    }

    func testGetNeedsASignedInAccount() async {
        let model = model(downloader: FakeDownloader())
        await model.refreshAccount()
        model.requestGet(free)
        XCTAssertNil(model.pendingLicense)
    }

    func testAFailedDownloadShowsAMessageAndExpiredSignInRefreshesTheAccount() async {
        let downloader = FakeDownloader()
        downloader.current = account
        downloader.downloadError = AppStoreError.signInExpired
        let model = model(downloader: downloader)
        await model.refreshAccount()
        downloader.current = nil
        model.requestGet(free)
        model.confirmGet()
        await wait { if case .failed = model.downloads[self.free.id] { return true } else { return false } }
        XCTAssertEqual(model.downloads[free.id], .failed("Your Apple Account session has expired. Sign in again."))
        await wait { model.account == .signedOut }
        model.dismissDownload(free)
        XCTAssertNil(model.downloads[free.id])
    }

    // MARK: Messages and the install hook

    func testEveryStoreErrorHasAPlainMessage() {
        let errors: [AppStoreError] = [
            .twoFactorCodeRequired, .invalidCredentials("x"), .signInExpired, .paidAppNotOwned, .licenseRequired,
            .unavailable("Removed from sale."), .server("Boom."), .deviceProofRequired("AMD"),
        ]
        for error in errors {
            let text = AppStoreErrorText.storeMessage(for: error)
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("AppStoreError"), "\(text)")
        }
        XCTAssertEqual(AppStoreErrorText.storeMessage(for: .unavailable("Removed from sale.")),
                       "This app is not available: Removed from sale.")
        XCTAssertNil(AppStoreErrorText.message(for: CancellationError()))
    }

    func testTheAppModelOwnsTheSectionAndItsDownloadFolderIsUnderEiderHome() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("eider-home-\(UUID().uuidString)")
        let paths = EiderPaths(home: home)
        let model = AppModel(paths: paths, backend: StubBackend())
        XCTAssertEqual(model.appStore.downloadsDirectory.deletingLastPathComponent().path, home.path)
        XCTAssertEqual(SidebarSection.appStore.title, "App Store")
        XCTAssertEqual(SidebarSection.library.title, "Library")
    }
}
