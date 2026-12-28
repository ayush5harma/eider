import EiderCore
import SwiftUI

/// A pushed app page, keyed by `SourcedApp.id` so the path holds a string,
/// not a copy of the entry and its whole source.
struct AppRoute: Hashable {
    let id: String
}

struct BrowseView: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.browsePath) {
            Group {
                if model.sources.isEmpty {
                    ContentUnavailableView {
                        Label("No Sources", systemImage: "tray")
                    } description: {
                        Text("Add an AltStore or PlayCover source to browse its apps.")
                    } actions: {
                        Button("Add a Source") { model.tab = .sources }
                            .primaryActionStyle()
                    }
                } else if model.browseResults.isEmpty && !model.filter.isUnfiltered {
                    ContentUnavailableView.search(text: model.filter.text)
                } else if model.browseResults.isEmpty && !model.catalog.isEmpty {
                    // The index is built off the main actor after the catalog loads.
                    ProgressView("Loading Apps...")
                } else if model.browseResults.isEmpty {
                    ContentUnavailableView("No Apps", systemImage: "storefront",
                                           description: Text("Your sources list no apps yet. Pull to refresh them."))
                } else if sizeClass == .regular {
                    grid
                } else {
                    // List is lazy: rows, and their icon fetches, exist only on screen.
                    // Plain rows as in the App Store's results, under a count as Feather has.
                    List {
                        Section {
                            ForEach(model.browseResults) { entry in
                                NavigationLink(value: AppRoute(id: entry.id)) {
                                    AppRow(entry: entry)
                                }
                            }
                        } header: {
                            Text(countText(model.browseResults.count, "App", "Apps"))
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Browse")
            .navigationDestination(for: AppRoute.self) { route in
                AppDetailView(entryID: route.id)
            }
            .searchable(text: $model.filter.text, prompt: searchPrompt)
            .searchFocus($searchFocused)
            // A task, not onChange: Command-F from another tab sets the request
            // before this page exists, and a task also runs when the page appears.
            .task(id: model.focusRequest) {
                guard model.focusRequest == .search else { return }
                model.focusRequest = nil
                searchFocused = true
            }
            .refreshable { await model.refreshAllSources() }
            .settingsToolbar()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Source", selection: $model.filter.source) {
                            Text("All Sources").tag(URL?.none)
                            ForEach(model.sources) { source in
                                Text(source.name).tag(URL?.some(source.url))
                            }
                        }
                    } label: {
                        Label("Filter by Source",
                              systemImage: "line.3.horizontal.decrease")
                    }
                    .disabled(model.sources.isEmpty)
                }
            }
        }
    }
}

extension BrowseView {
    /// On a wide window the field sits in the toolbar at 240 points and cut
    /// the long prompt off at "bun...".
    private var searchPrompt: LocalizedStringKey {
        sizeClass == .regular && verticalSizeClass == .regular ? "Apps and Developers" : "Apps, developers, bundle ids"
    }

    /// A regular-width window (iPad full screen or a wide split) lays the
    /// results out in columns as the iPad App Store's charts do, instead of one
    /// row stretched across 1,000 points. LazyVGrid makes only the rows on screen.
    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: AppCell.columns, alignment: .leading, spacing: 0) {
                Section {
                    ForEach(model.browseResults) { entry in
                        NavigationLink(value: AppRoute(id: entry.id)) {
                            AppCell(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(countText(model.browseResults.count, "App", "Apps"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
            }
            // An iPhone on its side is also regular width; it keeps its margin.
            .padding(.horizontal, verticalSizeClass == .compact ? 24 : Layout.pageMargin)
            .padding(.bottom, 24)
        }
    }
}

/// A grid cell: the list row with the chart's hairline under it and a pointer
/// highlight, so the whole cell reads as one target.
struct AppCell: View {
    static let columns = [GridItem(.adaptive(minimum: 320), spacing: 28, alignment: .top)]

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let entry: SourcedApp

    var body: some View {
        VStack(spacing: 0) {
            // Two lines where there is height for them: one cut most descriptions off.
            AppRow(entry: entry, subtitleLines: verticalSizeClass == .compact ? 1 : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            Divider().padding(.leading, 64)
        }
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
    }
}

/// One app in a list: icon, name, who made it, the latest version and size,
/// and where it stands against the library.
struct AppRow: View {
    @Environment(MobileModel.self) private var model
    let entry: SourcedApp
    var subtitleLines = 1

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: entry.app.iconURL, sourceURL: entry.sourceURL, side: 52, name: entry.app.name)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.app.name).font(.headline).lineLimit(1)
                Text(entry.app.subtitle ?? entry.app.developerName ?? entry.source.name)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(subtitleLines, reservesSpace: subtitleLines > 1)
                HStack(spacing: 6) {
                    if let latest = entry.app.latest {
                        Text(detail(latest)).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    statusPill
                }
                if let transfer = model.transfers[entry.id] {
                    TransferProgress(transfer: transfer)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func detail(_ version: CatalogVersion) -> String {
        var parts = [version.version]
        if let size = version.size { parts.append(Format.size(size)) }
        // With several sources the same app can be listed twice; the source tells them apart,
        // unless the line above already fell back to it (AppTesters lists no subtitle or developer).
        if model.sources.count > 1, entry.app.subtitle != nil || entry.app.developerName != nil {
            parts.append(entry.source.name)
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    @ViewBuilder private var statusPill: some View {
        switch model.status(of: entry) {
        case .notInstalled: EmptyView()
        case .installed: Pill(text: "Installed", systemImage: "checkmark", tint: .green)
        case .updateAvailable: Pill(text: "Update", systemImage: "arrow.down.circle", tint: .blue)
        }
    }
}
