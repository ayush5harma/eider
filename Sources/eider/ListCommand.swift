import ArgumentParser
import EiderKit
import Foundation

struct ListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List installed apps and mark those with an update.")

    @OptionGroup var common: CommonOptions

    private struct Row: Encodable {
        let app: InstalledApp
        let update: UpdateInfo?
    }

    private struct UpdateInfo: Encodable {
        /// The offered entry's name: in a tweak source it carries the tweak's version.
        let name: String
        let version: String
        let build: String?
        let source: String
        /// What the table shows: the name when the app's own version stays the same.
        var label: String { isSameAppVersion ? name : version }
        private let isSameAppVersion: Bool

        private enum CodingKeys: String, CodingKey { case name, version, build, source }

        init(_ offer: AvailableUpdate) {
            name = offer.app.name
            version = offer.version.version
            build = offer.version.build
            source = offer.sourceURL.absoluteString
            isSameAppVersion = offer.isSameAppVersion
        }
    }

    private struct Payload: Encodable { let apps: [Row] }

    func run() async throws {
        try await common.guarded { output in
            let operations = AppOperations()
            let apps = try await operations.library.all()
            // Apps from the App Store section are checked against Apple's current listing.
            let store = StoreUpdateChecker.offers(installed: apps, listings: await StoreCLI.listings(installed: apps))
            let offers = StoreUpdateChecker.merge(catalog: try await operations.availableUpdates(), store: store, installed: apps)
            let updates = Dictionary(uniqueKeysWithValues: offers.map { ($0.installed.bundleID, $0) })
            let rows = apps.map { app in
                Row(app: app, update: updates[app.bundleID].map(UpdateInfo.init))
            }
            let table = Table.render(
                ["NAME", "BUNDLE ID", "VERSION", "UPDATE", "PATH"],
                rows.map { [$0.app.name, $0.app.bundleID, $0.app.version, $0.update.map { "-> \($0.label)" } ?? "-", $0.app.path.path] })
            output.result(Payload(apps: rows), text: rows.isEmpty ? "No apps installed." : table)
        }
    }
}
