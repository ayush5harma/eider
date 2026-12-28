import EiderCore
import SwiftUI

/// Five sections in the system TabView: a tab bar on iPhone, a sidebar on iPad
/// (iOS 18 and later), and Liquid Glass on iOS 26 without any work here.
struct RootView: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        // Read here, in body, not inside the TabView's content closure: the tab
        // bar badge was read only there and stayed at 1 on the owner's iPhone
        // after Update All emptied the list, which reads the same array.
        tabs(updateBadge: model.updateBadgeCount)
            .sheet(item: $model.installRequest) { request in
                InstallSheet(request: request).longFormSheet()
            }
            .sheet(isPresented: $model.showingSettings) {
                SettingsView().longFormSheet()
            }
            .alert("Eider", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .alert(linkTitle, isPresented: Binding(
                get: { model.pendingLink != nil },
                set: { if !$0 { model.pendingLink = nil } })
            ) {
                Button("Cancel", role: .cancel) { model.pendingLink = nil }
                Button(linkAction) { Task { await model.confirmPendingLink() } }
            } message: {
                Text(linkMessage)
            }
            .alert(model.setupResult?.noticeTitle ?? "", isPresented: Binding(
                get: { model.setupResult != nil },
                set: { if !$0 { model.setupResult = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.setupResult?.noticeMessage ?? "")
            }
            // `initial` covers a launch that is already active.
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { Task { await model.importSetupFile() } }
            }
    }

    @ViewBuilder private func tabs(updateBadge: Int) -> some View {
        @Bindable var model = model
        if #available(iOS 26, *) {
            modernTabs(updateBadge: updateBadge).tabBarMinimizeBehavior(.onScrollDown)
        } else if #available(iOS 18, *) {
            modernTabs(updateBadge: updateBadge)
        } else {
            TabView(selection: $model.tab) {
                BrowseView().tabItem { Label("Browse", systemImage: TabSymbol.browse) }.tag(AppTab.browse)
                LibraryView().tabItem { Label("Library", systemImage: TabSymbol.library) }.tag(AppTab.library)
                UpdatesView().tabItem { Label("Updates", systemImage: TabSymbol.updates) }.tag(AppTab.updates)
                    .badge(updateBadge)
                SourcesView().tabItem { Label("Sources", systemImage: TabSymbol.sources) }.tag(AppTab.sources)
                CertificatesView().tabItem { Label("Certificates", systemImage: TabSymbol.certificates) }.tag(AppTab.certificates)
            }
        }
    }

    /// On iPhone Browse is the search-role tab: on iOS 26 it floats beside the
    /// glass tab bar and its search field takes the bar's place, as in the system
    /// apps. On iPad a search-role tab sat last in the sidebar under the other four,
    /// and in portrait it showed a second search button beside the page's own
    /// field (owner's iPad, iOS 27.3), so there Browse is the first, ordinary tab
    /// and its page keeps the one search field.
    @available(iOS 18, *)
    private func modernTabs(updateBadge: Int) -> some View {
        @Bindable var model = model
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        return TabView(selection: $model.tab) {
            if pad {
                Tab("Browse", systemImage: TabSymbol.browse, value: AppTab.browse) { BrowseView() }
            }
            Tab("Library", systemImage: TabSymbol.library, value: AppTab.library) { LibraryView() }
            Tab("Updates", systemImage: TabSymbol.updates, value: AppTab.updates) { UpdatesView() }
                .badge(updateBadge)
            Tab("Sources", systemImage: TabSymbol.sources, value: AppTab.sources) { SourcesView() }
            Tab("Certificates", systemImage: TabSymbol.certificates, value: AppTab.certificates) { CertificatesView() }
            if !pad {
                Tab("Browse", systemImage: "magnifyingglass", value: AppTab.browse, role: .search) { BrowseView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewSidebarHeader { SidebarHeader() }
    }

    /// The Mac sidebar's symbols, so a section looks the same on both. Browse
    /// before iOS 18 has no search role, so it takes the Mac's storefront.
    private enum TabSymbol {
        static let library = "square.grid.2x2"
        static let updates = "arrow.down.app"
        static let sources = "tray.2"
        static let certificates = "checkmark.seal"
        static let browse = "storefront"
    }

    private var linkTitle: String {
        switch model.pendingLink {
        case .addSource?: "Add Source?"
        case .install?: "Download App?"
        case nil: ""
        }
    }

    private var linkAction: String {
        switch model.pendingLink {
        case .install?: "Download"
        default: "Add"
        }
    }

    private var linkMessage: String {
        switch model.pendingLink {
        case .addSource(let url)?: "A link asks Eider to add the source \(url.absoluteString)."
        case .install(let url)?: "A link asks Eider to download \(url.absoluteString) into your library."
        case nil: ""
        }
    }
}

/// The iPad sidebar's title, as Music and TV name themselves at the top of theirs.
private struct SidebarHeader: View {
    var body: some View {
        Text("Eider")
            .font(.largeTitle.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            // Without it the selected row's highlight began 2 points under the title.
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}
