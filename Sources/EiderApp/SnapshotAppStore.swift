import EiderKit
import Foundation

/// Stand-ins for the App Store section in a `--snapshot` run: the pictures
/// must not depend on the network (a freshly built binary may not reach Apple
/// at all), on whether tdl is installed, or on anyone's Telegram account.
enum SnapshotAppStore {
    static let listings: [StoreListing] = [
        StoreListing(
            id: 1001, bundleID: "org.example.notes", name: "Aurora Notes", sellerName: "Aurora Labs", version: "4.2.1",
            price: 0, formattedPrice: "Free", fileSizeBytes: 148_000_000, minimumOSVersion: "16.0",
            releaseNotes: "Faster search across large notebooks.\nFixes a rare crash when pasting images.",
            summary: "Write, sort and find your notes on every device. Notebooks, tags and a quick search that keeps up with thousands of notes."),
        StoreListing(
            id: 1002, bundleID: "org.example.chat", name: "Harbor Chat", sellerName: "Harbor Messaging Ltd", version: "9.0",
            price: 0, formattedPrice: "Free", fileSizeBytes: 252_000_000, minimumOSVersion: "15.0"),
        StoreListing(
            id: 1003, bundleID: "org.example.sketch", name: "Pocket Sketch Pro", sellerName: "Inkwell Studio", version: "2.7",
            price: 4.99, formattedPrice: "$4.99", fileSizeBytes: 96_000_000, minimumOSVersion: "16.4",
            releaseNotes: "A new pencil brush.",
            summary: "A drawing app with layers, a pencil that feels like one and exports that keep their resolution."),
        StoreListing(
            id: 1004, bundleID: "org.example.weather", name: "Cloudline", sellerName: "Meteo Works", version: "3.14",
            price: 0, formattedPrice: "Free", fileSizeBytes: 74_000_000, minimumOSVersion: "16.0"),
        StoreListing(
            id: 1005, bundleID: "org.example.tasks", name: "Tally Tasks", sellerName: "Tally GmbH", version: "1.9.3",
            price: 0, formattedPrice: "Free", fileSizeBytes: 61_000_000, minimumOSVersion: "15.0"),
        // The app the smoke run installs, so one listing draws as installed.
        StoreListing(
            id: 1006, bundleID: "local.ipa-install-on-mac.probe", name: "IPA Probe", sellerName: "Eider tests", version: "1.0",
            price: 0, formattedPrice: "Free", fileSizeBytes: 2_400_000, minimumOSVersion: "14.0",
            summary: "Checks the camera and the keychain at launch."),
    ]

    @MainActor static func model() -> AppStoreModel {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("eider-snapshot-appstore")
        let store = AppStoreModel(
            paths: EiderPaths(home: home), countryCode: "US", search: { _, _ in SnapshotAppStore.listings },
            bridge: { Bridge() }, installer: { Bridge() })
        store.searchDebounce = .zero
        return store
    }

    /// What the stand-in bot does with a request.
    enum Answer: Sendable {
        /// Says it is queued and never delivers.
        case queued
        /// Delivers, and the download stops at 40%.
        case stalls
        /// Delivers, and the download finishes at once.
        case delivers
    }

    final class Bridge: TelegramBridge, @unchecked Sendable {
        private let signedIn: Bool
        private let answer: Answer

        init(signedIn: Bool = false, answer: Answer = .queued) {
            self.signedIn = signedIn
            self.answer = answer
        }

        func isSignedIn() async throws -> Bool { signedIn }
        func beginSignIn(phone: String) async throws -> any TelegramSignInSession { Session() }
        func signOut() async throws {}
        func send(_ text: String, to chat: String) async throws -> Int { 10 }

        func messages(in chat: String, last count: Int) async throws -> [TelegramMessage] {
            switch answer {
            case .queued:
                return [TelegramMessage(id: 11, text: "Added to the queue. Position: 2")]
            case .stalls, .delivers:
                return [TelegramMessage(id: 12, document: .init(name: "org.example.notes-4.2.1.ipa", bytes: 148_000_000))]
            }
        }

        func download(_ message: TelegramMessage, from chat: String, into directory: URL,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
            if case .stalls = answer {
                progress(0.4)
                try await Task.sleep(for: .seconds(600))
                throw CancellationError()
            }
            // An empty file: the finished state only needs something to point at.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("\(message.id)_\(message.document?.name ?? "app.ipa")")
            FileManager.default.createFile(atPath: file.path, contents: Data())
            return file
        }
    }

    struct Session: TelegramSignInSession {
        func submit(code: String) async throws -> TelegramSignInStep { .needsPassword }
        func submit(password: String) async throws -> TelegramSignInStep { .signedIn }
        func cancel() async {}
    }
}
