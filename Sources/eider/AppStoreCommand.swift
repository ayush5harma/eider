import ArgumentParser
import Darwin
import EiderAppStore
import EiderKit
import Foundation

struct AppStoreCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appstore",
        abstract: "Find App Store apps and download their IPAs. Signing in and downloading use ipatool.",
        discussion: """
        search and info ask the App Store directly and need no account. account, login, logout \
        and download drive ipatool (\(IPATool.installHint)), which makes the device proofs Apple \
        requires for signing in. Downloads stay FairPlay-encrypted, as the App Store ships them; \
        Eider never decrypts, re-signs or buys an app.
        """,
        subcommands: [
            AppStoreSearchCommand.self, AppStoreInfoCommand.self, AppStoreAccountCommand.self,
            AppStoreLoginCommand.self, AppStoreLogoutCommand.self, AppStoreDownloadCommand.self,
        ]
    )
}

/// The App Store country: --country, else this Mac's region, else US.
struct StorefrontOption: ParsableArguments {
    @Option(help: "Two-letter App Store country, such as US or IN (default: this Mac's region).")
    var country: String?

    var code: String { (country ?? Locale.current.region?.identifier ?? "US").uppercased() }

    func validate() throws {
        guard let country else { return }
        guard country.count == 2, country.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            throw ValidationError("--country takes a two-letter country code, such as US or IN.")
        }
    }
}

extension CommonOptions {
    /// `guarded`, with App Store errors reported in the CLI's own form.
    func appStore(_ body: (Output) async throws -> Void) async throws {
        try await guarded { output in
            do {
                try await body(output)
            } catch let error as AppStoreError {
                throw OperationFailure(code: error.code, message: error.message)
            }
        }
    }
}

private func requireIPATool() throws -> IPATool {
    guard let tool = IPATool.locate() else {
        throw OperationFailure(code: "appstore.ipatool_missing", message: IPATool.missingMessage)
    }
    return tool
}

private func appStoreClient() -> AppStoreClient {
    AppStoreClient(guid: AppStoreDeviceGUID.stable())
}

/// How an App Store app is shown by `search` and `info`.
struct AppStoreRow: Encodable {
    let id: Int64
    let bundleID: String
    let name: String
    let seller: String?
    let version: String?
    let price: String
    let sizeBytes: Int64?
    let minimumOS: String?

    init(_ app: AppStoreApp) {
        id = app.id
        bundleID = app.bundleID
        name = app.name
        seller = app.sellerName
        version = app.version
        price = app.isFree ? "Free" : (app.formattedPrice ?? app.price.map { String($0) } ?? "Paid")
        sizeBytes = app.fileSizeBytes
        minimumOS = app.minimumOSVersion
    }
}

struct AppStoreSearchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "search", abstract: "Search the App Store for iPhone and iPad apps.")

    @Argument(help: "What to search for.")
    var term: String

    @Option(help: "How many apps to list, 1 to 50.")
    var limit = 10

    @OptionGroup var storefront: StorefrontOption
    @OptionGroup var common: CommonOptions

    func validate() throws {
        guard (1...50).contains(limit) else { throw ValidationError("--limit must be from 1 to 50.") }
        guard !term.trimmingCharacters(in: .whitespaces).isEmpty else { throw ValidationError("Give a term to search for.") }
    }

    private struct Payload: Encodable { let apps: [AppStoreRow] }

    func run() async throws {
        try await common.appStore { output in
            let rows = try await appStoreClient().search(term, countryCode: storefront.code, limit: limit).map(AppStoreRow.init)
            let text = rows.isEmpty
                ? "No apps found."
                : Table.render(["NAME", "BUNDLE ID", "VERSION", "PRICE"], rows.map { [$0.name, $0.bundleID, $0.version ?? "-", $0.price] })
            output.result(Payload(apps: rows), text: text)
        }
    }
}

