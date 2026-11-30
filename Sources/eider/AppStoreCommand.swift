import ArgumentParser
import EiderKit
import Foundation

struct AppStoreCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appstore",
        abstract: "Find App Store apps and get a free app's decrypted IPA from a Telegram bot.",
        discussion: """
        search and info read Apple's public listings and need no account. get sends the listing's \
        address to @\(DecryptBot.username) from your own Telegram account, through tdl, and saves the \
        IPA the bot sends back; install it with `eider install <file>`. Only apps the store lists \
        as free can be asked for. telegram sets up tdl and its sign-in.
        """,
        subcommands: [
            AppStoreSearchCommand.self, AppStoreInfoCommand.self, AppStoreGetCommand.self, AppStoreTelegramCommand.self,
        ]
    )
}

/// The App Store country: --country, else this Mac's region, else US.
struct StorefrontOption: ParsableArguments {
    @Option(help: "Two-letter App Store country, such as US or IN (default: this Mac's region).")
    var country: String?

    var code: String { country?.uppercased() ?? StoreSearch.defaultCountryCode() }

    func validate() throws {
        guard let country else { return }
        guard country.count == 2, country.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            throw ValidationError("--country takes a two-letter country code, such as US or IN.")
        }
    }
}

extension CommonOptions {
    /// `guarded`, with the App Store section's errors reported in the CLI's own form.
    func appStore(_ body: (Output) async throws -> Void) async throws {
        try await guarded { output in
            do {
                try await body(output)
            } catch let error as OperationFailure {
                throw error
            } catch let error as StoreSearchError {
                throw OperationFailure(code: "appstore.search", message: AppStoreText.message(for: error) ?? "")
            } catch let error as TelegramError {
                let code = error == .signedOut ? "appstore.telegram_signed_out" : "appstore.telegram"
                throw OperationFailure(code: code, message: AppStoreText.message(for: error) ?? "")
            } catch let error as DecryptRequestError {
                throw OperationFailure(code: "appstore.request", message: AppStoreText.message(for: error) ?? "")
            }
        }
    }
}

private func requireTool() throws -> TelegramTool {
    guard let tool = TelegramTool.locate() else {
        throw OperationFailure(code: "appstore.tdl_missing",
                               message: "tdl is not installed. Run `eider appstore telegram setup` to download it into Eider's folder.")
    }
    return tool
}

/// How a listing is shown by `search` and `info`.
struct StoreListingRow: Encodable {
    let id: Int64
    let bundleID: String
    let name: String
    let seller: String?
    let version: String?
    let price: String
    let sizeBytes: Int64?
    let minimumOS: String?
    let address: String

    init(_ listing: StoreListing) {
        id = listing.id
        bundleID = listing.bundleID
        name = listing.name
        seller = listing.sellerName
        version = listing.version
        price = listing.isFree ? "Free" : (listing.formattedPrice ?? listing.price.map { String($0) } ?? "Paid")
        sizeBytes = listing.fileSizeBytes
        minimumOS = listing.minimumOSVersion
        address = listing.requestURL.absoluteString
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

    private struct Payload: Encodable { let apps: [StoreListingRow] }

    func run() async throws {
        try await common.appStore { output in
            let rows = try await StoreSearch().search(term, countryCode: storefront.code, limit: limit).map(StoreListingRow.init)
            let text = rows.isEmpty
                ? "No apps found."
                : Table.render(["NAME", "BUNDLE ID", "VERSION", "PRICE"], rows.map { [$0.name, $0.bundleID, $0.version ?? "-", $0.price] })
            output.result(Payload(apps: rows), text: text)
        }
    }
}

/// An app named on the command line: a bundle id, an App Store id, or an
/// apps.apple.com address (its `id<digits>` part is what counts).
func storeListing(named target: String, countryCode: String) async throws -> StoreListing {
    let search = StoreSearch()
    let found: StoreListing?
    if let id = Int64(target) {
        found = try await search.lookup(id: id, countryCode: countryCode)
    } else if target.contains("apps.apple.com"),
              let match = target.range(of: #"/id(\d+)"#, options: .regularExpression),
              let id = Int64(target[match].dropFirst(3)) {
        found = try await search.lookup(id: id, countryCode: countryCode)
    } else {
        found = try await search.lookup(bundleID: target, countryCode: countryCode)
    }
    guard let found else {
        throw OperationFailure(code: "appstore.not_found", message: "The App Store in \(countryCode) lists no iPhone or iPad app for \(target).")
    }
    return found
}

struct AppStoreInfoCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "info", abstract: "Show an App Store listing.")

    @Argument(help: "A bundle id, an App Store id, or an apps.apple.com address.")
    var app: String

    @OptionGroup var storefront: StorefrontOption
    @OptionGroup var common: CommonOptions

    private struct Payload: Encodable { let app: StoreListingRow }

    func run() async throws {
        try await common.appStore { output in
            let row = StoreListingRow(try await storeListing(named: app, countryCode: storefront.code))
            let lines = [
                "\(row.name) \(row.version ?? "")", "Seller: \(row.seller ?? "-")", "Bundle id: \(row.bundleID)",
                "Price: \(row.price)", "Size: \(row.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "-")",
                "Requires: iOS \(row.minimumOS ?? "-")", "Listing: \(row.address)",
            ]
            output.result(Payload(app: row), text: lines.joined(separator: "\n"))
        }
    }
}

