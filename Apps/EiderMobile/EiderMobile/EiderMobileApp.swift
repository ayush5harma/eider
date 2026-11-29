import SwiftUI

@main
struct EiderMobileApp: App {
    @State private var model = MobileModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task {
                    await model.start()
                    #if DEBUG
                    await ScreenshotDriver.run(model)
                    #endif
                }
                // eider:// links, and IPAs opened from Files or the share sheet.
                .onOpenURL { url in
                    Task { await model.handle(url) }
                }
        }
        // The iPad menu bar and the Command-key overlay; a hardware keyboard on
        // iPhone gets the same shortcuts.
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Source") {
                    model.tab = .sources
                    model.focusRequest = .addSource
                }
                .keyboardShortcut("n")
            }
            CommandGroup(after: .textEditing) {
                Button("Search Apps") {
                    model.tab = .browse
                    model.focusRequest = .search
                }
                .keyboardShortcut("f")
            }
            CommandGroup(after: .sidebar) {
                Button("Refresh Sources") {
                    Task { await model.refreshAllSources() }
                }
                .keyboardShortcut("r")
                .disabled(model.isRefreshing || model.sources.isEmpty)
            }
        }
    }
}