struct AppStoreInfoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "info", abstract: "Show an App Store app by its bundle id.")

    @Argument(help: "The app's bundle id, such as org.whispersystems.signal.")
    var bundleID: String

    @OptionGroup var storefront: StorefrontOption
    @OptionGroup var common: CommonOptions

    func validate() throws { try requireBundleID(bundleID) }

    func run() async throws {
        try await common.appStore { output in
            guard let app = try await appStoreClient().lookup(bundleID: bundleID, countryCode: storefront.code) else {
                throw AppStoreError.unavailable("The \(storefront.code) App Store has no app with the bundle id \(bundleID).")
            }
            let row = AppStoreRow(app)
            let size = row.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "-"
            let text = """
            \(row.name)
            Bundle id:    \(row.bundleID)
            App Store id: \(row.id)
            Seller:       \(row.seller ?? "-")
            Version:      \(row.version ?? "-")
            Price:        \(row.price)
            Size:         \(size)
            Needs iOS:    \(row.minimumOS ?? "-")
            """
            output.result(row, text: text)
        }
    }
}

struct AppStoreAccountCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "account", abstract: "Show the Apple Account ipatool is signed in with.")

    @OptionGroup var common: CommonOptions

    private struct Payload: Encodable {
        let signedIn: Bool
        let email: String?
        let name: String?
    }

    func run() async throws {
        try await common.appStore { output in
            let account = try await requireIPATool().account()
            let text = account.map { "Signed in as \($0.name) (\($0.email))." } ?? "Not signed in. Run: eider appstore login"
            output.result(Payload(signedIn: account != nil, email: account?.email, name: account?.name), text: text)
        }
    }
}

struct AppStoreLoginCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "login",
        abstract: "Sign in to the App Store with your Apple Account.",
        discussion: """
        The password is read from the terminal with echo off, and there is no --password option: \
        a password on a command line can be read by any process on this Mac and is kept in \
        shell history. If Apple sends a code to your trusted devices, you are asked for it. \
        The first sign-in on a Mac can take a few minutes.
        """
    )

    @Option(help: "Your Apple Account email (asked for when left out).")
    var email: String?

    @OptionGroup var common: CommonOptions

    func run() async throws {
        try await common.appStore { output in
            let tool = try requireIPATool()
            let email = try self.email ?? Terminal.ask("Apple Account email: ")
            guard !email.isEmpty else { throw ValidationError("An Apple Account email is required.") }
            let password = try Terminal.secret("Password for \(email): ")
            writeError("Signing in. The first sign-in on this Mac can take a few minutes.")
            var (step, session) = try await tool.beginSignIn(email: email, password: password)
            if step == .needsCode, let session {
                let code = try Terminal.ask("Code sent to your trusted devices: ")
                step = try await session.submit(code: code)
            }
            guard case .signedIn(let account) = step else { throw AppStoreError.twoFactorCodeRequired }
            output.result(account, text: "Signed in as \(account.name) (\(account.email)).")
        }
    }
}

struct AppStoreLogoutCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "logout", abstract: "Sign out of the App Store (ipatool forgets the account).")

    @OptionGroup var common: CommonOptions

    func run() async throws {
        try await common.appStore { output in
            try await requireIPATool().signOut()
            output.result(text: "Signed out.")
        }
    }
}