struct AppStoreGetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "get",
        abstract: "Ask the Telegram bot for a free app's decrypted IPA and save it."
    )

    @Argument(help: "A bundle id, an App Store id, or an apps.apple.com address.")
    var app: String

    @Option(name: .customLong("output"), help: "Save into this folder (default: Eider's own Telegram folder).")
    var output: String?

    @Flag(help: "Install the fetched app with the default options, and track it in Updates.")
    var install = false

    @OptionGroup var storefront: StorefrontOption
    @OptionGroup var common: CommonOptions

    private struct Payload: Encodable {
        let bundleID: String
        let file: String
        let app: InstalledApp?
    }

    func run() async throws {
        try await common.appStore { out in
            let tool = try requireTool()
            let listing = try await storeListing(named: app, countryCode: storefront.code)
            let directory = output.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
                ?? EiderPaths().telegram.appendingPathComponent("IPAs", isDirectory: true)
            let json = common.json
            let fetched = try await DecryptBot(bridge: tool).fetch(listing, into: directory) { progress in
                guard !json else { return }
                switch progress {
                case .sending: writeError("Asking @\(DecryptBot.username) for \(listing.name) ...")
                case .waiting(let words?): writeError("Bot: \(words)")
                case .waiting(nil): writeError("Sent. Waiting for the bot ...")
                case .downloading(let fraction) where fraction == 0: writeError("Downloading ...")
                case .downloading: break
                }
            }
            guard install else {
                out.result(Payload(bundleID: listing.bundleID, file: fetched.ipa.path, app: nil),
                           text: "Saved \(fetched.ipa.path)\nInstall it with: eider install \"\(fetched.ipa.path)\"")
                return
            }
            // The listing's address is recorded as where the app came from, as the Mac app does.
            var options = InstallOptions()
            options.sourceURL = listing.requestURL
            options.origin = StoreOrigin.origin(for: listing)
            let app = try await AppOperations().install(localIPA: fetched.ipa, options: options, onEvent: out.progressHandler())
            out.result(Payload(bundleID: listing.bundleID, file: fetched.ipa.path, app: app), text: "Installed \(app.path.path)")
        }
    }
}

struct AppStoreTelegramCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "telegram",
        abstract: "Set up tdl and the Telegram sign-in that `appstore get` uses.",
        subcommands: [TelegramStatusCommand.self, TelegramSetupCommand.self, TelegramLoginCommand.self, TelegramLogoutCommand.self]
    )
}

struct TelegramStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Say whether tdl is installed and signed in.")

    @OptionGroup var common: CommonOptions

    private struct Payload: Encodable {
        let tdl: String?
        let signedIn: Bool
    }

    func run() async throws {
        try await common.appStore { output in
            guard let tool = TelegramTool.locate() else {
                output.result(Payload(tdl: nil, signedIn: false), text: "tdl is not installed. Run `eider appstore telegram setup`.")
                return
            }
            let signedIn = try await tool.isSignedIn()
            output.result(Payload(tdl: tool.executable.path, signedIn: signedIn),
                          text: "tdl: \(tool.executable.path)\nTelegram: \(signedIn ? "signed in" : "signed out (run `eider appstore telegram login`)")")
        }
    }
}

struct TelegramSetupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "setup",
        abstract: "Download tdl \(TelegramTool.version) from its GitHub releases into Eider's folder."
    )

    @OptionGroup var common: CommonOptions

    private struct Payload: Encodable { let tdl: String }

    func run() async throws {
        try await common.appStore { output in
            let tool = try await TelegramTool.install()
            output.result(Payload(tdl: tool.executable.path), text: "Installed \(tool.executable.path)")
        }
    }
}

struct TelegramLoginCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "login",
        abstract: "Sign in to Telegram. tdl asks for your phone number, the login code and your two-step password."
    )

    @OptionGroup var common: CommonOptions

    func run() async throws {
        try await common.appStore { output in
            let tool = try requireTool()
            // tdl prompts on this terminal itself: Eider sees none of what is typed.
            let process = Process()
            process.executableURL = tool.executable
            process.arguments = ["login", "-T", "code"]
            var environment = ProcessInfo.processInfo.environment
            environment["HOME"] = tool.home.path
            process.environment = environment
            try FileManager.default.createDirectory(at: tool.home, withIntermediateDirectories: true)
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw OperationFailure(code: "appstore.telegram", message: "tdl did not sign in (status \(process.terminationStatus)).")
            }
            output.result(text: "Signed in to Telegram.")
        }
    }
}

struct TelegramLogoutCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "logout",
        abstract: "Forget the Telegram sign-in on this Mac. End the session itself in Telegram, under Devices."
    )

    @OptionGroup var common: CommonOptions

    func run() async throws {
        try await common.appStore { output in
            try await requireTool().signOut()
            output.result(text: "Signed out on this Mac. The session stays listed under Devices in Telegram until you end it there.")
        }
    }
}
