import EiderAppStore
import EiderKit
import Foundation

/// Stand-ins for the App Store section in a `--snapshot` run: the pictures
/// must not depend on the network (a freshly built binary may not reach Apple
/// at all), on whether ipatool is installed, or on whose account is signed in.
enum SnapshotAppStore {
    static let apps: [AppStoreApp] = [
        AppStoreApp(
            id: 1001, bundleID: "org.example.notes", name: "Aurora Notes", sellerName: "Aurora Labs", version: "4.2.1",
            price: 0, formattedPrice: "Free", fileSizeBytes: 148_000_000, minimumOSVersion: "16.0",
            releaseNotes: "Faster search across large notebooks.\nFixes a rare crash when pasting images.",
            summary: "Write, sort and find your notes on every device. Notebooks, tags and a quick search that keeps up with thousands of notes."),
        AppStoreApp(
            id: 1002, bundleID: "org.example.chat", name: "Harbor Chat", sellerName: "Harbor Messaging Ltd", version: "9.0",
            price: 0, formattedPrice: "Free", fileSizeBytes: 252_000_000, minimumOSVersion: "15.0"),
        AppStoreApp(
            id: 1003, bundleID: "org.example.sketch", name: "Pocket Sketch Pro", sellerName: "Inkwell Studio", version: "2.7",
            price: 4.99, formattedPrice: "$4.99", fileSizeBytes: 96_000_000, minimumOSVersion: "16.4",
            releaseNotes: "A new pencil brush.",
            summary: "A drawing app with layers, a pencil that feels like one and exports that keep their resolution."),
        AppStoreApp(
            id: 1004, bundleID: "org.example.weather", name: "Cloudline", sellerName: "Meteo Works", version: "3.14",
            price: 0, formattedPrice: "Free", fileSizeBytes: 74_000_000, minimumOSVersion: "16.0"),
        AppStoreApp(
            id: 1005, bundleID: "org.example.tasks", name: "Tally Tasks", sellerName: "Tally GmbH", version: "1.9.3",
            price: 0, formattedPrice: "Free", fileSizeBytes: 61_000_000, minimumOSVersion: "15.0"),
    ]

    static let account = IPAToolAccount(email: "reader@example.com", name: "Sample Reader")

    @MainActor static func model() -> AppStoreModel {
        let store = AppStoreModel(
            downloadsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("eider-snapshot-appstore"),
            countryCode: "US", search: { Search() }, downloader: { Downloader() })
        store.searchDebounce = .zero
        return store
    }

    struct Search: AppStoreSearching {
        func search(_ term: String, countryCode: String, limit: Int) async throws -> [AppStoreApp] { SnapshotAppStore.apps }
    }

    /// Signed in only when told to. A download stops at 40% and waits to be
    /// cancelled, so the progress state can be drawn; one that `finishes`
    /// returns at once, naming a file that is never written, so the finished
    /// state can be drawn too.
    final class Downloader: AppStoreDownloading, @unchecked Sendable {
        private let lock = NSLock()
        private var signedIn: Bool
        private let finishes: Bool

        init(signedIn: Bool = false, finishes: Bool = false) {
            self.signedIn = signedIn
            self.finishes = finishes
        }

        func account() async throws -> IPAToolAccount? { lock.withLock { signedIn } ? SnapshotAppStore.account : nil }
        func beginSignIn(email: String, password: String) async throws -> (IPAToolSignInStep, IPAToolSignInSession?) {
            (.needsCode, nil)
        }
        func signOut() async throws { lock.withLock { signedIn = false } }

        func download(
            _ app: AppStoreApp, externalVersionID: String?, acquireLicense: Bool, into directory: URL,
            progress: @escaping @Sendable (Double) -> Void
        ) async throws -> AppStoreDownload {
            if finishes {
                return AppStoreDownload(
                    ipa: directory.appendingPathComponent("\(app.bundleID).ipa"), bundleID: app.bundleID,
                    displayVersion: app.version ?? "", externalVersionID: "")
            }
            progress(0.4)
            try await Task.sleep(for: .seconds(600))
            throw CancellationError()
        }
    }
}