struct AppStoreDownloadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "download",
        abstract: "Download an App Store app's IPA (needs `eider appstore login`).",
        discussion: """
        The IPA stays FairPlay-encrypted, with your account's licence and iTunesMetadata.plist, \
        as the App Store ships it. A paid app must already be bought in the App Store.
        """
    )

    @Argument(help: "The app's bundle id, such as org.whispersystems.signal.")
    var bundleID: String

    @Option(name: .customLong("version"), help: "An external version id (default: the current version).")
    var externalVersionID: String?

    @Flag(help: "For a free app your account does not have yet: get it first, which adds it to your purchases.")
    var get = false

    @Option(help: "The folder to save the IPA in (default: the current folder).")
    var output: String?

    @Flag(help: "Then open the IPA in Apple's iOS App Installer, which installs it if the app may run on a Mac.")
    var install = false

    @OptionGroup var storefront: StorefrontOption
    @OptionGroup var common: CommonOptions

    func validate() throws {
        try requireBundleID(bundleID)
        if let externalVersionID, externalVersionID.isEmpty || !externalVersionID.allSatisfy(\.isNumber) {
            throw ValidationError("--version takes an external version id, which is a number.")
        }
    }

    private struct Payload: Encodable {
        let path: String
        let bundleID: String
        let version: String
        let externalVersionID: String?
        let openedInInstaller: Bool
    }

    func run() async throws {
        try await common.appStore { report in
            let tool = try requireIPATool()
            guard let app = try await appStoreClient().lookup(bundleID: bundleID, countryCode: storefront.code) else {
                throw AppStoreError.unavailable("The \(storefront.code) App Store has no app with the bundle id \(bundleID).")
            }
            if get && !app.isFree {
                throw OperationFailure(code: "appstore.paid_app", message: "--get is only for free apps: \(app.name) is paid. Buy it in the App Store first; Eider never buys apps.")
            }
            let folder = URL(fileURLWithPath: ((output ?? FileManager.default.currentDirectoryPath) as NSString).expandingTildeInPath)
            let showProgress = !common.json
            let tenths = ProgressTenths()
            if showProgress { writeError("Downloading \(app.name)...") }
            let result = try await tool.download(app, externalVersionID: externalVersionID, acquireLicense: get, into: folder) { fraction in
                guard showProgress, let step = tenths.next(fraction) else { return }
                writeError("  \(step * 10)%")
            }
            if install { try AppleIPAInstaller.open(result.ipa) }
            let payload = Payload(path: result.ipa.path, bundleID: result.bundleID, version: result.displayVersion,
                                  externalVersionID: result.externalVersionID.isEmpty ? nil : result.externalVersionID,
                                  openedInInstaller: install)
            var text = "Saved \(app.name) \(result.displayVersion) to \(result.ipa.path)"
            if install { text += "\nOpened it in Apple's iOS App Installer. \(AppleIPAInstaller.explanation)" }
            report.result(payload, text: text)
        }
    }
}

/// Lets through each new tenth of a download once, so a log is not flooded.
private final class ProgressTenths: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    func next(_ fraction: Double) -> Int? {
        let tenth = Int((min(max(fraction, 0), 1) * 10).rounded(.down))
        lock.lock()
        defer { lock.unlock() }
        guard tenth > last else { return nil }
        last = tenth
        return tenth
    }
}

/// Questions for the person at the terminal. They go to stderr, so stdout holds
/// only results (and stays valid JSON with --json).
enum Terminal {
    static func ask(_ question: String) throws -> String {
        guard isatty(STDIN_FILENO) != 0 else {
            throw OperationFailure(code: "appstore.needs_terminal", message: "Signing in asks questions: run it in a terminal.")
        }
        writeErrorInline(question)
        guard let line = readLine() else { throw CancellationError() }
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads from the terminal itself with echo off. RPP_REQUIRE_TTY refuses a
    /// pipe, so a password is never taken from a script's stdin.
    static func secret(_ question: String) throws -> String {
        var buffer = [CChar](repeating: 0, count: 1024)
        defer { buffer.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) } }
        guard let typed = readpassphrase(question, &buffer, buffer.count, RPP_REQUIRE_TTY) else {
            throw OperationFailure(code: "appstore.needs_terminal", message: "Signing in reads the password from a terminal: run it in Terminal.")
        }
        let password = String(cString: typed)
        guard !password.isEmpty else { throw ValidationError("A password is required.") }
        return password
    }

    private static func writeErrorInline(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}
