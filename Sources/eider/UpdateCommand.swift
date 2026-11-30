import ArgumentParser
import EiderKit

struct UpdateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Reinstall the newest version of an app, keeping its data."
    )

    @Argument(help: "The app's bundle id.")
    var bundleID: String?

    @Flag(name: .customLong("all"), help: "Update every app that has an update.")
    var all = false

    @Option(name: .customLong("interface-size"), help: "Also set how large the app draws: \(interfaceSizeValues). Kept from the installed app otherwise.")
    var interfaceSize: InterfaceScale?

    @OptionGroup var common: CommonOptions

    private struct Payload: Encodable {
        let updated: [InstalledApp]
        let current: [String]
    }

    func validate() throws {
        guard (bundleID != nil) != all else {
            throw ValidationError("Give a bundle id, or --all (not both).")
        }
        if let bundleID { try requireBundleID(bundleID) }
    }

    func run() async throws {
        try await common.appStore { output in
            let operations = AppOperations()
            // Apps from the App Store section are checked against Apple's
            // current listing and fetched through the Telegram bot; the rest
            // update from their sources.
            let installed = try await operations.library.all()
            let listings = await StoreCLI.listings(installed: installed)
            let store = StoreUpdateChecker.offers(installed: installed, listings: listings)
            var ids: [String] = []
            if let bundleID {
                ids = [bundleID]
            } else {
                ids = StoreUpdateChecker.merge(catalog: try await operations.availableUpdates(), store: store, installed: installed)
                    .map(\.installed.bundleID)
            }
            var updated: [InstalledApp] = []
            var current: [String] = []
            for id in ids {
                if let interfaceSize { _ = try await operations.setInterfaceScale(interfaceSize, bundleID: id) }
                if let app = try await operations.library.app(bundleID: id), StoreOrigin.isStore(app.origin?.sourceURL) {
                    guard let listing = listings[id] else {
                        throw OperationFailure(code: "appstore.search", message: "The App Store listing of \(app.name) could not be read.")
                    }
                    guard store.contains(where: { $0.installed.bundleID == id }) else {
                        current.append(id)
                        continue
                    }
                    let fetched = try await StoreCLI.fetch(listing, quiet: common.json)
                    updated.append(try await StoreCLI.install(fetched, listing: listing, replacing: app, output: output))
                } else if let app = try await operations.update(bundleID: id, onEvent: output.progressHandler()) {
                    updated.append(app)
                } else {
                    current.append(id)
                }
            }
            let lines = updated.map { "Updated \($0.name) to \($0.version)" } + current.map { "\($0) is up to date" }
            output.result(Payload(updated: updated, current: current), text: lines.isEmpty ? "Everything is up to date." : lines.joined(separator: "\n"))
        }
    }
}
