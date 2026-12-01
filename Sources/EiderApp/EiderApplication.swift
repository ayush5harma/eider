import AppKit
import EiderKit
import SwiftUI

/// One model for the whole process: the app delegate receives opened files and
/// links before any view exists, and must hand them to the same state the
/// window draws.
@MainActor
enum Shared {
    /// A snapshot run swaps the App Store section's network and Telegram for stand-ins.
    static let model = AppModel(appStore: SnapshotRunner.directory(from: CommandLine.arguments) == nil ? nil : SnapshotAppStore.model())
    static let snapshotDirectory = SnapshotRunner.directory(from: CommandLine.arguments)
}

@main
struct EiderApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Eider", id: "main") {
            RootView(model: Shared.model)
                .frame(minWidth: 820, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 720)
        .commands { EiderCommands(model: Shared.model) }

        Settings {
            SettingsView(model: Shared.model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let status = UpdateRun.statusFile(from: CommandLine.arguments) {
            Task { @MainActor in await UpdateRun.run(Shared.model, status: status) }
            return
        }
        guard let directory = Shared.snapshotDirectory else { return }
        // Deliberately no NSApp.activate: the run is for verification and must
        // not take the keyboard from whoever is working.
        Task { @MainActor in
            await SnapshotRunner(model: Shared.model, directory: directory).run()
        }
    }

    /// Double-clicked or dropped-on-Dock `.ipa` files and `eider://` links.
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in Shared.model.handleOpened(urls) }
    }
}

struct EiderCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Install IPA...") { chooseIPAFile(model) }
                .keyboardShortcut("o")
        }
        CommandGroup(after: .sidebar) {
            Button("Refresh Sources") { Task { await model.refreshAllSources() } }
                .keyboardShortcut("r")
        }
        CommandGroup(after: .help) {
            Button("Check for Updates...") { Task { await model.checkForUpdates() } }
        }
    }
}

@MainActor
func chooseIPAFile(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.init(filenameExtension: "ipa")].compactMap { $0 }
    panel.allowsMultipleSelection = false
    panel.message = "Choose an .ipa file to install"
    if panel.runModal() == .OK { model.handleFiles(panel.urls) }
}

/// `--update-now <status file>`: a verification aid, not a feature. It does
/// what "Check for Updates..." followed by "Update and Relaunch" does, with no
/// click, so Scripts/update-e2e.sh can prove the whole path (download, checks,
/// replace, relaunch) on a copy of the app in a temporary folder. The outcome
/// goes to the status file because `open` does not report an exit status.
@MainActor
enum UpdateRun {
    static func statusFile(from arguments: [String]) -> URL? {
        guard let index = arguments.firstIndex(of: "--update-now"), arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: arguments[index + 1])
    }

    static func run(_ model: AppModel, status: URL) async {
        func finish(_ text: String) {
            try? Data(text.utf8).write(to: status, options: .atomic)
        }
        await model.checkForUpdates()
        switch model.releaseCheck {
        case .newer(let version, _, .some):
            if await model.installAppUpdate() {
                finish("updated \(EiderVersion.current) -> \(version)")
                AppRelauncher.relaunch(activates: false)
            } else if case .failed(let message) = model.appUpdate {
                finish("failed: \(message)")
                NSApp.terminate(nil)
            }
        case .newer(let version, _, .none):
            finish("failed: release \(version) lists no app archive with a checksum")
            NSApp.terminate(nil)
        case .upToDate(let current):
            finish("up to date at \(current)")
            NSApp.terminate(nil)
        case .failed(let message):
            finish("failed: \(message)")
            NSApp.terminate(nil)
        case .idle, .checking:
            finish("failed: the check did not finish")
            NSApp.terminate(nil)
        }
    }
}
